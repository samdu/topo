import CryptoKit
import Foundation
import TopoCore

public enum TurnRunnerError: Error {
    /// This device does not hold the primary lease; the outcome says who does.
    case notPrimary(LeaseOutcome)
    /// Another device took the lease while the model was answering. The person's turn is in the
    /// log, the reply is not: whoever is primary now answers it. A lease that only lapsed, its
    /// heartbeats late and nobody else claiming, is not this: the reply's batch claims it afresh.
    case displaced
    /// The person's turn is in the log and the reply is not; `underlying` says why (an API
    /// error, or `displaced`). The caller keeps `person` and owes nothing for it.
    case replyFailed(person: Turn, underlying: any Error)
    /// An answering pass asked the brain for the reply to `answering`, the log's newest person's
    /// turns, and the brain failed; `underlying` says why. Those turns' reply has stopped.
    case answerFailed(answering: [Turn], underlying: any Error)
    /// The person's turn is not in the log, `underlying` says why, and the brain has the words
    /// all the same (`hear`): it is answering them, and the reply is written by the attempt under
    /// the same nonce that gets the turn into the log.
    case unsaved(underlying: any Error)
    /// A retry found the person's turn in the log, unanswered under its own nonce, with the log
    /// gone on from it: something continues it, and what answers that is the answer. The
    /// brain is not asked and nothing is written; the caller owes nothing for the turn.
    case movedPast(person: Turn)
}

/// Why a pass asked nothing: no word of the lease stayed fresh across the reads before the ask.
public struct StaleLeaseWord: Error {}

/// A probe for a device with no socket yet: every holder looks unreachable, so a live holder
/// elsewhere is claimed over on the first turn. The lease's own rules bound the damage: the
/// displaced holder yields on its next heartbeat and waits a duration before claiming back.
public struct NoSocketProbe: LeaseProbe {
    public init() {}
    public func confirms(_ lease: Lease) async -> Bool { false }
}

/// The one rule every device goes by: a lease whose holder says it answers (`Lease.answers`) is
/// confirmed without asking the holder, a phone's as a Mac's, and every other holder looks
/// unreachable as to `NoSocketProbe`. A holder renews its lease while it is awake, so such a lease
/// that has not expired is a device answering, and most devices have no socket to ask it by.
/// `PrimaryLease.acquire()` asks a probe only of a lease that has not expired, by its own clock, so
/// a device that went away is claimed over one lease duration after its last renewal.
public struct HolderProbe: LeaseProbe {
    /// The device that asks. Its own lease, held by a launch of it before this one, is nobody else
    /// answering, and is claimed on.
    let device: DeviceID?
    public init(for device: DeviceID? = nil) { self.device = device }
    public func confirms(_ lease: Lease) async -> Bool { lease.answers && lease.holder != device }

    /// Whether `device` is a hub: the one place this is decided. A hub names itself `mac-` and a
    /// whole UUID (`HubIdentity` in `Apps/TopoHub`), which no phone, pad, watch or TV mints: those
    /// are their platform and eight characters (`DeviceIdentity`). The hub's `Device` record says
    /// `kind: mac` too, but reading it is a request inside the lease's gate, and its failure would
    /// have to mean claim or defer; the name is in the lease record itself.
    public static func isHub(_ device: DeviceID) -> Bool {
        let name = device.rawValue
        guard name.hasPrefix("mac-") else { return false }
        return UUID(uuidString: String(name.dropFirst(4))) != nil
    }
}

