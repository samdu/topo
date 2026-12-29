import Foundation
import Testing
import TopoCore
import TopoCoreTesting
import TopoTurn
@testable import TopoMind

/// The reply as the hub's mind writes it, handed to the nudge that asked for its turn's.
final class Frames: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [ReplyFrame] = []
    var frames: [ReplyFrame] { lock.withLock { all } }
    var hand: ReplyCast.Hand { { [self] frame in lock.withLock { all.append(frame) } } }

    /// The words the frames draw, built as the phone builds them (`ReplyWords`).
    var words: String {
        var messages: [String] = []
        for frame in frames {
            switch frame {
            case .turn: messages = []
            case .message: messages.append("")
            case .text(let more):
                if messages.isEmpty { messages.append("") }
                messages[messages.count - 1] += more
            case .tool, .cut, .thinking, .using, .used: break
            }
        }
        return messages.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n\n")
    }
}

@Suite(.serialized) struct HubStreamTests {
    func quiet(_ h: HubRig) -> HubMind { h.hub(still: StillClock()) }

    func started(_ hub: HubMind) async -> Bool {
        await eventually { let s = await hub.snapshot(); return s.holds && s.passes == 1 && s.lastPass != nil }
    }

    @Test func theReplysPiecesReachTheNudgeInOrderBeforeThePassEnds() async throws {
        let h = try HubRig()
        let hub = quiet(h)
        await hub.turnOn()
        #expect(await started(hub))
        let lease = try #require(await h.lease())
        let person = try await h.phoneSays("STREAM please")
        let frames = Frames()
        let answered = AnswerBox<Bool>()
        Task {
            let read = await hub.nudge(holder: lease.holder, epoch: lease.epoch, mark: HubMind.mark(of: person.nonce), stream: frames.hand)
            answered.lock.withLock { answered.value = read }
        }
        // The reply's words arrive while the mind is still on the turn, held before its result.
        #expect(await eventually { frames.words == "One. Two.\n\nThree." })
        // Mutant: frames handed at the pass's end, or the turn's own pieces held back.
        #expect(answered.lock.withLock { answered.value } == nil)
        #expect(try await h.replies().isEmpty)
        #expect(frames.frames.first == .turn([person.ref]))
        // The reply's own pieces, in order; what the mind was doing between them is told beside.
        let pieces = frames.frames.filter {
            switch $0 {
            case .thinking, .using, .used: false
            default: true
            }
        }
        #expect(pieces == [.turn([person.ref]), .message, .text("One. "), .text("Two."), .tool, .message, .text("Three.")])
        // The tool call is told by its name and id alone (Bash writes no file, so no path, and
        // this call has no description, so no summary), then its outcome and size.
        let thoughts = frames.frames.filter { if case .thinking = $0 { true } else { false } }
        let told = frames.frames.filter { !pieces.contains($0) && !thoughts.contains($0) }
        // The thought is told begun (at its block's start and again when whole), then by its id,
        // the input's and its place, and no frame carries what it was.
        #expect(thoughts.dropLast() == [.thinking(), .thinking()])
        // Its id names the input it answers, a fresh uuid each, so no two replies share one.
        let input = try #require(h.rig.lines("inputs.jsonl").last { ($0["content"] as? String)?.contains("STREAM please") == true }?["uuid"] as? String)
        guard case .thinking(let thought?)? = thoughts.last, thought == "thought-\(input)-1" else {
            Issue.record("no thought told by an id of its reply's input \(input): \(thoughts)"); return
        }
        #expect(!frames.frames.contains { String(decoding: $0.line, as: UTF8.self).contains("SECRET-THOUGHT") })
        guard case .using("Bash", nil, let id?, nil)? = told.first else { Issue.record("no call told: \(told)"); return }
        #expect(told == [.using(name: "Bash", path: nil, id: id), .used(id: id, ok: true, size: "file-a\nSECRET-OUT".utf8.count)])
        // The call in full is kept for the phone that asks, by the turn's mark and the call's id,
        // and for no other turn's mark; nothing of a sub-agent's is kept.
        let mark = HubMind.mark(of: person.nonce)
        let step = await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: id)
        #expect(step == StepContent(input: "command: ls SECRET", output: "file-a\nSECRET-OUT", ok: true))
        // The thought's text is kept the same way, as a step whose input it is, done.
        #expect(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: thought)
                == StepContent(input: "weigh SECRET-THOUGHT", output: "", ok: true))
        #expect(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: "00000000", id: thought) == nil)
        #expect(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: "00000000", id: id) == nil)
        #expect(await hub.step(holder: lease.holder, epoch: lease.epoch + 1, mark: mark, id: id) == nil)
        #expect(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: "toolu_sub") == nil)
        // Nothing of the tool call's input or of the sub-agent's words is handed.
        #expect(!frames.frames.contains { if case .text(let t) = $0 { t.contains("SECRET") || t.contains("SUBAGENT") } else { false } })
        try Data().write(to: h.rig.log.appending(path: "release"))
        #expect(await eventually { answered.lock.withLock { answered.value } == true })
        // What was streamed is the reply the log holds, byte for byte, and no `cut` ends it.
        #expect(try await h.replies().map(\.text) == [frames.words])
        #expect(!frames.frames.contains(.cut))
        try #require(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: id) != nil)
        // A step whose lease was found held while the mind turned off answers nothing.
        #expect(await stepRaced(hub, lease, mark, id) { await hub.turnOff() } == nil)
        // A mind stopped keeps no step, and no thought.
        #expect(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: id) == nil)
        #expect(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: thought) == nil)
    }

    /// The mind's three ways of stopping each let go of every step kept, read off the cast itself
    /// rather than through `HubMind.step`, which a stopped mind refuses whatever is kept: turned
    /// off, quit, and halted (here by a turn that stalls).
    @Test(arguments: ["turnOff", "shutdown", "halt"])
    func everyStopForgetsTheStepsKept(_ how: String) async throws {
        // A short silence for the halt alone, which a turn that stalls is.
        let h = try HubRig(silence: how == "halt" ? .seconds(1) : NativeBrain.standardSilence)
        let hub = h.hub()
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().holds })
        // The fake waits for the release before its result; it is there from the start.
        try Data().write(to: h.rig.log.appending(path: "release"))
        let person = try await h.phoneSays("STREAM please")
        #expect(try await eventually { try await h.replies().count == 1 })
        let input = try #require(h.rig.lines("inputs.jsonl").last { ($0["content"] as? String)?.contains("STREAM please") == true }?["uuid"] as? String)
        let mark = HubMind.mark(of: person.nonce), thought = "thought-\(input)-1"
        #expect(hub.cast.step(mark, thought) == StepContent(input: "weigh SECRET-THOUGHT", output: "", ok: true))
        switch how {
        case "turnOff":
            await hub.turnOff()
        case "shutdown":
            await hub.shutdown()
        default:
            _ = try await h.phoneSays("HANG then")
            #expect(await eventually { if case .stopped(.stalled) = await hub.snapshot().phase { true } else { false } })
        }
        #expect(hub.cast.step(mark, thought) == nil, "a mind stopped by \(how) still keeps the thought")
        await hub.turnOff()
    }

    @Test func aStepAskedAsTheMindSleepsAnswersNothing() async throws {
        let h = try HubRig()
        let hub = quiet(h)
        await hub.turnOn()
        #expect(await started(hub))
        let lease = try #require(await h.lease())
        let person = try await h.phoneSays("STREAM please")
        let mark = HubMind.mark(of: person.nonce), frames = Frames()
        let answered = AnswerBox<Bool>()
        Task {
            let read = await hub.nudge(holder: lease.holder, epoch: lease.epoch, mark: mark, stream: frames.hand)
            answered.lock.withLock { answered.value = read }
        }
        #expect(await eventually { frames.frames.contains { if case .used = $0 { true } else { false } } })
        guard case .used(let id?, _, _)? = frames.frames.first(where: { if case .used = $0 { true } else { false } }) else {
            Issue.record("no call"); return
        }
        try Data().write(to: h.rig.log.appending(path: "release"))
        #expect(await eventually { answered.lock.withLock { answered.value } == true })
        try #require(await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: id) != nil)
        #expect(await stepRaced(hub, lease, mark, id) { await hub.willSleep() } == nil)
        await hub.didWake()
        await hub.turnOff()
    }

    /// A step asked for, held once its lease is found held until `stop` has run.
    private func stepRaced(_ hub: HubMind, _ lease: Lease, _ mark: String, _ id: String,
                           stop: () async -> Void) async -> StepContent? {
        let (held, heldGo) = AsyncStream<Void>.makeStream()
        let (release, releaseGo) = AsyncStream<Void>.makeStream()
        await hub.onStepHeld {
            heldGo.yield()
            for await _ in release { break }
        }
        let asked = Task { await hub.step(holder: lease.holder, epoch: lease.epoch, mark: mark, id: id) }
        // A step answered before it was held ends the wait too, as a failure: the race was never run.
        Task { _ = await asked.value; heldGo.finish() }
        var wasHeld = false
        for await _ in held { wasHeld = true; break }
        guard wasHeld else {
            Issue.record("the step was answered before it was held")
            await hub.onStepHeld(nil)
            return await asked.value
        }
        await stop()
        // The cast holds the call again, so only the guard read after the lease answers nothing.
        let turn = Turn(ref: TurnRef(device: DeviceID("ios-1"), sequence: 1), parents: [], role: .person, text: "t",
                        at: Date(), nonce: mark + "-0000")
        hub.cast.begin([turn])
        hub.cast.keep(.call(id: id, input: "again"))
        #expect(hub.cast.step(mark, id) != nil)
        releaseGo.yield()
        let answer = await asked.value
        await hub.onStepHeld(nil)
        return answer
    }

    @Test func aNudgeForAnotherTurnIsHandedNothing() async throws {
        let h = try HubRig()
        let hub = quiet(h)
        await hub.turnOn()
        #expect(await started(hub))
        let lease = try #require(await h.lease())
        try await h.phoneSays("STREAM please")
        try Data().write(to: h.rig.log.appending(path: "release"))
        let frames = Frames()
        // Mutant: every follower handed every reply.
        #expect(await within(15) { await hub.nudge(holder: lease.holder, epoch: lease.epoch, mark: "zz99zz99", stream: frames.hand) } == true)
        #expect(try await h.replies().count == 1)
        #expect(frames.frames.isEmpty)
        await hub.turnOff()
    }

    @Test func aNudgeThatComesMidReplyIsHandedWhatItMissedFirst() async throws {
        let h = try HubRig()
        let hub = quiet(h)
        await hub.turnOn()
        #expect(await started(hub))
        let lease = try #require(await h.lease())
        let person = try await h.phoneSays("STREAM please")
        let mark = HubMind.mark(of: person.nonce)
        // The first nudge starts the pass; a second phone's comes once words are written.
        let early = Frames()
        Task { _ = await hub.nudge(holder: lease.holder, epoch: lease.epoch, mark: mark, stream: early.hand) }
        #expect(await eventually { early.words.hasPrefix("One. Two.") })
        let late = Frames()
        let answered = AnswerBox<Bool>()
        Task {
            let read = await hub.nudge(holder: lease.holder, epoch: lease.epoch, mark: mark, stream: late.hand)
            answered.lock.withLock { answered.value = read }
        }
        #expect(await eventually { late.words == "One. Two.\n\nThree." })
        // Mutant: a follower handed only what is written after it came.
        #expect(late.frames.first == .turn([person.ref]))
        try Data().write(to: h.rig.log.appending(path: "release"))
        #expect(await eventually { answered.lock.withLock { answered.value } == true })
        await hub.turnOff()
    }

    /// A turn the mind is cut off on (here a stall) ends its stream with `.cut`, which a phone
    /// tells apart from a dropped socket; a reply that lands ends with none.
    @Test func aTurnCutOffEndsItsStreamWithACut() async throws {
        let h = try HubRig(silence: .seconds(2))
        let hub = quiet(h)
        await hub.turnOn()
        #expect(await started(hub))
        let lease = try #require(await h.lease())
        let person = try await h.phoneSays("STREAM please")
        let frames = Frames()
        let answered = AnswerBox<Bool>()
        Task {
            let read = await hub.nudge(holder: lease.holder, epoch: lease.epoch, mark: HubMind.mark(of: person.nonce), stream: frames.hand)
            answered.lock.withLock { answered.value = read }
        }
        #expect(await eventually { frames.words.hasPrefix("One.") })
        // Mutant: no `cut` handed when the brain's answer throws.
        #expect(await eventually { frames.frames.last == .cut })
        #expect(frames.frames.filter { $0 == .cut }.count == 1)
        #expect(await eventually { answered.lock.withLock { answered.value } == false })
        #expect(try await h.replies().isEmpty)
        await hub.turnOff()
    }

    /// The hub's switch for streaming, turned off mid-reply, stops the stream it is handed through:
    /// nothing more of the reply's words, while a `cut` still goes.
    @Test func aGatedHandStopsAtTheFirstFrameWithTheGateShut() {
        let frames = Frames()
        let on = AnswerBox<Bool>()
        on.lock.withLock { on.value = true }
        let hand = ReplyCast.gated(frames.hand, while: { on.lock.withLock { on.value } ?? false })
        hand(.turn([TurnRef(device: DeviceID("phone-a"), sequence: 1)])); hand(.message); hand(.text("One. "))
        on.lock.withLock { on.value = false }
        hand(.text("Two."))
        // Mutant: the gate read only when the follower began.
        on.lock.withLock { on.value = true }
        hand(.text("Three."))
        hand(.cut)
        #expect(frames.words == "One. ")
        #expect(frames.frames.last == .cut)
    }

    @Test func aStreamEndsWithTheMindAndHandsNothingAfter() async throws {
        let h = try HubRig()
        let hub = quiet(h)
        await hub.turnOn()
        #expect(await started(hub))
        let lease = try #require(await h.lease())
        let person = try await h.phoneSays("STREAM please")
        let frames = Frames()
        let answered = AnswerBox<Bool>()
        Task {
            let read = await hub.nudge(holder: lease.holder, epoch: lease.epoch, mark: HubMind.mark(of: person.nonce), stream: frames.hand)
            answered.lock.withLock { answered.value = read }
        }
        #expect(await eventually { frames.words.hasPrefix("One.") })
        await hub.turnOff()
        #expect(await eventually { answered.lock.withLock { answered.value } == false })
        // The turn the stop cut off ends with a `cut`, before the nudge is answered.
        #expect(frames.frames.last == .cut)
        let count = frames.frames.count
        try Data().write(to: h.rig.log.appending(path: "release"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(frames.frames.count == count)
        #expect(try await h.replies().isEmpty)
    }
}
