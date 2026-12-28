#if os(iOS)
import AVFoundation
import Foundation
import Observation
import SwiftUI
import TopoCore

/// A microphone tapped open hands-free on a spoken turn is a conversation: Topo keeps listening,
/// ends each utterance itself when the person stops speaking (`Endpoint`), sends it through the
/// chat's own send, shuts the microphone's gate while it reads the reply, and opens it again when
/// the reading is done. Its input engine runs from the conversation's start to its end and is
/// never stopped for a reply (Daphne's half-duplex: `VoiceInput.end(keepingInput:)`,
/// `VoiceInput.reopen`), so behind the lock no input is started from the background but the
/// resume after an interruption's end. It runs in two places. In front (`inFront`), on the app's
/// own session while the app is active, begun by the tap, and ended by any press of the microphone
/// but Stop (a tap on the open microphone sends what it heard and closes it), the keyboard, the
/// chat going, an interruption, or leaving the front with nothing to carry it. Behind the lock, a
/// session or a front conversation open as Topo leaves the front is carried on the session it was
/// activated on in front, and the running input is what keeps the process alive under the
/// `audio` mode; it ends when Topo comes back to the front. Either ends after `idle` with nothing
/// said; ending one behind the lock hands the session back and lets the resident be frozen
/// (`GuestLifecycle.conversing`).
///
/// One object for the app, started beside `MicrophoneWatch`, outside any view: behind the lock
/// nothing is drawn, so nothing it needs may live in a view's `onChange`.
@MainActor
@Observable
final class Conversation {
    /// Listening this long with nothing said ends the conversation. Counted only while the
    /// microphone listens with no wait standing and nothing being read.
    static let idle: Duration = .seconds(120)
    /// How often what has arrived is taken: the detector fed its whole chunks, and the quiet
    /// counted in 100 ms frames, which is the turn's rule's own tick.
    static let feedEvery: Duration = .milliseconds(100)
    /// Feeds in a row the detector may fail on before the conversation ends with what was heard:
    /// each retries the same chunk a `feedEvery` later, so about a second of throws, since an
    /// utterance it cannot judge would otherwise never end.
    static let failuresTolerated = 9
    /// How long one feed has to answer before it counts as a failure. A verdict takes
    /// milliseconds; a Core ML call that hangs throws nothing, and ten of these end the
    /// conversation as ten throws do.
    static let feedLimit: Duration = .seconds(1)
    /// Listening this long with no samples arriving is a dead engine (a route change stops it
    /// with nothing to say so): the session is suspended and rebuilt, and a second time running ends
    /// the conversation.
    static let deafAfter: TimeInterval = 2

    private(set) var on = false
    /// The conversation is in front, on the app's own session, which a reopen may activate as a
    /// press does.
    private(set) var inFront = false

    @ObservationIgnored private let voice: VoiceInput
    @ObservationIgnored private let speaker: Speaker
    @ObservationIgnored private let endpoint: Endpoint
    @ObservationIgnored private let appActive: @MainActor () -> Bool
    @ObservationIgnored private let holding: @MainActor () -> Bool
    /// Whether a phone call the person is on is up (`CXCallObserver`): its session is the call's,
    /// so nothing is carried while one is.
    @ObservationIgnored private let otherCall: @MainActor () -> Bool
    @ObservationIgnored private let deafLimit: TimeInterval
    @ObservationIgnored private let feedWithin: Duration
    /// Times running the microphone was found deaf with no samples since: the second ends it.
    private var deafStrikes = 0
    /// Chunks in a row the detector has failed on; a verdict clears it.
    private var failures = 0
    /// The idle clock's sleep, a seam for the suite.
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    /// The chat's send (`ChatView.sendSpoken`): the row, the one nonce, the wait and the mark.
    /// Installed where the chat appears and taken away where it goes; with none, nothing is
    /// carried.
    var send: (@MainActor (String) async -> Void)? {
        didSet {
            // The chat gone behind the lock (a sign-out, a takeover): nothing heard can be sent.
            guard send == nil else { return }
            dropWhatIsDecoding()
            stop("the chat stopped answering", sending: false)
        }
    }
    /// The chat's answer to whether the open session's own destination is a send
    /// (`Dictation.sends`): dictation into the draft is never carried.
    var sends: (@MainActor () -> Bool)?
    /// Told once each conversation has ended (`GuestLifecycle.conversationEnded`).
    var ended: @MainActor () -> Void = {}