/// The phone harness: one turn from the person's words to the assistant's reply, both in the log.
///
/// The brain is started on the person's words first (`hear`), so its answer waits on nothing
/// CloudKit does; the lease is taken and the person's turn appended while it answers, and the
/// turn's writes are made only as the lease's holder. A failed call leaves the words in the log
/// and the next turn carries on from them; the reply is appended as a child of the person's turn in one atomic
/// batch with a heartbeat of the lease, so a device displaced during a long call, or in the moment
/// between the reply arriving and its write, does not write a second brain's answer.
///
/// A reply's nonce is derived from the turns it answers (`replyNonce(for:)`), so the marker the
/// writer saves with it is the same on every device: a retry after a lost acknowledgement, and a
/// second primary answering the same words inside the lease's two-brain window, both find the
/// reply already written rather than writing another. `answerPending` is the log's own path for a
/// limb's words, with no socket to the primary: the limb appends the person's turn and the
/// primary finds and answers it here.
///
/// What answers is a `Brain`, the one seam: the runner builds the request, the brain returns the
/// reply, and the runner writes it. A brain holding a reply the log does not (one it finished just
/// before the app was killed) has it written first, under its own nonce; a person turn the brain
/// holds as unresolved is not answered by `answerPending`; and the brain hears every reply of its
/// requests that is in the log, whichever way it got there.
///
/// A caller that is cancelled writes nothing from then on: the task is checked immediately before
/// the person's turn and each reply is appended, which is how a sign-out stops a turn or a pass
/// already under way.
public actor TurnRunner {
    public struct Result: Sendable {
        public var person: Turn
        public var assistant: Turn
        public var reply: Reply
    }

    private let log: TurnLog
    private let writer: TurnWriter
    private let lease: PrimaryLease
    private let brain: any Brain
    /// Where this device stood when it last asked the lease.
    public private(set) var standing: Standing
    /// When another device's lease is next asked after for unasked words (`maySayUnasked`).
    private var unaskedAgain: TimeInterval = -.infinity
    /// True when the last call to the lease failed: iCloud is away, and so is whatever held the
    /// lease, as far as this device can tell. The person is typing here, so this device answers:
    /// the brain hears every turn at once until a call to the lease gets through.
    private var away = false
    /// How many times the lease is asked of a hub for a turn the brain has begun on, when
    /// another writer keeps winning the record.
    static let takeBacks = 3

    /// Whether this device can run the mind now: an iPhone or iPad signed in to Claude. One that is
    /// not claims nothing and asks its brain nothing: what is said on it goes in the log for
    /// another device to answer.
    private let runsMind: @Sendable () -> Bool
    /// Who goes first when nobody runs the mind, by the log as this device has read it.
    private var order = ClaimOrder()
    /// The person's turns a pass found waiting with nobody running the mind, and since when, on
    /// `now`: what this device's place in the order is counted from.
    private var waiting: (heads: Set<TurnRef>, since: TimeInterval)?
    /// When `run` left a turn for a Mac to answer first, until a pass counts from it.
    private var leftAt: (nonce: String, at: TimeInterval)?
    /// The app is leaving the front with a turn left for a Mac: the next pass waits no longer.
    private var hurried = false
    /// How long from the last pass until this device may claim for what waits; nil when nothing
    /// waits on its place. The caller runs a pass then rather than at its interval.
    public private(set) var claimsIn: TimeInterval?
    /// Until when no place is left for the Macs: one was waited for and did not come.
    private var macsSkippedUntil: TimeInterval = -.infinity
    /// This claim was made after leaving the Macs their place.
    private var waitedForMacs = false
    /// Answers the brain failed in a row, and until when this device claims nothing for that.
    private var failures = 0
    private var standsDownUntil: TimeInterval = -.infinity

    /// How long a device goes without waiting for a Mac again after one did not come.
    public static let macsSkipped: TimeInterval = 30
    /// How many answers in a row the brain may fail before this device lets the lease go, and how
    /// long it then leaves the turn to another.
    public static let failuresBeforeStandingDown = 3
    public static let standsDownFor: TimeInterval = 60

    /// The log as `run` read it beside the lease when another device turned out to hold it, for
    /// the caller to write the person's turn as a limb's over (`takeRead`).
    private var yieldedRead: Transcript?

    /// The read `run` made before it threw `notPrimary`, once: the transcript a limb's turn is
    /// appended to, read moments ago. Nil when it failed or was taken already.
    public func takeRead() -> Transcript? {
        defer { yieldedRead = nil }
        return yieldedRead
    }

    /// What a device knows of the lease from the last time it asked: nothing yet, that it held
    /// it, or that another device did.
    public enum Standing: String, Sendable {
        case unknown, mine, elsewhere
    }

    /// Seconds on a clock that only goes forward, for how long ago the lease answered a pass.
    private let now: @Sendable () -> TimeInterval
    /// How long before the brain is asked a pass's word from the lease may be (`askWithin`).
    private let askWithin: TimeInterval

    /// `standing` is what the device knew when it last ran, for a launch that kept it. `now` is
    /// the clock a pass's renewal is aged on (`askWithin`); tests move it by hand.
    public init(log: TurnLog, writer: TurnWriter, lease: PrimaryLease, brain: any Brain, standing: Standing = .unknown,
                runsMind: @escaping @Sendable () -> Bool = { true },
                now: @escaping @Sendable () -> TimeInterval = PrimaryLease.continuousUptime) {
        self.standing = standing
        self.runsMind = runsMind
        self.log = log
        self.writer = writer
        self.lease = lease
        self.brain = brain
        self.now = now
        self.askWithin = Self.askWithin(lease.timing)
    }

    /// How long before the ask a pass's word from the lease may be: two fifths of the heartbeat
    /// interval, 2 s at the standard timing. A pass asks the brain only after a write of the lease
    /// this pass sent has answered that the lease is this device's, no longer ago than this; one
    /// older is renewed again first. Between two heartbeats a held lease goes a whole interval
    /// unconfirmed, so this is the tighter of the two, and it is what a pass that renews while it
    /// waits for a turn on its way (`Coming`) is allowed between its renewal and the ask.
    public static func askWithin(_ timing: LeaseTiming) -> TimeInterval { timing.heartbeat * 0.4 }

    /// What a pass told that a turn is on its way hears from its wait
    /// (`answerPending(since:choosingFrom:coming:)`).
    public enum Coming: Sendable, Equatable {
        /// The turn is saved as this ref: it is fetched by ID with the log's newest turns, which is
        /// read-your-writes, rather than waited for in the zone's change feed.
        case saved(TurnRef)
        /// Something else asked for a pass meanwhile: the log's change feed is read again, and
        /// what waits there is answered; with nothing there, the wait goes on.
        case other
        /// No turn is coming: the wait's bound passed, the phone went, or the pass was stopped.
        case gone
    }

    /// Where a turn is, told to the caller as it goes, so a screen never shows nothing while
    /// CloudKit or the model takes its time.
    public enum Progress: Sendable, Equatable {
        /// The brain has the words, ahead of everything below.
        case heard
        case takingLease
        case saving
        /// The person's turn is in the log; the model has it now.
        case asking(person: Turn)
        case savingReply
    }

    /// `nonce` names the append of the person's turn; a caller that keeps it and passes the same
    /// one again after a failure gets the turn already in the log rather than a second copy.
    /// `progress` is called at each step, on no particular actor. `known` is the log as the
    /// caller last read it, nil when it has not: with it the brain hears the words before
    /// anything is asked of CloudKit (`hear`). Nothing is claimed once the lease has been abandoned
    /// since `mark` (`leaseMark`); nil takes one as the call begins.
    public func run(_ text: String, model: ClaudeModel, nonce: String = UUID().uuidString, known: [Turn]? = nil, since mark: Int? = nil,
                    progress: (@Sendable (Progress) async -> Void)? = nil) async throws -> Result {
        Perf.mark("turn.begin")
        // Every claim of this turn's is made since this mark: a login that ends while the lease is
        // asked abandons it, and a claim that lands after that would be renewed by nobody's login.
        let mark = if let mark { mark } else { await lease.abandons }
        yieldedRead = nil
        // The brain hears the words in a task of its own, so the lease and the save do not wait
        // for it to be ready, nor it for them.
        let brain = self.brain
        let hearNow: @Sendable () -> Task<Bool, Never> = {
            Task {
                let heard = await brain.hear(text, nonce: nonce, context: known, model: model)
                if heard { Perf.mark("turn.heard") }
                return heard
            }
        }
        // The person sent this here, now: whatever failed before is tried again.
        standsDownUntil = -.infinity
        if let known { order.note(known) }
        guard runsMind() else {
            standing = .elsewhere
            let holder = try? await lease.look()
            try Task.checkCancellation()
            if let holder { throw TurnRunnerError.notPrimary(.held(by: holder)) }
            throw TurnRunnerError.notPrimary(.vacant(await lease.lastRead))
        }
        // With no read of the log to go on, the turn is asked once it is saved, as a turn in the
        // log is, and the brain is told everything the log holds that it has not seen.
        var hearing: Task<Bool, Never>? = nil
        if known != nil, await hearsAhead { hearing = hearNow() }
        // A lease fresh by this device's own clocks, with nothing owed to the log, is renewed
        // with the person's save and not taken before it.
        let fresh = await lease.isPrimary() ? await brain.owed() == nil : false
        await progress?(hearing != nil ? .heard : fresh ? .saving : .takingLease)
        let before: Transcript, person: Turn
        let at = Date()
        do {
            let renewed: (Transcript, Turn)?
            do {
                renewed = fresh ? try await savedWithRenewal(text, at: at, nonce: nonce) : nil
            } catch {
                // The batch that carries the lease's renewal could not be sent or was not
                // answered: the lease could not be asked, and the person is typing here, so the
                // brain hears the words.
                if !(error is CancellationError), !Task.isCancelled {
                    away = true
                    if hearing == nil, known != nil { hearing = hearNow() }
                }
                throw error
            }
            if let renewed {
                (before, person) = renewed
                // The lease answered, and this device holds it: the brain hears as it does
                // once `acquire()` has answered primary. A caller that stopped gives it nothing.
                if hearing == nil, known != nil, !Task.isCancelled { hearing = hearNow() }
            } else {
                if fresh, hearing == nil { await progress?(.takingLease) }
                // The log is read while the lease is taken: the read asks nothing of the lease, and
                // nothing is done with it unless this device holds it.
                async let reading = log.read()
                // Nobody runs the mind and a Mac may: the turn is written for it to answer, and a
                // pass of this device's answers it if no Mac has claimed by then.
                var outcome: LeaseOutcome
                do {
                    let found = hearing == nil ? try await lookedAhead(nonce) : nil
                    if case .vacant = found {
                        let read: Transcript
                        do {
                            read = try await reading
                        } catch {
                            // iCloud went after the lease was looked at: it is away.
                            if !(error is CancellationError) { away = true }
                            throw error
                        }
                        if known == nil { order.note(read.ordered) }
                        if order.wait(for: writer.device, sentBy: writer.device, skippingMacs: skipsMacs) > 0 {
                            try Task.checkCancellation()
                            (yieldedRead, standing, leftAt) = (read, .elsewhere, (nonce, now()))
                            Perf.mark("turn.lease.vacant")
                            throw TurnRunnerError.notPrimary(.vacant(await lease.lastRead))
                        }
                    }
                    if let found, case .held = found {
                        // The look has already asked: another device is answering.
                        note(found)
                        outcome = found
                    } else {
                        outcome = try await acquire(since: mark)
                    }
                } catch let error as TurnRunnerError {
                    throw error
                } catch {
                    // The lease could not be asked, within its own bound: whoever held it is as far
                    // away as iCloud is, and the person is typing here, so the brain hears the words.
                    if hearing == nil, known != nil, !(error is CancellationError), !Task.isCancelled { hearing = hearNow() }
                    throw error
                }
                Perf.mark("turn.lease.acquired")
                switch outcome {
                case .held(let by) where by.answers, .unreachable(let by) where by.answers:
                    // Words the brain has already been given are this device's to answer, however
                    // it came by them (heard while the lease could not be asked, before there was
                    // a runner, or by a launch before this one): the holder is not asked them too.
                    // The lease is taken from it for the turn; it finds so at its next renewal.
                    let heard = await hearing?.value == true
                    guard heard ? true : await brain.began(nonce: nonce) else { break }
                    do {
                        for _ in 0..<Self.takeBacks {
                            outcome = try await lease.takeOver(since: mark)
                            if case .primary = outcome { break }
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        away = true
                        Perf.mark("turn.lease.tookBack.failed \(Self.kind(of: error))")
                        throw TurnRunnerError.unsaved(underlying: error)
                    }
                    guard case .primary = outcome else {
                        // The lease could not be had: the turn stays unsaved and is sent again,
                        // never written as a limb's for the hub to run a second time.
                        Perf.mark("turn.lease.tookBack.failed")
                        throw TurnRunnerError.unsaved(underlying: TurnRunnerError.notPrimary(outcome))
                    }
                    standing = .mine
                    Perf.mark("turn.lease.tookBack")
                default: break
                }
                guard case .primary = outcome else {
                    // The read made beside the lease is the one a limb's turn continues: kept for
                    // the caller (`takeRead`), so it does not read the log a second time.
                    yieldedRead = try? await reading
                    throw TurnRunnerError.notPrimary(outcome)
                }
                // A caller that stopped while the lease was asked — a sign-out — gives the brain nothing.
                try Task.checkCancellation()
                if hearing == nil {
                    if known != nil { hearing = hearNow() }
                    await progress?(.saving)
                }

                var read = try await reading
                // An owed reply moved the log; what the turn continues from is read again.
                if try await settleOwed() != nil { read = try await log.read() }
                Perf.mark("turn.log.read")
                // A caller that stopped before the person's turn is in the log writes nothing at all.
                try Task.checkCancellation()
                person = try await writer.append(.person, text, continuing: read, at: at, nonce: nonce, justRead: true)
                // The save itself, which `turn.person.saved` follows only once the brain has the words.
                Perf.mark("turn.saved")
                before = read
            }
        } catch {
            if case TurnRunnerError.notPrimary = error { throw error }
            if case TurnRunnerError.unsaved = error { throw error }
            guard !(error is CancellationError), await hearing?.value == true else { throw error }
            Perf.mark("turn.unsaved \(Self.kind(of: error))")
            throw TurnRunnerError.unsaved(underlying: error)
        }
        // The words are recorded with the brain, or it did not take them, before the turn is
        // bound: a bind that ran ahead of the record would leave `answer` to ask a second time.
        let heard = await hearing?.value == true
        Perf.mark("turn.person.saved")
        let replyNonce = Self.replyNonce(for: [person.ref])
        if person.at != at {
            // A retry: the person's turn was written by an earlier attempt. If that attempt also
            // got its reply into the log before it was cut off, that is the reply. The brain is
            // bound first: a reply found landed is told to it by its nonce, which the words it
            // heard carry only from there.
            if let answered = try await log.turn(appendedUnder: replyNonce) {
                await brain.bind(nonce: nonce, person: person, reply: replyNonce)
                await brain.landed(answered, nonce: replyNonce)
                return Result(person: person, assistant: answered, reply: Reply(recovered: answered, model: model))
            }
            // The log has gone on from the turn: a second answer to it would be a fork. Words the
            // brain heard for it stay unbound, and go as any the log moved past.
            // Only a turn the read holds can be seen to have been continued: one an earlier
            // attempt's save landed after this read is the log's head still, and is asked.
            guard before[person.ref] == nil || before.heads.contains(person.ref) else {
                Perf.mark("turn.movedPast")
                throw TurnRunnerError.movedPast(person: person)
            }
        }
        await brain.bind(nonce: nonce, person: person, reply: replyNonce)
        await progress?(.asking(person: person))
        do {
            // On a retry `before` already holds the recovered person turn; it is asked once.
            let context = before.ordered.filter { $0.ref != person.ref }
            // Words the brain has are with it already; any other turn it is made ready for first.
            if !heard {
                await brain.prepare([person], context: context)
                try Task.checkCancellation()
            }
            let request = BrainRequest(context: context, answering: [person],
                                       parents: [person.ref], nonce: replyNonce, model: model, before: before.before)
            let reply = try await asked(request)
            Perf.mark("turn.brain.answered")
            await progress?(.savingReply)
            // A caller that stopped — a sign-out cancels the turn in flight — writes nothing more.
            try Task.checkCancellation()
            // The reply and a heartbeat of the lease are one atomic batch: a claim made during
            // the call, or between the call and this write, refuses the batch and nothing lands.
            guard let assistant = try await writer.append(.assistant, reply.text, parents: [person.ref],
                                                          nonce: replyNonce, renewing: lease) else {
                // Another device took the lease: it answers from here, and nothing is heard ahead of it.
                standing = .elsewhere
                throw TurnRunnerError.displaced
            }
            Perf.mark("turn.reply.saved")
            order.note([assistant])
            await brain.landed(assistant, nonce: replyNonce)
            return Result(person: person, assistant: assistant, reply: reply)
        } catch {
            // The kind of failure and nothing it carries.
            if case TurnRunnerError.displaced = error { Perf.mark("turn.reply.failed displaced") }
            else { Perf.mark("turn.reply.failed \(Self.kind(of: error))") }
            throw TurnRunnerError.replyFailed(person: person, underlying: error)
        }
    }

    /// The log as read and the person's turn appended to it in one atomic batch with the renewal
    /// of the lease this device holds: the compare-and-set `acquire()` makes after its fetch, on
    /// the version this device last wrote, with no fetch of the lease before it unless the lease
    /// lapsed while the batch waited its turn, when the batch reads the record and claims it
    /// afresh (`PrimaryLease.heartbeat(saving:)`). The lease bounds its requests, so the save is
    /// given `LeaseTiming.patience`. Nil, with nothing written, when the turn is to take the
    /// lease the long way: the batch was refused (`heartbeat(saving:)` says when), the brain
    /// came to owe the log a reply while the log was read, the log could not be read or its
    /// transcript not continued (the lease has been asked nothing, so the long way asks it, and
    /// what it answers decides who hears and how the failure is told), or the turn was found
    /// already in the log (a retry, which renewed nothing) and the lease's heartbeat, sent before
    /// the turn is taken as this device's to answer, said it is not held. What throws from here
    /// is the batch itself failing, or the caller cancelled.
    private func savedWithRenewal(_ text: String, at: Date, nonce: String) async throws -> (Transcript, Turn)? {
        let read: Transcript
        do {
            read = try await log.read()
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return nil
        }
        // An owed reply is written before the person's turn, under a lease taken first.
        guard await brain.owed() == nil else { return nil }
        // A caller that stopped before the person's turn is in the log writes nothing at all.
        try Task.checkCancellation()
        let appended: Turn?
        do {
            appended = try await writer.append(.person, text, continuing: read, at: at, nonce: nonce,
                                               justRead: true, renewing: lease)
        } catch is TurnLogError {
            // The log's own refusal, with the batch not applied: nothing was asked of the lease.
            return nil
        }
        guard let person = appended else { return nil }
        if person.at != at {
            guard try await lease.heartbeat() else { return nil }
        }
        // A call to the lease got through, and this device holds it.
        away = false
        standing = .mine
        Perf.mark("turn.lease.fresh")
        return (read, person)
    }

    /// Starts the brain on the person's words, said under `nonce`, before their turn is in the
    /// log, and answers whether it has them; `run` under the same nonce saves the turn and writes
    /// the reply the brain is already on. Only a device that is the one answering hears ahead of
    /// the lease (`hearsAhead`); any other is heard by its `run`, once the lease has answered or
    /// could not be asked. `known` is the log as the caller last read it; with none, nothing is heard.
    /// Hearing the same nonce again asks nothing more.
    @discardableResult
    public func hear(_ text: String, model: ClaudeModel, nonce: String, known: [Turn]?) async -> Bool {
        guard let known else { return false }
        order.note(known)
        guard await hearsAhead else { return false }
        let heard = await brain.hear(text, nonce: nonce, context: known, model: model)
        if heard { Perf.mark("turn.heard") }
        return heard
    }

    /// Whether the brain hears words before the lease is asked: this device held the lease when
    /// it last asked, or the lease could not be asked at all. A device that found another holding
    /// it, or has not asked since it launched, asks first: the call is bounded
    /// (`LeaseTiming.patience` a request), and the brain hears as soon as it is answered primary
    /// or fails.
    ///
    /// Either is trusted as it stands only while this device holds the lease fresh, whose
    /// heartbeats would have found a takeover. Otherwise — the app was suspended or killed past
    /// the lease's duration, and a hub may have taken the lease meanwhile — the lease is looked at
    /// first (`PrimaryLease.look()`, one read, bounded): another device confirmed answering stands
    /// this one elsewhere and nothing is heard; nobody else answering hears if this device was
    /// the one answering; a look that fails is iCloud away, and the brain hears.
    private var hearsAhead: Bool {
        get async {
            noteYield(to: await lease.yielded)
            guard runsMind(), away || standing == .mine else { return false }
            if await lease.isPrimary() { return true }
            do {
                let answering = try await lease.look()
                away = false
                if answering != nil { standing = .elsewhere }
                // With nobody answering, a Mac that may start goes first.
                return standing == .mine
                    && order.wait(for: writer.device, sentBy: writer.device, skippingMacs: skipsMacs) == 0
            } catch {
                if error is CancellationError || Task.isCancelled { return false }
                away = true
                return true
            }
        }
    }

    private var skipsMacs: Bool { now() < macsSkippedUntil }

    /// A mark of the lease's `abandons` for a caller whose claims belong to a login: it takes the
    /// mark, checks that the login still stands, and hands the mark to `run` or `answerPending`,
    /// so a login that ends at any moment after the check leaves them nothing to claim.
    public var leaseMark: Int { get async { await lease.abandons } }

    /// Whether this device holds the lease fresh, by what it knows; asks nothing.
    public var holdsLease: Bool { get async { await lease.isPrimary() } }

    /// Takes back this device's own lease that lapsed with nobody having claimed since
    /// (`PrimaryLease.resume(since:)`).
    public func resumeLease(since mark: Int) async throws -> Bool { try await lease.resume(since: mark) }

    /// How long the Macs have for a turn sent from this device.
    public var placeAfterMacs: TimeInterval { order.wait(for: writer.device, sentBy: writer.device) }

    /// What one read of the lease says before it is asked for, where that could send the turn under
    /// `nonce` to a Mac first: `vacant` when nobody runs the mind, `held` when another device is
    /// answering. Nil when the lease is to be asked for with nothing looked at: no Mac has a place,
    /// the brain has begun on the words, this device holds the lease or an earlier launch of it does,
    /// or a look a moment ago found a holder or failed: the turn goes by what the lease says now.
    private func lookedAhead(_ nonce: String) async throws -> LeaseOutcome? {
        guard order.ran.isEmpty || order.wait(for: writer.device, sentBy: writer.device, skippingMacs: skipsMacs) > 0,
              !away, !(await lease.isPrimary()), !(await brain.began(nonce: nonce)) else { return nil }
        let kept = await lease.hasKeptLook
        do {
            if let holder = try await lease.look() { return kept ? nil : .held(by: holder) }
        } catch {
            if error is CancellationError { throw error }
            if kept { return nil }
            away = true
            throw error
        }
        return await lease.lastReadIsOwn ? nil : .vacant(await lease.lastRead)
    }

    /// Whether a pass may claim the lease, which this device does not hold, for the person's turns
    /// waiting in `seen`: not before its place in the order (`ClaimOrder`), counted from when it
    /// first found them waiting, nor while it stands down. Nothing else is a reason to claim: a pass
    /// with nothing waiting has returned before it asks this. One told of a turn just saved that
    /// the feed does not show yet may.
    private func mayClaim(for seen: Transcript, skipping unresolved: Set<TurnRef>) -> Bool {
        order.note(seen.ordered)
        claimsIn = nil
        waitedForMacs = false
        let said = seen.heads.compactMap { seen[$0] }.filter { $0.role == .person && !unresolved.contains($0.ref) }
        // The hub's inbox writes its words as a person's turn, and they start no mind.
        let turns = said.filter { Inbox.batch(in: $0.text) == nil }
        guard said.isEmpty || !turns.isEmpty else { return false }
        guard let newest = turns.max(by: { $0.at < $1.at }) else { return true }
        let heads = Set(turns.map(\.ref)), at = now()
        if waiting?.heads != heads {
            let left = newest.nonce == leftAt?.nonce ? leftAt?.at : nil
            waiting = (heads, left ?? at)
        }
        leftAt = nil
        guard at >= standsDownUntil else {
            claimsIn = standsDownUntil - at
            return false
        }
        if hurried {
            hurried = false
            return true
        }
        let place = order.wait(for: writer.device, sentBy: newest.ref.device, skippingMacs: skipsMacs)
        let left = (waiting?.since ?? at) + place - at
        guard left <= 0 else {
            claimsIn = left
            return false
        }
        waitedForMacs = !HolderProbe.isHub(writer.device) && !order.macs.isEmpty && !skipsMacs
        return true
    }

    /// The brain's answer, with its failures counted: a phone or a pad whose brain fails turn after
    /// turn lets the lease go, so another device can answer, and claims nothing for a while. A
    /// hub's mind counts its own and stops (`HubMind.failuresBeforeStop`).
    private func asked(_ request: BrainRequest) async throws -> Reply {
        do {
            let reply = try await brain.answer(request)
            failures = 0
            return reply
        } catch {
            guard !(error is CancellationError), !Task.isCancelled, !HolderProbe.isHub(writer.device) else { throw error }
            failures += 1
            if failures >= Self.failuresBeforeStandingDown {
                failures = 0
                standsDownUntil = now() + Self.standsDownFor
                Perf.mark("turn.standsDown")
                await lease.abandon()
            }
            throw error
        }
    }

    /// The person asked for the mind to run on this device: the lease is taken from whoever holds
    /// it, live or not, and the device displaced yields. `since` is a mark of the lease from when
    /// they asked (`leaseMark`); nil takes one as the call begins.
    public func takeHere(since asked: Int? = nil) async throws -> LeaseOutcome {
        // Taken before the login is asked of: one that ends after the answer abandons the lease,
        // and this mark is then too old to claim with.
        let mark: Int
        if let asked { mark = asked } else { mark = await lease.abandons }
        guard runsMind() else { return .vacant(nil) }
        standsDownUntil = -.infinity
        let outcome = try await lease.takeOver(since: mark)
        if case .primary = outcome {
            (standing, away) = (.mine, false)
            (waiting, claimsIn, leftAt) = (nil, nil, nil)
        }
        return outcome
    }

    /// The next pass claims for what waits without leaving anyone their place: the app is leaving
    /// the front, where it would be suspended before its own came.
    public func hurry() { hurried = true }

    /// The person asked here for a turn to be answered: a device standing down tries again now.
    public func personAsked() { standsDownUntil = -.infinity }

    /// Where this device stands, with what the lease learned without the runner asking folded in
    /// (`noteYield`): what a caller keeps for the next launch.
    public func currentStanding() async -> Standing {
        noteYield(to: await lease.yielded)
        return standing
    }

    /// A heartbeat that found another device's claim where this device's lease was yielded to it,
    /// with no turn asking: that device answers from here, so nothing is heard ahead of it. A yield
    /// to one that does not say it answers is left for the next call to the lease to find.
    private func noteYield(to lease: Lease?) {
        guard standing == .mine, let lease, lease.answers else { return }
        standing = .elsewhere
    }

    /// The lease's `acquire()`, with what it found of another holder kept for `hear`. With
    /// `since`, a mark of the lease's `abandons`: nothing is claimed once the lease has been
    /// abandoned since (`PrimaryLease.acquire(since:)`); with `ifFree`, nothing that would move
    /// the mind here from the device that ran it last.
    private func acquire(since mark: Int? = nil, ifFree: Bool = false) async throws -> LeaseOutcome {
        let outcome: LeaseOutcome
        do {
            outcome = try await lease.acquire(since: mark, ifFree: ifFree)
        } catch {
            if !(error is CancellationError) { away = true }
            throw error
        }
        note(outcome)
        return outcome
    }

    /// Takes in what the lease answered.
    private func note(_ outcome: LeaseOutcome) {
        away = false
        switch outcome {
        case .primary:
            standing = .mine
            (waiting, claimsIn) = (nil, nil)
            // A Mac was left its place and did not come: the next turn is not held up for it.
            if waitedForMacs { macsSkippedUntil = now() + Self.macsSkipped }
        case .held(let by), .unreachable(let by):
            standing = .elsewhere
            leftAt = nil
            if HolderProbe.isHub(by.holder) { macsSkippedUntil = -.infinity }
        case .vacant, .contended: break
        }
        waitedForMacs = false
    }

    /// A failure's kind for a mark: the error's type, a database error's case and the record it
    /// names, and the underlying error's domain and code. Nothing a record holds.
    static func kind(of error: any Error) -> String {
        func code(_ underlying: any Error) -> String { "\((underlying as NSError).domain)/\((underlying as NSError).code)" }
        switch error {
        case RecordDatabaseError.serverRecordChanged(let id, _): return "serverRecordChanged \(id.name)"
        case RecordDatabaseError.unknownItem(let id): return "unknownItem \(id.name)"
        case RecordDatabaseError.unavailable(let underlying): return "unavailable \(code(underlying))"
        case RecordDatabaseError.rejected(let underlying): return "rejected \(code(underlying))"
        default: return "\(type(of: error))"
        }
    }

    /// Answers the log as it stands, if its newest turns include a person's turn with no reply:
    /// one reply continuing every head, so a fork is joined rather than answered twice. Nothing
    /// waiting, or a read with turns still missing, returns nil without taking the lease, which it
    /// asks after only for unasked words (`maySayUnasked`); the
    /// caller reads again later. Otherwise this device takes the lease, and runs only as primary.
    ///
    /// A head the brain holds as unresolved is not answered: it was asked once and cut off, and
    /// only the person asks again. A reply the brain owes the log is written first, and is
    /// written even when no person's turn waits; words it said unasked are written when nothing
    /// waits and no other device ran the mind since (`sayUnasked`, `maySayUnasked`).
    ///
    /// Returns the reply this pass brought: the one it asked for, that reply found already in
    /// the log under its nonce, or, with nothing left to ask, the owed one or the unasked words
    /// it wrote. Nil when there was none.
    public func answerPending(model: ClaudeModel) async throws -> Turn? {
        try await answerPending(choosing: { model })
    }

    /// `answerPending(choosing:)` claims nothing once the lease has been abandoned since `mark`,
    /// a mark of the lease's `abandons` (`PrimaryLease.acquire(since:)`); nil takes one as the pass
    /// begins. A caller whose passes belong to something an abandon ends, the hub's mind, takes
    /// its mark before it can be stopped and hands it to every pass, so a stop that lands while a
    /// pass reads the log or renews the lease leaves that pass nothing to claim: it throws
    /// `notPrimary(.contended)` with the brain unasked.
    public func answerPending(since mark: Int?, choosing: @Sendable () async -> ClaudeModel) async throws -> Turn? {
        try await answerPending(since: mark, choosingFrom: { _ in await choosing() })
    }

    /// `answerPending(since:choosing:)`, with `choosingFrom` handed what the person's choice of
    /// model in the zone says (`ModelChoice`, nil where no device has said), read by ID in the
    /// request that reads the log's newest turns, so knowing it costs the pass no round trip.
    ///
    /// With `coming`, the pass was told a turn is on its way (a phone's heads-up as its save
    /// begins): a lease held fresh with nothing owed is renewed at once, beside the read of the
    /// log's change feed, and when the feed shows nothing to answer the pass waits on `coming`
    /// rather than ending. A turn told saved is fetched by ID with the log's newest turns
    /// (`TurnLog.probed(_:also:through:)`), and answered as any pass answers; the wait ending with
    /// no turn ends the pass with nothing written but that renewal. The brain is asked only after
    /// a renewal this pass sent has answered within `askWithin`, as on every pass, so one that
    /// answered too long before the turn came is sent again beside the fetch.
    public func answerPending(since mark: Int?, choosingFrom: @Sendable (_ said: ClaudeModel?) async -> ClaudeModel,
                              coming: (@Sendable () async -> Coming)? = nil) async throws -> Turn? {
        // The mark before the login, as in `takeHere`.
        let mark = if let mark { mark } else { await lease.abandons }
        guard runsMind() else { return nil }
        return try await answering(since: mark, choosing: choosingFrom, coming: coming)
    }

    /// `answerPending(model:)`, with the model asked for only once there is a turn to answer:
    /// `choosing` is called at most once a pass, after the log was read, and never on a pass with
    /// no person's turn to answer. It is asked beside the lease's renewal, so a pass that finds
    /// the lease taken may have asked it for nothing.
    public func answerPending(choosing: @Sendable () async -> ClaudeModel) async throws -> Turn? {
        try await answerPending(since: nil, choosing: choosing)
    }

    /// The log read in two halves, as a pass needs it: the zone's change feed, which alone says
    /// whether anything waits, then the fetch by ID that finds a newest turn the feed has not
    /// caught up with (`TurnLog.probed`). When the feed shows a person's turn to answer, or a turn
    /// was told saved (`through`), that one request also fetches the marker of the reply to the
    /// heads it shows (to that turn alone, for one told saved) and the person's choice of model,
    /// so neither is a round trip of its own. `asked` is what it fetched beside the log. A pass
    /// that then asks for the lease the long way fetches the marker again after its claim.
    private func probe(_ seen: Transcript, through: TurnRef? = nil) async throws -> (transcript: Transcript, fetched: [RecordID: Record], asked: [RecordID]) {
        let unresolved = await brain.unresolved()
        let waits = through != nil || (seen.isComplete && Self.awaitsReply(seen, skipping: unresolved))
        let heads = through.map { seen[$0] == nil ? [$0] : seen.heads } ?? seen.heads
        let also = waits ? [TurnLog.markerID(appendedUnder: Self.replyNonce(for: heads)), ModelChoice.recordID] : []
        let (transcript, fetched) = try await log.probed(seen, also: also, through: through)
        return (transcript, fetched, also)
    }

    /// The renewals of the lease one pass sent. Every one is waited for on every way out of the
    /// pass, a throw and a cancelled pass's included, so no write of the lease the pass made lands
    /// after it returns; none is cancelled with the pass, since its answer is bounded by the
    /// lease's patience. The newest says when it answered.
    private final class Renewals: @unchecked Sendable {
        enum Answer: Equatable { case none, out, held(TimeInterval), refused }
        private let lock = NSLock()
        private var tasks: [Task<TimeInterval?, Never>] = []
        private var answers: [Int: TimeInterval?] = [:]

        /// `renew` answers when the lease said it is held, nil when it did not or could not be asked.
        func send(_ renew: @escaping @Sendable () async -> TimeInterval?) {
            lock.withLock {
                let index = tasks.count
                tasks.append(Task {
                    let at = await renew()
                    self.lock.withLock { self.answers[index] = .some(at) }
                    return at
                })
            }
        }

        var newestAnswer: Answer {
            lock.withLock {
                guard !tasks.isEmpty else { return .none }
                guard let answer = answers[tasks.count - 1] else { return .out }
                return answer.map { .held($0) } ?? .refused
            }
        }

        /// The newest renewal's answer, waited for: when it said held, or nil.
        func newest() async -> TimeInterval? {
            guard let task = lock.withLock({ tasks.last }) else { return nil }
            return await task.value
        }

        func settled() async {
            for task in lock.withLock({ tasks }) { _ = await task.value }
        }
    }

    private func answering(since mark: Int, choosing: @Sendable (ClaudeModel?) async -> ClaudeModel,
                           coming: (@Sendable () async -> Coming)?) async throws -> Turn? {
        let renewals = Renewals()
        // A pass told a turn is on its way renews a lease held fresh with nothing owed at once,
        // beside its read of the feed, so the renewal has answered by the time the turn is saved.
        if coming != nil, await lease.isPrimary(), await brain.owed() == nil {
            renewals.send { await self.renewFresh() }
        }
        do {
            let answered = try await answering(since: mark, renewals: renewals, choosing: choosing, coming: coming)
            await renewals.settled()
            return answered
        } catch {
            await renewals.settled()
            throw error
        }
    }

    private func answering(since mark: Int, renewals: Renewals, choosing: @Sendable (ClaudeModel?) async -> ClaudeModel,
                           coming: (@Sendable () async -> Coming)?) async throws -> Turn? {
        // The feed alone says whether anything waits: what the fetch by ID adds is only turns the
        // feed is behind on, which leave the read incomplete and the pass with nothing to do, so a
        // pass that finds nothing waiting in the feed asks CloudKit nothing more, unless it was
        // told a turn is on its way, when it waits for word of the save, or the brain has unasked
        // words, when it may ask after the lease.
        claimsIn = nil
        var seen = try await log.feed()
        // An owed reply that is in the log already, which the device that answered instead wrote,
        // is owed no more: nothing is claimed for it.
        if !(await lease.isPrimary()), let owed = await brain.owed(), let there = try await log.turn(appendedUnder: owed.nonce) {
            await brain.landed(there, nonce: owed.nonce)
        }
        var through: TurnRef?
        // True when the pass runs for words the brain said unasked and nothing else.
        var unaskedOnly = false
        waiting: while true {
            guard seen.isComplete else { return nil }
            // An owed reply is written whatever the head is: another device may have answered past
            // the turn it belongs to, and nothing else would ever write it.
            let unresolved = await brain.unresolved(), owes = await brain.owed() != nil
            if Self.awaitsReply(seen, skipping: unresolved) || owes { break }
            if await brain.unasked() != nil, Self.hasRoomForUnasked(seen), await maySayUnasked() {
                unaskedOnly = true
                break
            }
            guard let coming else { return nil }
            switch await coming() {
            case .saved(let ref):
                through = ref
                break waiting
            case .other:
                seen = try await log.feed()
            case .gone:
                return nil
            }
        }
        // A lease held fresh with nothing owed is renewed while the rest of the log is read,
        // rather than after it: one compare-and-set the server answers, sent once the feed shows a
        // turn to answer, which a claim by another device since this one last wrote refuses, and
        // then `acquire()` the long way. A pass that renewed as it began sends another only when
        // that one answered half `askWithin` ago or more, so the ask does not wait on a third.
        let fresh = await lease.isPrimary()
        let owes = await brain.owed() != nil
        let acquired = owes || !fresh
        // Nobody else is asked for the lease until this device's place in the order has come.
        if !fresh, !owes {
            let unresolved = await brain.unresolved()
            guard mayClaim(for: seen, skipping: unresolved) else { return nil }
        }
        if !acquired {
            switch renewals.newestAnswer {
            case .none, .refused: renewals.send { await self.renewFresh() }
            case .held(let at) where now() - at >= askWithin / 2: renewals.send { await self.renewFresh() }
            case .held, .out: break
            }
        }
        return try await answering(seen, through: through, unaskedOnly: unaskedOnly, since: mark, renewals: acquired ? nil : renewals,
                                   choosing: choosing)
    }

    /// The rest of a pass, from the probe beside the renewal it was handed (nil when the lease is
    /// asked for the long way).
    private func answering(_ seen: Transcript, through: TurnRef?, unaskedOnly: Bool, since mark: Int, renewals: Renewals?,
                           choosing: @Sendable (ClaudeModel?) async -> ClaudeModel) async throws -> Turn? {
        var (transcript, fetched, asked) = try await probe(seen, through: through)
        guard transcript.isComplete else { return nil }
        // When this pass last heard the lease answer that it is this device's, by a claim.
        var claimed: TimeInterval?
        if renewals == nil {
            // Unasked words move no mind: another device can have claimed, and lapsed, since
            // `maySayUnasked` said this one was the last to answer.
            let outcome = try await acquire(since: mark, ifFree: unaskedOnly)
            switch outcome {
            case .primary: break
            case .held where unaskedOnly, .vacant where unaskedOnly:
                unaskedAgain = now() + Self.unaskedPause
                return nil
            default: throw TurnRunnerError.notPrimary(outcome)
            }
            claimed = now()
            // A reply another device wrote while the lease was asked for is found by a marker
            // fetched after the claim: the one fetched with the log is from before it.
            asked.removeAll { $0 != ModelChoice.recordID }
        }
        let settled = try await settleOwed()
        if settled != nil {
            // The owed reply moved the log; what waits is read again.
            (transcript, fetched, asked) = try await probe(try await log.feed(), through: through)
        }
        let unresolved = await brain.unresolved()
        guard transcript.isComplete, Self.awaitsReply(transcript, skipping: unresolved) else {
            // Unasked words wait for the next pass when this one wrote a reply it owed.
            if let settled { return settled }
            return try await sayUnasked(continuing: transcript)
        }
        let nonce = Self.replyNonce(for: transcript.heads)
        // A head this device's brain heard before it was saved, and that reached the log some
        // other way (a limb's write, a crash before the bind): its reply is the one heard.
        // Only as the log's one head: beside another the reply answers a fork, under its nonce.
        if transcript.heads.count == 1, let person = transcript.heads.first.flatMap({ transcript[$0] }), person.role == .person {
            await brain.bind(nonce: person.nonce, person: person, reply: nonce)
        }
        let skipped = await brain.unresolved()
        let answering = transcript.heads.compactMap { transcript[$0] }
            .filter { $0.role == .person && !skipped.contains($0.ref) }
        // The reply's marker and the choice were fetched with the log's newest turns when the read
        // saw this transcript's heads waiting; otherwise they are fetched now.
        let markerID = TurnLog.markerID(appendedUnder: nonce)
        let found = asked.contains(markerID)
            ? try await log.turn(marker: fetched[markerID], nonce: nonce)
            : try await log.turn(appendedUnder: nonce)
        guard !answering.isEmpty else {
            // Settling what was owed can find the waiting turn cut off: nothing is left to answer,
            // unless the reply is there already.
            if let answered = found {
                await brain.landed(answered, nonce: nonce)
                return answered
            }
            return settled
        }
        if let answered = found {
            await brain.landed(answered, nonce: nonce)
            return answered
        }
        let said = asked.contains(ModelChoice.recordID)
            ? ModelChoice.said(by: fetched[ModelChoice.recordID])
            : ModelChoice.said(by: try await log.records([ModelChoice.recordID])[ModelChoice.recordID])
        // The choice, and whatever the brain brings for the turns (`Brain.prepare`), are waited
        // for before the lease is judged: nothing is awaited between the lease's last word and the
        // ask but the lease itself.
        let model = await choosing(said)
        await brain.prepare(answering, context: transcript.ordered.filter { turn in !answering.contains { $0.ref == turn.ref } })
        // The brain is asked only once this pass has heard the lease answer that it is this
        // device's, within `askWithin` of the ask, with nothing since having found it lost (a
        // heartbeat that met another device's claim: `isPrimary`, which asks nothing). A word
        // older than that is renewed once more; a renewal refused, or a lease found lost, is
        // asked for the long way, and the marker asked again once the lease is this device's.
        // That read is awaited after the claim, so the claim's word is judged again after it,
        // and one grown old or lost meanwhile is renewed, or the pass ends with nothing asked.
        var confirmed = if let renewals { await renewals.newest() } else { claimed }
        if let renewals, confirmed != nil, !(await stillHeld(since: confirmed)) {
            try Task.checkCancellation()
            renewals.send { await self.renewFresh() }
            confirmed = await renewals.newest()
        }
        var asks = 0
        while !(await stillHeld(since: confirmed)) {
            try Task.checkCancellation()
            guard asks < Self.leaseAsks else {
                // The store answers too slowly for a word of the lease to be fresh at the ask:
                // nothing is asked, and the pass fails as one the store did not answer.
                Perf.mark("turn.lease.stale")
                throw RecordDatabaseError.unavailable(underlying: StaleLeaseWord())
            }
            asks += 1
            let outcome = try await acquire(since: mark)
            guard case .primary = outcome else { throw TurnRunnerError.notPrimary(outcome) }
            confirmed = now()
            if let answered = try await log.turn(appendedUnder: nonce) {
                await brain.landed(answered, nonce: nonce)
                return answered
            }
        }
        let age = confirmed.map { now() - $0 } ?? 0
        return try await answer(answering, in: transcript, nonce: nonce, model: model, leaseAge: age)
    }

    /// How many times a pass asks for the lease the long way before the ask, each followed by a
    /// read of the reply's marker that the word has to outlast.
    static let leaseAsks = 2

    /// Whether the lease's word `at` (nil: none) is one the brain may be asked on: no older than
    /// `askWithin`, with the lease still held by what this device knows, which asks nothing.
    private func stillHeld(since at: TimeInterval?) async -> Bool {
        guard let at, now() - at <= askWithin else { return false }
        return await lease.isPrimary()
    }

    /// The renewal of a lease this device holds fresh, answered by the server: when it answered,
    /// on `now`, while the lease is still held, and nil otherwise. A failure to send it is not an
    /// answer, and is asked the long way too.
    private func renewFresh() async -> TimeInterval? {
        do {
            guard try await lease.heartbeat() else { return nil }
            away = false
            standing = .mine
            return now()
        } catch {
            return nil
        }
    }

    /// Asks the brain for the reply to `answering` and writes it continuing `transcript`, under
    /// `nonce`, in one batch with a heartbeat of the lease.
    private func answer(_ answering: [Turn], in transcript: Transcript, nonce: String, model: ClaudeModel,
                        leaseAge: TimeInterval) async throws -> Turn {
        let request = BrainRequest(context: transcript.ordered.filter { turn in !answering.contains { $0.ref == turn.ref } },
                                   answering: answering, parents: transcript.heads, nonce: nonce, model: model,
                                   leaseAge: leaseAge, before: transcript.before)
        let reply: Reply
        // A pass that was stopped while it read the log or renewed the lease asks nothing.
        try Task.checkCancellation()
        do {
            reply = try await asked(request)
        } catch let error where !(error is CancellationError) {
            throw TurnRunnerError.answerFailed(answering: answering, underlying: error)
        }
        // A pass that was stopped — a sign-out cancels the one in flight — writes nothing.
        try Task.checkCancellation()
        // The read the pass made is the transcript the reply continues, and the writer is not
        // asked again for its next record: one this device wrote since the read is the save's
        // to find, which takes that number or writes nothing (`TurnWriter.append`, `justRead`).
        guard let assistant = try await writer.append(.assistant, reply.text, continuing: transcript,
                                                      nonce: nonce, justRead: true, renewing: lease) else {
            // Another device took the lease: it answers from here, and nothing is heard ahead of it.
            standing = .elsewhere
            throw TurnRunnerError.displaced
        }
        await brain.landed(assistant, nonce: nonce)
        return assistant
    }

    /// Writes the reply the brain owes the log, if it owes one, and returns it: the log moved.
    /// Found already there under its nonce — another primary's, or this device's own write whose
    /// acknowledgement was lost — it is not written again and nil is returned; the brain hears
    /// where it is either way.
    @discardableResult
    private func settleOwed() async throws -> Turn? {
        guard let owed = await brain.owed() else { return nil }
        if let there = try await log.turn(appendedUnder: owed.nonce) {
            await brain.landed(there, nonce: owed.nonce)
            return nil
        }
        try Task.checkCancellation()
        guard let turn = try await writer.append(.assistant, owed.text, parents: owed.parents,
                                                 nonce: owed.nonce, renewing: lease) else {
            // Another device took the lease: it answers from here, and nothing is heard ahead of it.
            standing = .elsewhere
            throw TurnRunnerError.displaced
        }
        await brain.landed(turn, nonce: owed.nonce)
        return turn
    }

    /// Writes the oldest words the brain said unasked, continuing `transcript`, and returns their
    /// turn; nil when there are none, or when a head of the log is the person's: words that
    /// continued from it would read as its reply, so they wait until it has one.
    private func sayUnasked(continuing transcript: Transcript) async throws -> Turn? {
        guard Self.hasRoomForUnasked(transcript), let words = await brain.unasked() else { return nil }
        if let there = try await log.turn(appendedUnder: words.nonce) {
            await brain.landed(there, nonce: words.nonce)
            return nil
        }
        try Task.checkCancellation()
        let turn: Turn?
        do {
            turn = try await writer.append(.assistant, words.text, continuing: transcript, nonce: words.nonce,
                                           justRead: true, renewing: lease)
        } catch TurnLogError.incompleteTranscript {
            // The log moved since it was read: the next pass reads it again.
            return nil
        }
        guard let turn else {
            standing = .elsewhere
            throw TurnRunnerError.displaced
        }
        await brain.landed(turn, nonce: words.nonce)
        return turn
    }

    /// Whether a pass may run for unasked words alone: this device answers, or was the last to. They
    /// do not move the mind, so another device's lease is left alone though it has lapsed, and is
    /// not asked about again for `unaskedPause`, unless this device answers sooner.
    public func maySayUnasked() async -> Bool {
        if await lease.isPrimary() { return true }
        guard now() >= unaskedAgain else { return false }
        // One that could not be asked after is asked again on the next pass.
        guard let free = try? await lease.isFree() else { return false }
        if !free { unaskedAgain = now() + Self.unaskedPause }
        return free
    }

    public static let unaskedPause: TimeInterval = 300

    /// Whether words nobody asked for can go at the end of `transcript`: it has turns, and none of
    /// its heads is the person's.
    public static func hasRoomForUnasked(_ transcript: Transcript) -> Bool {
        !transcript.heads.isEmpty && !awaitsReply(transcript)
    }

    /// True when a head of the transcript is the person's, and not one of `skipping`: words
    /// nobody has answered.
    public static func awaitsReply(_ transcript: Transcript, skipping: Set<TurnRef> = []) -> Bool {
        transcript.heads.contains { transcript[$0]?.role == .person && !skipping.contains($0) }
    }

    /// The nonce of the reply to these turns, the same on every device: `answer/` and the SHA-256
    /// of the refs in sorted order, so its length is fixed however wide a fork it answers (the
    /// marker's record name carries it, and CloudKit caps a record name at 255 characters).
    public static func replyNonce(for heads: [TurnRef]) -> String {
        let canonical = heads.sorted().map(\.description).joined(separator: "\n")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return "answer/" + digest.map { String(format: "%02x", $0) }.joined()
    }
}
