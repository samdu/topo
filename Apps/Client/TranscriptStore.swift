import Foundation
import Observation
import TopoCore

/// The transcript, as a screen sees it: the turns, whether the last read
/// worked, and — on a device that carries a microphone — a way to add one.
///
/// CloudKit is truth, so this reads the records and nothing else. A failed
/// refresh keeps the turns already on screen: what the log last said is
/// still what it said.
@MainActor
@Observable
final class TranscriptStore {
    enum Phase: Equatable {
        case reading
        case ready
        /// Nothing to show, and this is why.
        case failed(String)
        /// Nothing to show because nothing has been written anywhere yet.
        case noLogYet
    }

    private(set) var turns: [Turn] = []
    private(set) var phase: Phase = .reading
    /// A line above the transcript when the log is not a plain straight
    /// line: turns missing from the read, a fork, a refresh that failed.
    private(set) var notice: String?
    private(set) var isSending = false
    /// Whether the last read of the log succeeded, so `turns` is what the log held then: only
    /// then does a nonce missing from them mean a turn that never landed.
    private(set) var hasRead = false
    /// What the person has said that is not in the log yet, oldest first.
    /// Nothing said is dropped: a turn that fails stays here, and anything
    /// said after it queues behind it so the log keeps the order it was
    /// said in.
    var outbox: [String] { pending.map(\.text) }

    let device: DeviceID
    private let log: TurnLog
    private let ensureZone: @Sendable () async throws -> Void
    private let defaults: UserDefaults
    private var writer: TurnWriter?
    /// Each queued turn keeps the nonce it was first attempted under, which
    /// is what makes a retry exactly-once.
    private var pending: [Outgoing] = []

    private static let outboxKey = "topo.outbox"

    private struct Outgoing: Codable, Equatable {
        var text: String
        var nonce: String
    }

    /// - Parameter ensureZone: run before the first append, because the zone
    ///   every record goes in has to exist before anything can be written
    ///   into it. Injected so a test can hold a database and no iCloud.
    init(database: any RecordDatabase, device: DeviceID = DeviceIdentity.current,
         ensureZone: @escaping @Sendable () async throws -> Void = { try await TopoCloudKit.ensureZone() },
         defaults: UserDefaults = .standard) {
        self.device = device
        self.log = TurnLog(database: database, tail: TurnTail(limit: Self.tailLength, untilWhole: true))
        self.ensureZone = ensureZone
        self.defaults = defaults
        // Sends that were in flight when the app went away are still owed,
        // so they survive the launch that lost them.
        if let data = defaults.data(forKey: TranscriptStore.outboxKey),
           let saved = try? JSONDecoder().decode([Outgoing].self, from: data) {
            self.pending = saved
        }
    }

    func refresh() async {
        if turns.isEmpty, phase != .reading { phase = .reading }
        do {
            let transcript = try await log.read()
            turns = transcript.ordered
            notice = TranscriptStore.notice(for: transcript)
            phase = .ready
            hasRead = true
        } catch {
            hasRead = false
            guard turns.isEmpty else {
                // Keep what is on screen; say the refresh did not land.
                notice = "Could not read just now. Showing the last read."
                return
            }
            phase = TopoCloudKit.meansNoLogYet(error) ? .noLogYet : .failed(TranscriptStore.message(for: error))
        }
    }