    /// Whether an interruption has taken the session (a phone call, Siri, the lock's own `.began`)
    /// and not yet ended: from its `.began` to its `.ended`.
    private var interrupted = false
    /// Whether the microphone may open, resume and take the go-ahead: in front while the app is
    /// active; behind the lock on the session the conversation was carried on, while no
    /// interruption has it. A front conversation at an inactive moment (Control Center, a lock
    /// on its way) waits for the app to be active again or the background to carry it.
    private var live: Bool { inFront ? appActive() : !interrupted }
    /// The session a front conversation was ended on: it never begins another, so a press's end
    /// does not see the session it is ending as a tap's to begin one for.
    private var frontEndedOn: Int?
    private var policy = Endpoint.Policy()
    private var fedTo = 0
    /// The feeder whose chunk is with the detector, by its serial: that chunk is past `fedTo`
    /// until its verdict is in. Set and cleared by that feeder alone, so a cancelled one still
    /// waiting on its verdict says nothing of the feeder after it.
    private var detectingBy: Int?
    private var feederSerial = 0
    /// Whether the current feeder is waiting on a verdict.
    private var detecting: Bool { detectingBy != nil && detectingBy == feederSerial }
    /// The judge this conversation's utterances end by, taken as it begins: none when Smart Turn
    /// was not loaded, and then the utterances end on Silero's silence alone.
    @ObservationIgnored private var judge: (any TurnJudge)?
    /// The turn's rule over the quiet and the judge's verdicts (`Endpoint.Judging`), started over
    /// for each utterance with its asks numbered on from the last, and how far into the sink its 100 ms frames have been counted.
    private var rule = Endpoint.Judging()
    private var framedTo = 0
    /// Where the last loud frame the rule counted ends: the speech's end, for the cough rule (`ends`).
    private var loudTo = 0
    /// Whether this utterance has logged a judge that threw: once is enough.
    private var judgeThrew = false
    /// The wait the rule is judged against, read at each verdict.
    @ObservationIgnored private let wait: @MainActor () -> TimeInterval
    private var feeder: Task<Void, Never>?
    private var idleTimer: Task<Void, Never>?
    private var reopening = false
    private var endingUtterance = false
    /// Set by a stop that drops what is open while an utterance is being decoded: the decode's
    /// words go nowhere.
    private var dropDecoded = false
    /// From a stop that sends what is open until that send has decoded it: the session is the
    /// stop's, and nothing else drops it.
    private var handingOff = false
    /// Set by the chat going while that send is decoding: its words go nowhere.
    private var dropHandoff = false
    private var lastEnd: Date?
    /// The go-ahead is owed: the conversation began, an utterance was sent, a reply waited for
    /// the microphone or was read; paid once the microphone is open, the
    /// detector has judged what it holds, nobody is speaking and nothing is on its way, at an
    /// utterance's start or as the last of those clears (Daphne's `cueOwed`).
    private var goAheadOwed = false
    /// The stretches of this utterance's samples a tone sounded into (Daphne's `holdGate`): an
    /// onset inside one is the tone's (`Endpoint.Policy.take`).
    private var gates: [Range<Int>] = []
    /// Whether this utterance has had an onset the policy gave the person (`.speech`): only then
    /// is its quiet counted for the judge, as Daphne's judge runs only on a turn an ungated onset
    /// opened. A tone's own onset, inside its gate, opens nothing for the judge to end.
    private(set) var heardOnset = false
    /// Whether the microphone came off at the interruption's start before the conversation began
    /// behind the lock, for the log.
    private var firstOff: String?

    init(voice: VoiceInput, speaker: Speaker, endpoint: Endpoint,
         appActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
         holding: @escaping @MainActor () -> Bool,
         otherCall: @escaping @MainActor () -> Bool = { false },
         deafAfter: TimeInterval = Conversation.deafAfter,
         feedWithin: Duration = Conversation.feedLimit,
         wait: @escaping @MainActor () -> TimeInterval = { QuietWait.value() },
         center: NotificationCenter = .default,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.voice = voice
        self.speaker = speaker
        self.endpoint = endpoint
        self.appActive = appActive
        self.holding = holding
        self.otherCall = otherCall
        self.deafLimit = deafAfter
        self.feedWithin = feedWithin
        self.wait = wait
        self.sleep = sleep
        self.now = now
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.beginIfCarried() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop("Topo came to the front", sending: true) }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.becameActive() }
            },
            // Both ends of an interruption: the start marks the session taken (the microphone is
            // suspended by `VoiceInput`), and the end is when iOS gives it back.
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                MainActor.assumeIsolated { self?.interruption(began: type == .began) }
            },
        ]
        speaker.sounds?.toneSounded = { [weak self] tone, length in self?.toneSounded(tone, length) }
        watch()
    }

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Whether the open session is one the lock carries rather than drops: the chat's microphone
    /// open hands-free on a spoken turn, the detector loaded, the chat's send installed, no phone
    /// call up, and the app not in front (UIKit's word, read now: SwiftUI's
    /// phase lags it).
    func carries() -> Bool {
        if on, !inFront { return true }
        // A front conversation carries where the lock would carry a session: the app no longer
        // in front and no phone call up.
        if on { return !appActive() && !otherCall() }
        return voice.listening && voice.owner == .chat && voice.handsFree
            && endpoint.ready && send != nil && sends?() == true && !appActive() && !otherCall()
    }

    /// The app is in the background: the conversation begins if the open session is one it
    /// carries. Asked by the guest's lifecycle at the same notification, so whichever hears it
    /// first begins it; answers whether one is on.
    @discardableResult
    func beginIfCarried() -> Bool {
        if on, !inFront { return true }
        if on {
            guard carries() else {
                stop("Topo left the front with nothing to carry it", sending: false, keepingDecode: true)
                return false
            }
            inFront = false
            voice.glancing = false
            AudioLog.say("conversation: carried behind the lock")
            // A reopen refused at the inactive moment before the background (no live session in
            // front) is owed now that the carried session is the one asked of.
            react()
            return true
        }
        guard carries() else { return false }
        on = true
        voice.conversing(true)
        speaker.conversing = true
        goAheadOwed = true
        gates = []
        voice.glancing = false
        AudioLog.say("conversation: begun behind the lock (\(firstOff.map { "the microphone came off at \($0)" } ?? "the microphone still running"))")
        judge = endpoint.judge
        AudioLog.say("conversation: \(endpoint.judgeLine)")
        freshUtterance()
        deafStrikes = 0
        failures = 0
        // A feeder of the last conversation still waiting on a verdict is not this one's.
        feederSerial += 1
        restartIdle()
        // Suspended at the interruption's start, it waits for the interruption's end; still
        // running, the detector is fed what the press has heard so far.
        if voice.suspended {
            if live { resume() }
        } else {
            startFeeding(reset: true)
        }
        return true
    }

    /// The scene's phase, from the chat: an open microphone is dropped as the scene goes, words
    /// and all, unless the conversation carries it; a released press's decode finishes and sends
    /// (`VoiceInput.drop`).
    func scene(_ phase: ScenePhase) {
        guard phase != .active, !carries() else { return }
        if on, inFront { return stop("Topo left the front with nothing to carry it", sending: false, keepingDecode: true) }
        voice.drop(.chat)
    }

    /// Whether the chat's open session begins a conversation in front: hands-free on a spoken
    /// turn (`sends`, so dictation into the draft never does), the detector loaded, the chat's
    /// send installed, the app in front and no phone call up.
    private var beginsInFront: Bool {
        !on && voice.listening && !voice.suspended && !voice.ending && voice.owner == .chat && voice.handsFree
            && voice.generation != frontEndedOn && endpoint.ready && send != nil && sends?() == true
            && appActive() && !otherCall()
    }

    /// The tap's session becomes the conversation's, in front: what it has heard so far is fed
    /// to the detector, as a session carried behind the lock is.
    private func beginInFront() {
        on = true
        inFront = true
        voice.conversing(true)
        speaker.conversing = true
        goAheadOwed = true
        gates = []
        AudioLog.say("conversation: begun in front")
        judge = endpoint.judge
        AudioLog.say("conversation: \(endpoint.judgeLine)")
        freshUtterance()
        deafStrikes = 0
        failures = 0
        feederSerial += 1
        restartIdle()
        startFeeding(reset: true)
    }

    /// A press of the chat's microphone, Stop's excepted (`MicPress`): it ends a conversation in
    /// front and leaves its session to the press, which does what it always does.
    func pressed() {
        guard on, inFront else { return }
        stop("a press of the microphone", sending: false, leaving: true)
    }

    /// An interruption began or ended. The start marks the session taken, whatever the app's state
    /// (`VoiceInput` suspends a carried microphone at it); the end is iOS giving it back, and a
    /// suspended microphone is resumed on it (`react`), behind the lock as in front.
    private func interruption(began: Bool) {
        interrupted = began
        guard !began, on else { return }
        AudioLog.say("conversation: the interruption ended")
        react()
    }

    /// The chat went: whatever is being decoded to be
    /// sent goes nowhere — an utterance's own end, or the handoff of a stop that sends — whether
    /// or not the conversation is still on.
    private func dropWhatIsDecoding() {
        if endingUtterance { dropDecoded = true }
        if handingOff { dropHandoff = true }
    }

    private func resume() {
        guard voice.resume() else {
            AudioLog.say("conversation: the microphone did not resume; what was heard is sent")
            return stop("the microphone did not resume", sending: true)
        }
        AudioLog.say("conversation: resumed \(inFront ? "in front" : "behind the lock")")
        // A feeder waiting on a verdict carries on once it has it: replaced, the verdict would be
        // lost, and the detector, which has already judged that chunk, would not give it again.
        if !detecting { startFeeding(reset: fedTo == 0) }
        // A reply that waited while the microphone was suspended is judged now: `listening`
        // did not change, so nothing observed fires for it.
        react()
    }

    /// The app is active again with no conversation: a session suspended at an interruption's
    /// start in front (a phone call over the open microphone) is dropped, as an interruption
    /// drops it there.
    private func becameActive() {
        // An app in front holds its session: an interruption's start whose end iOS never sent
        // (Apple: the two "get out of sync when the system can't deliver an end event") is over
        // by now, and left standing it would hold every later conversation behind the lock deaf.
        interrupted = false
        // A front conversation the app's inactive moment held back (Control Center, a lock that
        // went no further) picks up where it was.
        if on, inFront { return react() }
        guard !on, !handingOff, voice.suspended, voice.owner == .chat else { return }
        AudioLog.say("conversation: none began; the suspended microphone is dropped")
        voice.cancel(.chat)
    }

    /// The interruption's start, from `VoiceInput` (`carries` answered true): which came first.
    func noteInterruption() {
        if firstOff == nil { firstOff = "the interruption's start" }
    }

    // MARK: - Utterances

    private func startUtterance() {
        freshUtterance()
        gates = []
        // A cue the reading or the turn before it ended on is heard out over the microphone that
        // opens after it, the gate shut under it (Daphne's `earconHold`).
        if let left = speaker.earcons?.stillSounding { shutGate(for: left) }
        startFeeding(reset: true)
        restartIdle()
        payGoAhead()
    }

    /// The go-ahead, if it is owed and the microphone can take the next turn: open and running,
    /// on a live session (`live`), with nothing on its way (Daphne's `cueIfReady`).
    /// A cue that has just sounded (the earcons') was this moment's receipt, and a second would
    /// say it twice.
    private func payGoAhead() {
        guard goAheadOwed, on, live, voice.listening, !voice.suspended, !speaker.awaitingAny else { return }
        goAheadOwed = false
        if speaker.earcons?.recent(Self.earconReceipt) == true {
            return AudioLog.say("conversation: no go-ahead; a cue has just said it")
        }
        speaker.sounds?.goAhead()
    }

    /// How recently a cue stands in for the go-ahead (Daphne's `earconReceipt`).
    static let earconReceipt: Duration = .milliseconds(1500)

    /// A tone sounded into the open microphone: its gate is shut while it sounds, so the ear
    /// does not take the tone for speech.
    private func toneSounded(_ tone: KeeperSounds.Tone, _ length: Duration) {
        guard on, voice.listening, !voice.suspended else { return }
        shutGate(for: length)
    }

    /// The gate shut from now for `length`.
    private func shutGate(for length: Duration) {
        let samples = Int(Double(length.components.attoseconds) / 1e18 * Double(Ear.rate))
            + Int(length.components.seconds) * Int(Ear.rate)
        let at = voice.sink.peek(from: .max).end
        gates.append(max(0, at - Endpoint.startEarly)..<(at + samples))
    }

    /// Nothing judged yet: what the next utterance starts from.
    private func freshUtterance() {
        policy = Endpoint.Policy()
        rule.nextUtterance()
        fedTo = 0
        framedTo = 0
        loudTo = 0
        judgeThrew = false
        judgedIn = nil
        heardOnset = false
    }

    /// How the feeder waits between its passes (`feedEvery`); the suite's own sleep, so a test
    /// drives each pass by hand.
    var feedSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    #if DEBUG
    /// The votes the rule holds now, for the suite.
    var votes: Int { rule.votes }
    /// The quiet frames the rule has counted, for the suite.
    var quietFrames: Int { rule.quietFrames }
    /// The latency the end's line would say, for the suite.
    var judgedLatency: Duration? { judgedIn }
    #endif

    /// Silero's silence for this conversation's streams: the cap with a judge, the end without.
    private var silence: TimeInterval { Endpoint.silence(judged: judge != nil) }

    private func startFeeding(reset: Bool = false) {
        feeder?.cancel()
        guard let detector = endpoint.detector else { return }
        feederSerial += 1
        let serial = feederSerial
        let mine = voice.generation
        let sink = voice.sink
        let now = now
        let deafLimit = deafLimit
        let silence = silence
        let feedSleep = feedSleep
        let feedWithin = feedWithin
        feeder = Task { [weak self] in
            // A feeder replaced before it ran asks the detector nothing: its reset would land
            // among its successor's feeds and begin the stream again mid-utterance. Nothing is
            // awaited between this check and the call, and the cancel is the main actor's.
            guard !Task.isCancelled else { return }
            if reset { await detector.reset(silence: silence) }
            var heardAt = now()
            var arrived = -1
            while !Task.isCancelled {
                guard let self, self.on, self.voice.generation == mine, self.voice.listening,
                      !self.voice.suspended else { return }
                let (samples, end) = sink.peek(from: self.fedTo)
                // Deafness is the sink not growing, not an empty peek: a part-chunk left over
                // stays in every peek after the engine stops.
                if end == arrived {
                    if now().timeIntervalSince(heardAt) >= deafLimit { return self.deaf() }
                } else {
                    if arrived >= 0 { self.deafStrikes = 0 }
                    arrived = end
                    heardAt = now()
                }
                var offset = 0
                while samples.count - offset >= Endpoint.chunk {
                    let chunk = Array(samples[offset..<offset + Endpoint.chunk])
                    offset += Endpoint.chunk
                    self.detectingBy = serial
                    let place = self.fedTo
                    let answer = await Bounded.within(feedWithin) { () -> Result<Endpoint.Event?, any Error>? in
                        do { return .success(try await detector.feed(chunk, at: place)) } catch { return .failure(error) }
                    }
                    if self.detectingBy == serial { self.detectingBy = nil }
                    guard !Task.isCancelled, self.on, self.voice.generation == mine else { return }
                    guard case .success(let event)? = answer else {
                        var why = "no verdict in \(feedWithin)"
                        if case .failure(let error)? = answer { why = error.localizedDescription }
                        self.failures += 1
                        AudioLog.say("conversation: the detector failed on a chunk (\(self.failures) in a row): \(why)")
                        // The chunk stays unjudged, so it is tried again and a stop decodes it.
                        if self.failures > Self.failuresTolerated {
                            return self.stop("the detector kept failing", sending: true)
                        }
                        break
                    }
                    // Counted fed only with its verdict in: a chunk whose verdict was lost is one
                    // a stop still decodes.
                    self.fedTo += Endpoint.chunk
                    self.failures = 0
                    guard let event, let heard = self.policy.take(event, gates: self.gates) else { continue }
                    switch heard {
                    case .speech:
                        // The quiet is counted from where speech began, not from the silence
                        // before it.
                        if case .start(let at) = event { self.framedTo = max(self.framedTo, at) }
                        self.heardOnset = true
                        self.restartIdle()
                    case .ended:
                        await self.endUtterance(self.sileroEnd)
                        return
                    }
                }
                // The quiet after speech, frame by frame, for the judge.
                if let judge = self.judge, self.heardOnset, self.policy.speaking,
                   let ending = self.frames(judge, generation: mine) {
                    await self.endUtterance(ending)
                    return
                }
                // A reply waiting on this microphone, or a go-ahead owed, is judged once what was
                // heard has been.
                if self.speaker.waitingForMicrophone || self.goAheadOwed { self.react() }
                try? await feedSleep(Self.feedEvery)
            }
        }
    }

    /// The microphone listened with nothing arriving: suspended so a live session rebuilds it,
    /// once; deaf again with nothing heard since, the conversation ends with what
    /// was kept.
    private func deaf() {
        deafStrikes += 1
        guard deafStrikes < 2 else {
            return stop("the microphone stayed deaf after a rebuild", sending: true)
        }
        AudioLog.say("conversation: no samples for \(deafLimit) s; the microphone is rebuilt")
        voice.suspend("no samples arriving")
        react()
    }

    /// Counts the whole frames that have arrived since the last pass into the rule, asking the
    /// judge where it says to. Answers the end, in the log's words, if a frame reached the cap.
    private func frames(_ judge: any TurnJudge, generation: Int) -> String? {
        let (samples, _) = voice.sink.peek(from: framedTo)
        let size = Endpoint.Judging.frame
        var offset = 0
        while samples.count - offset >= size {
            let loud = Endpoint.loud(samples[offset..<offset + size])
            offset += size
            framedTo += size
            if loud { loudTo = framedTo }
            switch rule.frame(loud: loud) {
            case .none: continue
            case .ask(let n): ask(n, of: judge, generation: generation)
            case .end(let ending): if let why = ends(ending) { return why }
            }
        }
        return nil
    }

    /// Hands the judge the utterance's last eight seconds, off the main actor; the verdict counts
    /// only for the session, the utterance and the ask it was asked for.
    private func ask(_ n: Int, of judge: any TurnJudge, generation: Int) {
        let tail = voice.sink.tail(SmartTurn.windowSamples)
        Task { [weak self] in
            let verdict: Float?
            var trouble: String?
            let clock = ContinuousClock(), asked = clock.now
            do { verdict = try await judge.complete(tail) } catch {
                verdict = nil
                trouble = error.localizedDescription
            }
            self?.landed(verdict, ask: n, generation: generation, trouble: trouble, took: asked.duration(to: clock.now))
        }
    }

    private func landed(_ verdict: Float?, ask n: Int, generation: Int, trouble: String?, took: Duration) {
        // A verdict from an utterance that has ended, or a session that has, reaches nothing but
        // the ask in flight, which it was.
        guard on, voice.generation == generation, voice.listening, !endingUtterance else {
            return rule.unanswered(ask: n)
        }
        // The frames that arrived since the feeder's last pass are counted first, so a loud one
        // among them makes this verdict count for nothing, and a cap they reach is the end.
        if let judge, heardOnset, policy.speaking, let ending = frames(judge, generation: generation) {
            rule.unanswered(ask: n)
            feeder?.cancel()
            feeder = nil
            Task { await endUtterance(ending) }
            return
        }
        if let trouble, !judgeThrew {
            judgeThrew = true
            AudioLog.say("conversation: the judge failed (\(trouble)); the utterance ends on the quiet's cap")
        }
        // Speech that turned out a cough is not an utterance to end.
        if let verdict, policy.speaking {
            // The latency the end's line says is a counted verdict's, never one the rule turned away.
            if rule.counts(ask: n) { judgedIn = took }
            if case .end(let ending) = rule.verdict(verdict, ask: n, wait: wait()), let why = ends(ending) {
                feeder?.cancel()
                feeder = nil
                Task { await endUtterance(why) }
                return
            }
        } else {
            rule.unanswered(ask: n)
        }
        // A reply waiting on this microphone, or a go-ahead owed, is judged once the verdict is in.
        if speaker.waitingForMicrophone || goAheadOwed { react() }
    }

    /// An end the judge or the cap reached, in the log's words, given only over speech Silero's
    /// own end would take for an utterance: `minSpeech` of it, counted from its onset to the end of
    /// its last loud frame (`loudTo`), which a rule started again does not move. Shorter, it is a cough, as it would be at Silero's end: the rule starts again
    /// and the end is Silero's to judge.
    private func ends(_ ending: Endpoint.Judging.Ending) -> String? {
        guard policy.long(through: loudTo) else {
            AudioLog.say("conversation: no end on under \(Endpoint.minSpeech) s of speech; Silero's end judges it")
            rule.again()
            return nil
        }
        return said(ending)
    }

    private func said(_ ending: Endpoint.Judging.Ending) -> String {
        switch ending {
        case .judged(let p, let quiet):
            return String(format: "complete %.2f after %.1f s quiet", p, quiet) + judged
        case .quiet(let quiet):
            return String(format: "%.1f s of quiet", quiet) + lastVerdict
        }
    }

    private var lastVerdict: String {
        rule.lastVerdict.map { String(format: "; last verdict %.2f", $0) + judged } ?? "; no verdict"
    }

    /// How long the last verdict took, from the ask to its answer: the judge's latency on this
    /// phone, said on the end's line rather than a line per ask.
    private var judgedIn: Duration?
    private var judged: String { judgedIn.map { ", judged in \(SmartTurn.ms($0))" } ?? "" }

    /// Silero's end, in the log's words: the cap's spelling, the listener named.
    private var sileroEnd: String {
        String(format: "Silero's %.1f s of quiet", silence) + (judge == nil ? "" : lastVerdict)
    }

    /// The utterance has ended, `why` saying how: it is decoded as a release decodes it, the next
    /// one opens at once unless a reply is to be read first, and the words are sent after, so the
    /// send's wait for its turn is not time the microphone is deaf. A detected end is a release:
    /// it is held from here as a thumb's is (`Speaker.releasing`), the speaker's account of a turn
    /// on its way, until the send has taken its turn's wait, or at once when nothing is sent.
    private func endUtterance(_ why: String) async {
        guard on, voice.listening, !endingUtterance else { return }
        endingUtterance = true
        lastEnd = now()
        feeder = nil
        AudioLog.say("conversation: ended an utterance (\(why))")
        let release = speaker.releasing()
        // The engine runs on with the gate shut (Daphne's half-duplex): the next utterance opens
        // the gate again rather than starting an input, which behind the lock would be one
        // started from the background.
        let heard = await voice.end(as: .chat, keepingInput: true)
        endingUtterance = false
        let dropped = dropDecoded
        dropDecoded = false
        // The next utterance starts unjudged: speech already sent is not speech going on.
        freshUtterance()
        if dropped {
            release.map { speaker.released($0, "its words were dropped") }
            AudioLog.say("conversation: the utterance being decoded was dropped (the chat went)")
        } else if !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let send {
            // The turn sent owes the go-ahead, paid once nothing is on its way: its reply's wait,
            // taken by the send, holds it back until the reply has been read.
            goAheadOwed = true
            let speaker = speaker
            Task {
                defer { release.map { speaker.released($0, "its send took no wait") } }
                speaker.sending(under: release)
                await send(heard)
            }
        } else {
            release.map { speaker.released($0, "it heard nothing to send") }
        }
        react()
    }

    // MARK: - The microphone and the reading

    /// Keeps the microphone open exactly while the conversation is on and the speaker is neither
    /// reading nor holding a reply for the microphone to close.
    private func watch() {
        withObservationTracking {
            _ = voice.listening
            _ = voice.suspended
            _ = voice.handsFree
            _ = speaker.speaking
            _ = speaker.waitingForMicrophone
            _ = speaker.awaitingAny
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.react()
                self.watch()
            }
        }
    }

    /// Whether the detector has been fed everything the sink holds but the part-chunk it is
    /// waiting to fill, and no verdict of the judge's is in flight: until then, an utterance with
    /// nothing said in it is not known to be one.
    private var caughtUp: Bool {
        !detecting && rule.inFlight == nil && voice.sink.peek(from: .max).end - fedTo < Endpoint.chunk
    }

    private func react() {
        if beginsInFront { return beginInFront() }
        guard on, !endingUtterance else { return }
        // A reply waiting on the microphone or being read owes the go-ahead for the microphone
        // that opens after it.
        if speaker.speaking || speaker.waitingForMicrophone { goAheadOwed = true }
        if voice.listening, !voice.suspended, speaker.waitingForMicrophone, !policy.speaking, caughtUp {
            // A reply, or a part the guest wrote of one, waits over an utterance with nothing said
            // in it: the microphone closes unsent, and it is read.
            AudioLog.say("conversation: a reply or a part of one waits over silence; the microphone's gate shuts for it")
            feeder?.cancel()
            feeder = nil
            voice.cancel(.chat, keepingInput: true)
            return
        }
        if voice.suspended, live, !voice.ending {
            // Suspended with a live session (the interruption over, or the app active in front):
            // resumed, whatever suspended it.
            return resume()
        }
        if live, voice.keptOwed == .chat, !voice.listening, speaker.speaking || speaker.waitingForMicrophone {
            // The input kept under a reading, stopped at the interruption's start, runs again
            // with its gate shut at the interruption's end, the one moment the background may
            // activate: the reading's end opens its gate rather than starting an input then.
            guard voice.restoreKept() else {
                return stop("the kept input did not start again", sending: false)
            }
        }
        // The microphone open, every whole chunk it holds judged, and nothing on its way or being
        // said: an owed go-ahead is paid (the conversation's start, a wait that has ended under an
        // open microphone), never over a whole chunk the detector has yet to judge; an onset in
        // the part-chunk still filling is the go-ahead's gate's, and its words are sent if they
        // run on past it by more than the detector's lateness.
        // Not while a reopen is landing: its utterance's start pays it, after the gates are reset.
        if voice.listening, !voice.suspended, !reopening, caughtUp, !policy.speaking, !speaker.speaking,
           !speaker.waitingForMicrophone {
            payGoAhead()
        }
        guard !voice.listening, !reopening, live, !speaker.speaking, !speaker.waitingForMicrophone else { return }
        reopening = true
        Task { await reopen() }
    }

    private func reopen() async {
        // The session taken between `react` and this task: nothing opens on a session the
        // background cannot activate.
        guard on, live else {
            reopening = false
            return
        }
        let opened = await voice.reopen(as: .chat, live: { [weak self] in self?.live ?? false })
        reopening = false
        guard on else {
            if opened { voice.cancel(.chat) }
            return
        }
        guard opened else {
            // Refused as the session stopped being live while the permission answered (an
            // interruption, or the lock's inactive moment landing on a front conversation): it
            // opens again once there is a live session.
            if !live {
                return AudioLog.say("conversation: the reopen was refused with no live session (\(voice.refusal ?? "refused")); it opens again once there is one")
            }
            AudioLog.say("conversation: the microphone did not open again (\(voice.refusal ?? "refused"))")
            return stop("the microphone did not open again", sending: false)
        }
        let gap = lastEnd.map { Int(now().timeIntervalSince($0) * 1000) }
        AudioLog.say("conversation: reopened\(gap.map { " after \($0) ms" } ?? "")")
        // A reading begun while it opened: the microphone does not hear it, and its engine runs on
        // under the reading with the gate shut.
        if speaker.speaking || speaker.waitingForMicrophone {
            voice.cancel(.chat, keepingInput: true)
            return
        }
        startUtterance()
    }

    // MARK: - The end

    private func restartIdle() {
        idleTimer?.cancel()
        let sleep = sleep
        idleTimer = Task { [weak self] in
            do { try await sleep(Self.idle) } catch { return }
            guard let self, self.on, !Task.isCancelled else { return }
            // A microphone suspended this long is a dead one, whatever waits: what it kept is
            // sent and the conversation ends, so nothing holds the session and the resident for it.
            if self.voice.suspended {
                return self.stop("two minutes with the microphone suspended", sending: true)
            }
            // A wait standing, a reading or an utterance under way is not idleness: the clock
            // starts again.
            if self.endingUtterance || self.holding() || self.speaker.speaking
                || (self.policy.speaking && self.voice.listening) {
                self.restartIdle()
                return
            }
            self.stop("two minutes with nothing said", sending: false)
        }
    }

    /// Ends the conversation: what is open is sent once if `sending` and it held speech, or
    /// dropped; the input kept through the readings is stopped, which lets the session go, and
    /// the guest's lifecycle told. Nothing when none is on.
    /// `leaving` leaves the open session to a press, untouched, and an utterance being decoded is
    /// still sent: the judge ended it before the press.
    /// `keepingDecode` leaves an utterance being decoded to be sent, as a released press's decode
    /// is: the judge ended it before the scene, the background or an interruption did.
    func stop(_ why: String, sending: Bool, leaving: Bool = false, keepingDecode: Bool = false) {
        guard on else { return }
        on = false
        if inFront { frontEndedOn = voice.generation }
        inFront = false
        speaker.conversing = false
        goAheadOwed = false
        firstOff = nil
        // Read before the feeder goes: a chunk with the detector, or any sample not yet fed — a
        // word shorter than a chunk included — is unjudged.
        let unjudged = detecting || voice.sink.peek(from: .max).end > fedTo
        feeder?.cancel()
        feeder = nil
        idleTimer?.cancel()
        idleTimer = nil
        voice.glancing = true
        AudioLog.say("conversation: ended (\(why))")
        let send = send
        if endingUtterance {
            // The decode under way finishes the open utterance: sent, or dropped with the end.
            if !sending, !leaving, !keepingDecode { dropDecoded = true }
        } else if !leaving, voice.owner == .chat {
            // Samples the detector has not judged — a suspended session's, a chunk with it or
            // not yet fed — are decoded, and silence decodes to nothing.
            if voice.listening, sending, policy.speaking || voice.suspended || unjudged {
                handingOff = true
                dropHandoff = false
                // Held as a release is, as an utterance's end is: the decode and the send are a
                // turn on its way, and behind the lock the session is not let go between the
                // microphone closing and the send's wait.
                let release = speaker.releasing()
                let speaker = speaker
                Task {
                    let heard = await voice.end(as: .chat)
                    handingOff = false
                    // The chat went while it decoded: unsent.
                    let dropped = dropHandoff
                    dropHandoff = false
                    if dropped {
                        release.map { speaker.released($0, "its words were dropped") }
                        AudioLog.say("conversation: the handoff being decoded was dropped (the chat went)")
                    } else if !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let send {
                        defer { release.map { speaker.released($0, "its send took no wait") } }
                        speaker.sending(under: release)
                        await send(heard)
                    } else {
                        release.map { speaker.released($0, "it heard nothing to send") }
                    }
                }
            } else {
                voice.cancel(.chat)
            }
        }
        // The engine kept running through the readings is the conversation's: it stops with it,
        // and the session the conversation kept is let go after it.
        voice.stopKeptInput("the conversation ended")
        voice.conversing(false)
        ended()
    }
}
#endif