    /// Re-reads until the calling task is cancelled. Subscriptions are the
    /// design's answer for staying current and are not wired yet, so a
    /// screen that stays open reads again on an interval; without this a
    /// device shows the transcript as it was when the screen opened.
    func refreshing(every interval: Duration) async {
        while !Task.isCancelled {
            await refresh()
            // Anything the person said that has not landed goes with the
            // next read, so a send that failed on a bad minute is not left
            // waiting on them to press it again.
            if !pending.isEmpty { await flush() }
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }

    /// Appends what the person said, as a turn of theirs.
    ///
    /// This is a limb writing, not a mind answering: the turn goes in the
    /// log and whichever device is primary picks it up. The read that
    /// precedes it is what the turn continues from, and an incomplete one
    /// is refused rather than written, because continuing from a read with
    /// holes writes a fork that never happened.
    ///
    /// What is said goes on a queue first, written down before any attempt,
    /// and the queue drains in order. So nothing said is lost to a failed
    /// send or a relaunch, and saying something new does not step over a
    /// turn that has not landed yet.
    func send(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pending.append(Outgoing(text: text, nonce: UUID().uuidString))
        save(pending)
        await flush()
    }

    /// Puts `text` on the line under a nonce minted elsewhere — a watch widget's cue, recorded in
    /// the watch's group under it before this app saw it — unless that nonce is already queued or
    /// already in the log as last read, so a cue drained twice is one turn. Answers whether the
    /// nonce is queued or in the log now, which is when the cue's record may go. Only a store
    /// whose last read succeeded (`hasRead`) knows what the log holds, so without one it answers
    /// false and queues nothing.
    @discardableResult
    func send(_ text: String, nonce: String) async -> Bool {
        if pending.contains(where: { $0.nonce == nonce }) { return true }
        guard hasRead else { return false }
        if turns.contains(where: { $0.nonce == nonce }) { return true }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        pending.append(Outgoing(text: text, nonce: nonce))
        save(pending)
        await flush()
        return true
    }

    /// Sends whatever is queued, oldest first. Stops at the first one that
    /// will not go, so the order the person said things in is the order the
    /// log gets them.
    ///
    /// An append that fails may still have committed — CloudKit can lose the
    /// acknowledgement, not the write — so each queued turn keeps the nonce
    /// it was first attempted under. TopoCore's writer saves a marker record
    /// under that nonce alongside the turn, so a retry carrying it finds the
    /// marker, follows it to the turn already there and hands that back.
    /// Exactly-once is the writer's; not losing the nonce is this side's.
    func flush() async {
        guard !isSending, !pending.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        // The read at the end has its own notice to set, so what went wrong
        // here is put back after it rather than being written over.
        var failure: String?
        while let next = pending.first {
            do {
                try await ensureZone()
                let transcript = try await log.read()
                let writer: TurnWriter
                if let existing = self.writer {
                    writer = existing
                } else {
                    writer = try await log.writer(for: device)
                    self.writer = writer
                }
                _ = try await writer.append(.person, SpokenMark.typed(next.text), continuing: transcript, nonce: next.nonce)
                pending.removeFirst()
                save(pending)
            } catch TurnLogError.incompleteTranscript {
                failure = "Not every turn has arrived yet. Topo will send it in a moment."
                break
            } catch {
                failure = "That didn't send: \(TranscriptStore.message(for: error))"
                break
            }
        }
        await refresh()
        if let failure { notice = failure }
    }

    private func save(_ pending: [Outgoing]) {
        guard !pending.isEmpty else {
            defaults.removeObject(forKey: TranscriptStore.outboxKey)
            return
        }
        defaults.set(try? JSONEncoder().encode(pending), forKey: TranscriptStore.outboxKey)
    }

    /// How many of the last turns are read while the rest are still on their way.
    static let tailLength = 45
    /// Said over the log's end while the turns before it are still being read.
    static let earlierComing = "Earlier messages are still arriving from iCloud."

    static func notice(for transcript: Transcript) -> String? {
        if !transcript.isComplete { return "Some turns aren't here yet. What arrived is below." }
        if transcript.before.contains(where: { $0.value > 0 }) { return earlierComing }
        if transcript.isForked { return "Two devices carried on from the same point. Both are below." }
        return nil
    }

    static func message(for error: any Error) -> String {
        if LocalRecordDatabase.isJournalFailure(error) {
            return "Topo couldn't read or write the conversation it keeps on this phone. Restart Topo; if it says this again, the phone may be out of space."
        }
        if TopoCloudKit.meansNoAccount(error) {
            return "No iCloud account on this phone. Sign in to iCloud in Settings."
        }
        switch error {
        case RecordDatabaseError.unavailable:
            return "iCloud is out of reach. Topo will try again."
        case RecordDatabaseError.rejected:
            return "iCloud refused the read. Check you're signed in on this device."
        case RecordDatabaseError.serverRecordChanged, RecordDatabaseError.unknownItem:
            return "The log moved under us. Try again."
        case TurnLogError.sequenceContended:
            return "Another device is writing as fast as we are. Try again."
        default:
            return (error as NSError).localizedDescription
        }
    }
}
