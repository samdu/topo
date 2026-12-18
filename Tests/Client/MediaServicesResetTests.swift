import AVFoundation
import ObjectiveC
import TopoCore
import UIKit
import XCTest

@testable import Topo

/// The seams the audio paths are built from, all writing to one log so the order they ran in is
/// observed rather than inferred: the audio session's configure step, the engine factory (the
/// microphone's and the play queue's alike), and the reader of the input node's two formats.
@MainActor
final class Seams {
    /// What ran, in the order it ran. Written from the input's queue too (`makeEngine`,
    /// `readFormats`), under `lock`; the suite reads it on the main actor once the open has answered.
    nonisolated(unsafe) private(set) var lines: [String] = []
    /// Guards what the input's queue writes.
    nonisolated let lock = NSRecursiveLock()
    /// The record flag each configure was asked for, which is how a released claim is seen.
    nonisolated(unsafe) private(set) var records: [Bool] = []
    /// Whether each configure was asked for the voice processing mode, beside `records`.
    nonisolated(unsafe) private(set) var modes: [Bool] = []
    /// Set to make the configure step throw, as an activation refused behind Settings does.
    nonisolated(unsafe) var activationError: Error?
    /// What the format reader reports in place of the engine's own formats; nil leaves it
    /// reading the node, which is how a test that installs a tap gets a format the node accepts.
    nonisolated(unsafe) var stubFormats: (client: AVAudioFormat, hardware: AVAudioFormat)?
    /// The client format the reader last handed over, which is the object the tap must carry.
    nonisolated(unsafe) private(set) var lastClient: AVAudioFormat?
    nonisolated(unsafe) private(set) var engines: [AVAudioEngine] = []
    /// Whether each input engine was made, its formats read and its voice processing set off the
    /// main thread, in the order they ran.
    nonisolated(unsafe) private(set) var offMain: [Bool] = []
    /// The microphone's engines made, play engines left out.
    var inputEngines: Int { engines.filter { $0 is CapturingEngine }.count }
    /// The play queue's engine last made: the one a test renders to hear a reading out.
    var playEngine: AVAudioEngine? { engines.last { !($0 is CapturingEngine) } }
    nonisolated(unsafe) private(set) var formatReads = 0
    /// Each voice processing a press asked its engine for, with the format reads, whether the
    /// engine was running and how many configures the session had been asked for at that moment: the offline engine has no voice unit to turn on.
    nonisolated(unsafe) private(set) var processing: [(on: Bool, formatReads: Int, running: Bool, configures: Int)] = []
    /// Set to make the voice processing step throw, as a node that will not take the unit does.
    nonisolated(unsafe) var processingError: Error?

    struct Refused: Error {}

    /// Drops what has been logged, so a test asserts on the order of the part it is about rather
    /// than on the setup in front of it.
    func forget() {
        lock.lock(); defer { lock.unlock() }
        lines = []
        records = []
        modes = []
        deactivations = []
    }

    /// Called at each configure, before it answers: what a test reads of the moment the session
    /// is activated.
    nonisolated(unsafe) var onConfigure: (@Sendable () -> Void)?

    /// The app away from the front, as iOS judges a session there: set by a test once it has left
    /// the front. A configure while away is refused, as a session activated or reconfigured from
    /// the background is (#90), except while an interruption's end is being handled (`resume(_:)`); and while
    /// away, an input node under a session last configured for playback reports no input.
    nonisolated(unsafe) var away = false
    nonisolated(unsafe) private var resuming = false
    /// What the session was last configured for, which `forget()` leaves standing.
    nonisolated(unsafe) private var configuredRecord: Bool?

    /// An interruption's end: iOS gives the session back, and a configure that resumes it from the
    /// background is allowed while the end is being handled, from `resume(true)`, just before the
    /// end is posted, to `resume(false)` once its handlers have run. Nothing is banked past it, so
    /// a configure moved to a later moment is refused as iOS would refuse it.
    func resume(_ open: Bool) {
        lock.lock(); defer { lock.unlock() }
        resuming = open
    }

    nonisolated func configure(_ record: Bool, _ processed: Bool) throws {
        onConfigure?()
        lock.lock(); defer { lock.unlock() }
        if away, !resuming {
            lines.append("activate refused away")
            throw Refused()
        }
        records.append(record)
        modes.append(processed)
        configuredRecord = record
        if let activationError {
            lines.append("activate failed")
            throw activationError
        }
        lines.append("activate ok")
    }

    /// Each hand-back: whether other audio was told it may resume.
    nonisolated(unsafe) private(set) var deactivations: [Bool] = []
    /// Set to make a deactivation throw, as one with an engine still rendering is refused.
    nonisolated(unsafe) var deactivationError: Error?

    nonisolated func deactivate(_ notifyingOthers: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        if let deactivationError {
            lines.append("deactivate failed")
            throw deactivationError
        }
        deactivations.append(notifyingOthers)
        lines.append(notifyingOthers ? "handed back" : "deactivated")
    }

    /// An engine in offline manual rendering: it starts, and its input node hands over a format
    /// and takes a tap, on a host with no audio device at all. Its input node records the format
    /// each tap is installed with.
    nonisolated func makeEngine() -> AVAudioEngine {
        lock.lock(); defer { lock.unlock() }
        offMain.append(!Thread.isMainThread)
        lines.append("engine made")
        let engine = CapturingEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        try? engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        engines.append(engine)
        return engine
    }

    nonisolated func process(_ engine: AVAudioEngine, _ on: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        offMain.append(!Thread.isMainThread)
        processing.append((on, formatReads, engine.isRunning, records.count))
        if let processingError { throw processingError }
    }

    nonisolated func readFormats(_ engine: AVAudioEngine) -> (client: AVAudioFormat, hardware: AVAudioFormat) {
        lock.lock(); defer { lock.unlock() }
        offMain.append(!Thread.isMainThread)
        lines.append("formats read")
        formatReads += 1
        let playback = away && configuredRecord == false
        let none = StubFormat(rate: 0, channels: 1)!
        let read = stubFormats ?? (playback ? (none, none) : (engine.inputNode.outputFormat(forBus: 0),
                                                            engine.inputNode.inputFormat(forBus: 0)))
        lastClient = read.client
        return read
    }

    /// How many of the next play engines refuse to start, which is the media server saying no to
    /// an engine built under a session something else still holds.
    var playEngineRefusals = 0
    /// Every `start()` of a play engine, the dropped ones included: a test that stops an engine
    /// as a reset leaves it reads here whether anything started it again.
    nonisolated(unsafe) var playEngineStarts = 0

    /// The play queue's engine: offline manual rendering, so it starts and plays on a host with
    /// no audio device, and its player reclassed so every buffer scheduled on it is counted.
    func makePlayEngine(rate: Int) -> AVAudioEngine {
        lock.lock(); defer { lock.unlock() }
        lines.append("engine made")
        let engine = CapturingPlayEngine()
        engine.seams = self
        if playEngineRefusals > 0 {
            playEngineRefusals -= 1
            engine.refusesToStart = true
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
        try? engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        engines.append(engine)
        return engine
    }
}

/// An input node that remembers the format each tap was installed with. The engine's own node is
/// reclassed into this on the way out of `inputNode`: `AVAudioInputNode` cannot be constructed, and
/// this subclass adds no storage, so the instance's layout is the one it already had.
final class CapturingInputNode: AVAudioInputNode {
    /// The last format a tap was installed with, anywhere. The suite is serial on the main actor.
    nonisolated(unsafe) static var installed: AVAudioFormat?
    /// The last tap block installed, anywhere: what a test calls to be the audio thread handing
    /// the tap a buffer, which the offline engine never does by itself.
    nonisolated(unsafe) static var tap: AVAudioNodeTapBlock?

    override func installTap(onBus bus: AVAudioNodeBus, bufferSize: AVAudioFrameCount,
                             format: AVAudioFormat?, block: @escaping AVAudioNodeTapBlock) {
        CapturingInputNode.installed = format
        CapturingInputNode.tap = block
        super.installTap(onBus: bus, bufferSize: bufferSize, format: format, block: block)
    }
}

/// A player node that remembers every buffer it was asked to schedule, which is the audio the
/// queue actually let through. Reclassed on the way through `attach`, as the input node is: the
/// play queue constructs its own player, and this subclass adds no storage, so the instance's
/// layout is the one it already had.
final class CapturingPlayerNode: AVAudioPlayerNode {
    /// The frame count of every buffer scheduled, anywhere, in order. The suite is serial on the
    /// main actor; a test that reads it clears it first.
    nonisolated(unsafe) static var scheduled: [AVAudioFrameCount] = []
    /// The loudest sample of each, in the same order: what a buffer that should be silence holds.
    nonisolated(unsafe) static var peaks: [Float] = []

    override func scheduleBuffer(_ buffer: AVAudioPCMBuffer,
                                 completionCallbackType: AVAudioPlayerNodeCompletionCallbackType,
                                 completionHandler: AVAudioPlayerNodeCompletionHandler?) {
        CapturingPlayerNode.scheduled.append(buffer.frameLength)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength))
        CapturingPlayerNode.peaks.append(samples.reduce(0) { max($0, abs($1)) })
        super.scheduleBuffer(buffer, completionCallbackType: completionCallbackType,
                             completionHandler: completionHandler)
    }
}

private final class CapturingPlayEngine: AVAudioEngine {
    /// Set by the seams: `start()` throws, as the media server refuses one under a session
    /// another app is holding.
    var refusesToStart = false
    /// Counts the starts (`Seams.playEngineStarts`).
    weak var seams: Seams?

    struct WillNotStart: Error {}

    override func attach(_ node: AVAudioNode) {
        if node is AVAudioPlayerNode { object_setClass(node, CapturingPlayerNode.self) }
        super.attach(node)
    }

    override func start() throws {
        seams?.playEngineStarts += 1
        if refusesToStart { throw WillNotStart() }
        try super.start()
    }
}

/// The input engines running, counted by the engines themselves as they start and stop: read
/// without going through `InputEngine`'s queue, so a stop that only queued itself shows.
enum EngineWatch {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    nonisolated(unsafe) private static var startCount = 0
    static var running: Int { lock.withLock { count } }
    /// Every start since `reset`, so a test can tell an engine stopped from one never started.
    static var starts: Int { lock.withLock { startCount } }
    static func reset() { lock.withLock { count = 0; startCount = 0 } }
    fileprivate static func add(_ n: Int) { lock.withLock { count += n; if n > 0 { startCount += n } } }
}

private final class CapturingEngine: AVAudioEngine {
    override func start() throws {
        let was = isRunning
        try super.start()
        if !was, isRunning { EngineWatch.add(1) }
    }

    override func stop() {
        let was = isRunning
        super.stop()
        if was, !isRunning { EngineWatch.add(-1) }
    }

    override var inputNode: AVAudioInputNode {
        let node = super.inputNode
        object_setClass(node, CapturingInputNode.self)
        return node
    }
}

/// A format that reports whatever numbers a test asks for, including the ones no real format
/// carries: `AVAudioFormat` refuses to be built with a zero sample rate or no channel, and those
/// are exactly the two an input node reports when the session has no input.
private final class StubFormat: AVAudioFormat {
    private let stubRate: Double
    private let stubChannels: AVAudioChannelCount

    init?(rate: Double, channels: AVAudioChannelCount) {
        stubRate = rate
        stubChannels = channels
        super.init(standardFormatWithSampleRate: 48_000, channels: 1)
    }

    required init?(coder: NSCoder) { fatalError("not decoded") }

    override var sampleRate: Double { stubRate }
    override var channelCount: AVAudioChannelCount { stubChannels }
}

/// 1920 samples, one Pocket frame, at `level`; a level of zero is silence.
func toneFrame(_ level: Float) -> [Float] {
    (0 ..< 1_920).map { level * sin(Float($0) * 0.3) }
}

/// What `renderOffline` rendered: every frame, and the frames with sound in them.
struct Rendered { var frames = 0; var sounding = 0 }

/// Renders `engine()` offline a slice at a time, as hearing is in these suites, until `condition`
/// holds or `slices` run out, and answers what it rendered: a reading heard out is rendered
/// sound, which a buffer only scheduled is not. The condition failing is the test's failure.
@MainActor @discardableResult
func renderOffline(_ engine: @MainActor () -> AVAudioEngine?, _ what: String, slices: Int = 400,
                   file: StaticString = #filePath, line: UInt = #line,
                   until condition: @MainActor () -> Bool) async throws -> Rendered {
    var rendered = Rendered()
    for _ in 0..<slices {
        if condition() { return rendered }
        if let engine = engine() {
            let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                     frameCapacity: engine.manualRenderingMaximumFrameCount))
            if (try? engine.renderOffline(256, to: out)) == .success, let samples = out.floatChannelData?[0] {
                let count = Int(out.frameLength)
                rendered.frames += count
                rendered.sounding += (0..<count).filter { abs(samples[$0]) > 0.001 }.count
            }
        }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(condition(), "rendered \(slices) slices waiting for \(what)", file: file, line: line)
    return rendered
}

/// A frame of tone of an exact length, so a test can state the audio a reply made in seconds.
func toneFrame(seconds: Double) -> [Float] {
    (0 ..< Int(seconds * Double(Voice.rate))).map { 0.5 * sin(Float($0) * 0.3) }
}

/// Counts the queue's drains, which fire on the audio thread.
final class Drains: @unchecked Sendable {
    private let lock = NSLock()
    private var drains = 0
    var value: Int { lock.withLock { drains } }
    func count() { lock.withLock { drains += 1 } }
}

/// The clock a test drives instead of the continuous one, so the report's measurements are read
/// off arithmetic rather than raced: nothing here waits for time to pass.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0
    var now: TimeInterval { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

/// A voice resident over an engine that reads a script: the frames it yields for a sentence, in
/// the order the speaker asks for them. It needs no model.
struct ScriptedVoice: VoiceEngine {
    /// Set to fail the load, which leaves the voice at `failed`.
    var loads = true
    /// The frames of each sentence; one frame of quiet tone by default.
    var frames: @Sendable (String) -> [[Float]] = { _ in [toneFrame(0.5)] }
    /// The sentences whose stream throws once their frames are yielded, as Pocket's does when a
    /// sentence runs out of cache; none by default.
    var cutShort: @Sendable (String) -> Bool = { _ in false }

    func load(folder: URL, temperature: Float) async throws {
        guard loads else { throw VoiceError.unavailable("no models here") }
    }

    func stream(_ text: String, temperature: Float) async throws -> AsyncThrowingStream<Voice.Frame, Error> {
        let script = frames(text)
        return AsyncThrowingStream { continuation in
            for samples in script {
                continuation.yield(Voice.Frame(samples: samples, rate: Voice.rate))
            }
            continuation.finish(throwing: cutShort(text) ? VoiceError.unavailable("out of cache") : nil)
        }
    }
}

/// The sentences a voice was asked to synthesise, in order.
final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    var sentences: [String] { lock.withLock { kept } }
    func append(_ sentence: String) { lock.withLock { kept.append(sentence) } }
}

/// A voice whose second frame waits for the test to let it go, and which records having yielded
/// it: the frame a media services reset lands in the middle of. Breaking out of the stream
/// cancels the task behind it, which is what the sleep returns on, so the held frame is always
/// produced — into a stream nobody is reading any more.
final class HeldVoice: VoiceEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var released = false
    private var delivered = false
    private var asked = 0

    /// True once the second frame has been yielded.
    var yieldedTheHeldFrame: Bool { lock.withLock { delivered } }
    /// The sentences asked for: one per sentence read.
    var streams: Int { lock.withLock { asked } }
    func releaseTheHeldFrame() { lock.withLock { released = true } }

    func load(folder: URL, temperature: Float) async throws {}

    func stream(_ text: String, temperature: Float) async throws -> AsyncThrowingStream<Voice.Frame, Error> {
        lock.withLock { asked += 1 }
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(Voice.Frame(samples: toneFrame(0.5), rate: Voice.rate))
                while !self.lock.withLock({ self.released }) {
                    // A cancelled stream (the reply stopped) ends here: its sleep throws at once,
                    // so a loop that swallowed that would spin without a suspension and, on the
                    // suite's one-thread cooperative pool, starve every other task (#760).
                    do { try await Task.sleep(for: .milliseconds(5)) } catch { continuation.finish(); return }
                }
                continuation.yield(Voice.Frame(samples: toneFrame(0.5), rate: Voice.rate))
                self.lock.withLock { self.delivered = true }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}


/// A voice whose second sentence is held until the test lets it go, and whose sentences make no
/// audio at all: the queue is idle while a sentence is still being made, which is the gap that
/// must not read as the reply's end.
final class HeldSecondSentence: VoiceEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var released = false
    private var asked = 0

    /// How many sentences have been asked for; two means the first is made and the second is in
    /// flight, with nothing in the queue behind it.
    var sentencesAsked: Int { lock.withLock { asked } }
    func releaseTheSecondSentence() { lock.withLock { released = true } }

    func load(folder: URL, temperature: Float) async throws {}

    func stream(_ text: String, temperature: Float) async throws -> AsyncThrowingStream<Voice.Frame, Error> {
        let mine = lock.withLock { asked += 1; return asked }
        return AsyncThrowingStream { continuation in
            let task = Task {
                while mine > 1, !self.lock.withLock({ self.released }) {
                    // A cancelled stream (the reply stopped) ends here: its sleep throws at once,
                    // so a loop that swallowed that would spin without a suspension and, on the
                    // suite's one-thread cooperative pool, starve every other task (#760).
                    do { try await Task.sleep(for: .milliseconds(5)) } catch { continuation.finish(); return }
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}


/// A voice whose sentence is three frames of different lengths, with the second and third held
/// until the test lets them go: the frames Pocket is still yielding when an interruption lands.
final class FramesAfterTheInterruption: VoiceEngine, @unchecked Sendable {
    static let lengths = [0.1, 0.2, 0.3]
    private let lock = NSLock()
    private var released = false
    private var delivered = false

    /// True once the frames behind the gate have been yielded.
    var yieldedTheRest: Bool { lock.withLock { delivered } }
    func releaseTheRest() { lock.withLock { released = true } }

    func load(folder: URL, temperature: Float) async throws {}

    func stream(_ text: String, temperature: Float) async throws -> AsyncThrowingStream<Voice.Frame, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(Voice.Frame(samples: toneFrame(seconds: Self.lengths[0]), rate: Voice.rate))
                while !self.lock.withLock({ self.released }) {
                    // A cancelled stream (the reply stopped) ends here: its sleep throws at once,
                    // so a loop that swallowed that would spin without a suspension and, on the
                    // suite's one-thread cooperative pool, starve every other task (#760).
                    do { try await Task.sleep(for: .milliseconds(5)) } catch { continuation.finish(); return }
                }
                for seconds in Self.lengths.dropFirst() {
                    continuation.yield(Voice.Frame(samples: toneFrame(seconds: seconds), rate: Voice.rate))
                }
                self.lock.withLock { self.delivered = true }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

/// Recovery from a media services reset, against notifications posted on a private centre and
/// engines, synthesisers and formats from injected seams. No real reset happens here: a simulator
/// cannot trigger one, and none of these tests reaches an audio device.
@MainActor
final class MediaServicesResetTests: XCTestCase {
    private let reset = AVAudioSession.mediaServicesWereResetNotification
    private let began = AVAudioSession.InterruptionType.began.rawValue
    private let ended = AVAudioSession.InterruptionType.ended.rawValue

    /// The observers hop to the main actor; a test waits for the state it expects. The budget is
    /// far longer than the work, because a runner building a hundredth audio engine takes seconds
    /// over one that is idle, and a wait that runs out is a failure named by what it waited for.
    private func settle(_ what: String = "the expected state",
                        file: StaticString = #filePath, line: UInt = #line,
                        until condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<12_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "waited two minutes for \(what)", file: file, line: line)
    }

    /// Lets the observers' main-actor hops run, for a test that expects nothing to change.
    private func drain() async {
        try? await Task.sleep(for: .milliseconds(100))
    }

    override func tearDown() {
        UIApplication.shared.isIdleTimerDisabled = false
        super.tearDown()
    }

    /// A `VoiceInput` over a resident ear, which is what a press needs: an ear that is not
    /// resident is refused before any of these seams is reached.
    private func voiceInput(_ seams: Seams, _ audio: AudioSession,
                            _ center: NotificationCenter) async -> VoiceInput {
        let ear = Ear(vocabulary: Vocabulary(defaults: UserDefaults(suiteName: "topo.tests.\(UUID().uuidString)")!),
                      engine: ScriptedEngine())
        let nowhere = URL(fileURLWithPath: "/dev/null")
        ear.load(acoustic: nowhere)
        await settle { ear.ready }
        return VoiceInput(audio: audio, ear: ear, center: center,
                          makeEngine: { seams.makeEngine() },
                          formats: { seams.readFormats($0) },
                          voiceProcessing: { try seams.process($0, $1) })
    }

    // MARK: AudioSession

    func testEnsureActiveConfiguresOnceAndIsFreeWhileValid() throws {
        let seams = Seams()
        let audio = AudioSession(center: NotificationCenter(), configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        try audio.ensureActive()
        try audio.ensureActive()
        XCTAssertEqual(seams.lines, ["activate ok"], "a valid session is configured once")
    }

    func testAResetInvalidatesTheSessionSoTheNextPathConfiguresItAgain() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        center.post(name: reset, object: nil)
        // The reset re-applies a session that had been configured, and the next path finds it valid.
        await settle { seams.lines == ["activate ok", "activate ok"] }
        try audio.ensureActive()
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"])
    }

    func testAClaimChangeWhileAHoldStandsTouchesNothingAndIsAppliedWhenTheHoldDrops() throws {
        let seams = Seams()
        let audio = AudioSession(center: NotificationCenter(), configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        // `warmRecord` is this claim with the permission gate in front of it, which a unit test
        // has no answer for; what the lock changes is the claim.
        audio.wantRecord(true, for: .warm)
        XCTAssertEqual(seams.records, [true], "the warm claim configures in the foreground")
        audio.wantAlive(true, for: .awaitingReply("n1"))
        seams.forget()

        // The lock: the warm claim goes, and with a hold standing the session is left exactly as
        // it is. Reconfiguring it here is what iOS refuses from the background.
        audio.wantRecord(false, for: .warm)
        XCTAssertEqual(seams.lines, [], "a claim change while a hold stands configures nothing")
        try audio.ensureActive()
        XCTAssertEqual(seams.lines, [], "the session is still valid, so the reply's path is free")

        audio.wantAlive(false, for: .awaitingReply("n1"))
        XCTAssertEqual(seams.records, [false], "the deferred claim is applied once, when the last hold goes")
        XCTAssertEqual(seams.lines, ["handed back", "activate ok"],
                       "the quiet configuration is entered through the hand-back, so what the record one paused resumes")
    }

    /// The last hold going is as likely to be a reply ending behind the lock as the app coming
    /// back, and a configure from there is refused every time — which is the refusal that left
    /// the session invalid for every pass after it. What is done from there is the hand-back,
    /// which a deactivation is allowed to be.
    func testAClaimDeferredThroughAHoldIsNotAppliedFromTheBackground() throws {
        let seams = Seams()
        let audio = AudioSession(center: NotificationCenter(), configure: seams.configure, deactivate: seams.deactivate,
                                 isActive: { false })
        audio.wantRecord(true, for: .warm)
        audio.wantAlive(true, for: .speaking)
        seams.forget()

        audio.wantRecord(false, for: .warm)
        audio.wantAlive(false, for: .speaking)
        XCTAssertEqual(seams.records, [], "nothing is configured from behind the lock")
        XCTAssertEqual(seams.lines, ["handed back"], "the session is handed back, other audio told to resume")

        // The session is marked as needing configuring, so the next path that wants audio applies
        // the claims as they stand — from the foreground, where iOS allows it. The record
        // configuration was handed back already, so the quiet one hands back nothing more.
        try audio.ensureActive()
        XCTAssertEqual(seams.records, [false], "the next audio path applies the claims")
        XCTAssertEqual(seams.lines, ["handed back", "activate ok"])
    }

    func testAClaimChangeWithNoHoldIsAppliedAtOnce() {
        let seams = Seams()
        let audio = AudioSession(center: NotificationCenter(), configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        audio.wantRecord(true, for: .warm)
        audio.wantRecord(false, for: .warm)
        XCTAssertEqual(seams.records, [true, false])
    }

    func testTheDeferredClaimIsAppliedOnlyWhenTheLastHoldGoes() {
        let seams = Seams()
        let audio = AudioSession(center: NotificationCenter(), configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        audio.wantRecord(true, for: .warm)
        audio.wantAlive(true, for: .awaitingReply("n1"))
        audio.wantAlive(true, for: .speaking)
        seams.forget()
        audio.wantRecord(false, for: .warm)
        audio.wantAlive(false, for: .awaitingReply("n1"))
        XCTAssertEqual(seams.lines, [], "a hold still stands; the session is not touched")
        audio.wantAlive(false, for: .speaking)
        XCTAssertEqual(seams.lines, ["handed back", "activate ok"], "applied once, at the last hold")
        XCTAssertEqual(seams.records, [false])
    }

    func testAClaimDeferredThroughAHoldIsAppliedEvenWhenItsConfigureFails() {
        let seams = Seams()
        let audio = AudioSession(center: NotificationCenter(), configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        audio.wantAlive(true, for: .speaking)
        audio.wantRecord(true, for: .warm)
        seams.activationError = Seams.Refused()
        audio.wantAlive(false, for: .speaking)
        XCTAssertEqual(seams.lines, ["activate failed"], "the failure is kept, not thrown")
        seams.activationError = nil
        XCTAssertNoThrow(try audio.ensureActive())
        XCTAssertEqual(seams.lines, ["activate failed", "activate ok"], "the next audio path tries again")
    }

    func testAConfigureThatThrowsLeavesTheSessionInvalidAndTheNextEnsureRetries() throws {
        let seams = Seams()
        let audio = AudioSession(center: NotificationCenter(), configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        seams.activationError = Seams.Refused()
        XCTAssertThrowsError(try audio.ensureActive())
        seams.activationError = nil
        try audio.ensureActive()
        XCTAssertEqual(seams.lines, ["activate failed", "activate ok"])
    }

    func testAResetLeavesANeverConfiguredSessionAlone() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        center.post(name: reset, object: nil)
        await drain()
        XCTAssertEqual(seams.lines, [], "a reset does not activate a session nobody configured")
        withExtendedLifetime(audio) {}
    }

    func testAResetAppliesTheClaimedRecordConfigurationAgain() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        audio.wantRecord(true, for: .chat)
        XCTAssertEqual(seams.records, [true])
        center.post(name: reset, object: nil)
        await settle { seams.records == [true, true] }
    }

    func testAFailedReapplicationAfterAResetIsRememberedRatherThanSwallowed() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        seams.activationError = Seams.Refused()
        center.post(name: reset, object: nil)
        await settle { seams.lines == ["activate ok", "activate failed"] }
        seams.activationError = nil
        try audio.ensureActive()
        XCTAssertEqual(seams.lines, ["activate ok", "activate failed", "activate ok"],
                       "the next audio path retries rather than trusting the reset's attempt")
    }

    // MARK: An event's activation, off the main actor

    /// A configure that takes as long as an activation can while a route settles: once armed, it
    /// says it has begun and on which thread, and waits for the suite to release it, five seconds
    /// at most. The suite releases it from the main actor once it sees it begun, so one made on
    /// the main thread is never released — the suite cannot run while it waits — and runs out.
    final class SlowConfigure: @unchecked Sendable {
        private let lock = NSLock()
        private let gate = DispatchSemaphore(value: 0)
        private var armed = false
        private var refusing = false
        private var began: [Bool] = []
        private var ranOut = false
        /// Whether each armed configure ran on the main thread, in the order they began.
        var onMain: [Bool] { lock.withLock { began } }
        var entered: Bool { lock.withLock { !began.isEmpty } }
        /// Whether the armed configure waited out its five seconds rather than being released.
        var timedOut: Bool { lock.withLock { ranOut } }

        /// `refusing`: the armed configure is refused, as a session a call still holds refuses.
        func arm(refusing: Bool = false) { lock.withLock { armed = true; self.refusing = refusing } }
        func release() { gate.signal() }

        func configure(_ record: Bool, _ processed: Bool, _ seams: Seams) throws {
            let (wait, refuse): (Bool, Bool) = lock.withLock {
                guard armed else { return (false, false) }
                armed = false
                began.append(Thread.isMainThread)
                return (true, refusing)
            }
            if wait, gate.wait(timeout: .now() + 5) == .timedOut { lock.withLock { ranOut = true } }
            if refuse {
                seams.activationError = Seams.Refused()
                defer { seams.activationError = nil }
                try seams.configure(record, processed)
            } else {
                try seams.configure(record, processed)
            }
        }
    }

    func testAResetsActivationHoldsNoMainActorTick() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        slow.arm()
        center.post(name: reset, object: nil)
        await settle("the reset's configure to begin") { slow.entered }
        XCTAssertEqual(slow.onMain, [false], "the reset's configure ran off the main thread")
        XCTAssertThrowsError(try audio.ensureLive(), "the session is not live while its activation is out")
        slow.release()
        await audio.settled()
        XCTAssertFalse(slow.timedOut, "the main actor was held while the reset's configure ran")
        XCTAssertNoThrow(try audio.ensureLive(), "the session is live once its activation has come back")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"])
    }

    func testAnInterruptionsEndActivatesOffTheMainActorAndRebuildsOnlyThen() async {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.keeping)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        seams.forget()
        slow.arm()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the end's configure to begin") { slow.entered }
        XCTAssertEqual(slow.onMain, [false], "the end's configure ran off the main thread")
        XCTAssertFalse(speaker.keeping, "nothing is rebuilt before the session is back")
        XCTAssertEqual(seams.lines, [], "no engine is made under a session still activating")

        slow.release()
        await settle("the keeper to come back") { speaker.keeping }
        XCTAssertFalse(slow.timedOut, "the main actor was held while the interruption end's configure ran")
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"],
                       "the session is active before the engine that was rebuilt for it")
        speaker.stop()
    }

    func testAnInterruptionBegunWhileAnEndsActivationRunsLeavesTheNextEndToBringTheKeeperBack() async {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        seams.forget()
        slow.arm()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the end's configure to begin") { slow.entered }
        // A second interruption begins while the first one's end is still activating.
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await drain()
        slow.release()
        await audio.settled()
        await drain()
        XCTAssertFalse(speaker.keeping, "nothing is rebuilt under the second interruption")
        XCTAssertEqual(seams.lines, ["activate ok"], "no engine made and nothing activated again under it")
        XCTAssertThrowsError(try audio.ensureLive())

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the keeper to come back at the second end") { speaker.keeping }
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok", "engine made"])
        speaker.stop()
    }

    func testAnEndThatJoinsAnActivationAskedDuringTheCallAsksAgainWhenThatOneIsRefused() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        let engine = try XCTUnwrap(seams.engines.last)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        seams.forget()
        // A configuration change during the call asks for the session, which the call refuses;
        // the call ends while that activation is still out.
        slow.arm(refusing: true)
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the change's configure to begin") { slow.entered }
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await drain()
        slow.release()
        await settle("the keeper to come back after the end") { speaker.keeping }
        XCTAssertEqual(seams.lines, ["activate failed", "activate ok", "engine made"],
                       "the end asked the session afresh rather than taking the call's refusal")
        speaker.stop()
    }

    func testAChangeThatJoinsAnEndsRefusedActivationRebuildsTheQueueTheRefusalDropped() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        let engine = try XCTUnwrap(seams.engines.last)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        seams.forget()
        // The call ends and the end's activation is refused, as one right at a call's end is;
        // a configuration change for the dead engine joins it while it is out. Whichever
        // handler resumes first, the end's refusal drops the engine, and the change asks afresh.
        slow.arm(refusing: true)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the end's configure to begin") { slow.entered }
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await drain()
        slow.release()
        await settle("the keeper to come back after the change's activation") { speaker.keeping }
        XCTAssertEqual(seams.lines, ["activate failed", "activate ok", "engine made"],
                       "the change's live answer rebuilt the queue the end's refusal dropped")
        speaker.stop()
    }

    func testAChangeWhoseActivationAResetOvertookBuildsNothing() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        let engine = try XCTUnwrap(seams.engines.last)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        seams.forget()
        slow.arm()
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the change's configure to begin") { slow.entered }
        // The media server resets while it is out: the queue is dropped and nothing is owed.
        // An audio path then makes the session live from the main actor (behind the held
        // configure), so the change is answered live, with no engine and nothing dead.
        center.post(name: reset, object: nil)
        await drain()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { slow.release() }
        try audio.ensureActive()
        await audio.settled()
        await drain()
        XCTAssertNoThrow(try audio.ensureLive())
        XCTAssertFalse(seams.lines.contains("engine made"), "nothing built for a queue the reset dropped")
        XCTAssertFalse(speaker.keeping)
        speaker.stop()
    }

    func testAnEndThatStoodDownLeavesTheNextEndsActivationStanding() async {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        seams.forget()
        slow.arm()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the first end's configure to begin") { slow.entered }
        // A second interruption begins and ends while the first end's activation is out: the
        // first end stands down, and nothing it does undoes the second end's activation.
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await drain()
        slow.release()
        await settle("the keeper to come back at the second end") { speaker.keeping }
        await audio.settled()
        XCTAssertNoThrow(try audio.ensureLive())
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok", "engine made"],
                       "the first end's answer dropped, the second end's taken")
        speaker.stop()
    }

    func testAConfigurationChangeAfterAnInterruptionsStartActivatesOffTheMainActor() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        let engine = try XCTUnwrap(seams.engines.last)
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        seams.forget()
        slow.arm()
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the change's configure to begin") { slow.entered }
        XCTAssertEqual(slow.onMain, [false], "the change's configure ran off the main thread")
        XCTAssertEqual(seams.lines, [], "no engine is made under a session still activating")
        slow.release()
        await settle("the keeper to come back") { speaker.keeping }
        XCTAssertFalse(slow.timedOut, "the main actor was held while the change's configure ran")
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"],
                       "the session is active before the engine that was rebuilt for it")
        speaker.stop()
    }

    func testASecondResetWhileTheFirstsActivationRunsActivatesAgain() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        slow.arm()
        center.post(name: reset, object: nil)
        await settle("the first reset's configure to begin") { slow.entered }
        // The second reset kills what the first one's activation is making.
        center.post(name: reset, object: nil)
        await drain()
        slow.release()
        await settle("a configure made after the second reset") { seams.lines.count == 3 }
        await audio.settled()
        XCTAssertNoThrow(try audio.ensureLive(), "the session is live from the activation made after the second reset")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok", "activate ok"])
    }

    func testAnActivationTheSessionMovedPastIsNotTakenAsLive() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        slow.arm()
        center.post(name: reset, object: nil)
        await settle("the reset's configure to begin") { slow.entered }
        // A path found the session dead while it ran.
        audio.invalidate()
        slow.release()
        await audio.settled()
        await drain()
        XCTAssertThrowsError(try audio.ensureLive(), "an answer from before the invalidation is not taken")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "the reset asked nothing again")
    }

    func testAnActivationInvalidatedWhileItRanEndsRefusedAndAsksNothingAgain() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        audio.invalidate()
        slow.arm()
        let event = Task { @MainActor in await audio.activate() }
        await settle("the event's configure to begin") { slow.entered }
        // A path finds the session dead while the event's activation runs.
        audio.invalidate()
        slow.release()
        let answer = await event.value
        XCTAssertEqual(answer, .refused, "the handler ends refused rather than asking again")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "one configure for the event, none after it")
        XCTAssertThrowsError(try audio.ensureLive())
    }

    func testAHandlerWhoseActivationAMainActorConfigureRefusedAfterItEndsRefused() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let third = FailAt(3)
        let audio = AudioSession(center: center, configure: { try third.check(); try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        audio.invalidate()
        slow.arm()
        let event = Task { @MainActor in await audio.activate() }
        await settle("the event's configure to begin") { slow.entered }
        // A claim change with nothing kept configures from the main actor behind the event's
        // configure, and the session refuses it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { slow.release() }
        audio.wantRecord(true, for: .warm)
        let answer = await event.value
        XCTAssertEqual(answer, .refused, "the handler takes the main actor's fresher refusal")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "nothing configured after the refusal")
        XCTAssertThrowsError(try audio.ensureLive())
    }

    /// Refuses the configure with this number, counting from one.
    final class FailAt: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private let at: Int
        init(_ at: Int) { self.at = at }
        func check() throws {
            if lock.withLock({ calls += 1; return calls }) == at { throw Seams.Refused() }
        }
    }

    func testAHandlerJoiningAnActivationInvalidatedWhileItRanEndsRefusedToo() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        audio.invalidate()
        slow.arm()
        let first = Task { @MainActor in await audio.activate() }
        await settle("the first event's configure to begin") { slow.entered }
        let joined = Task { @MainActor in await audio.activate() }
        await drain()
        audio.invalidate()
        slow.release()
        let firstAnswer = await first.value
        let joinedAnswer = await joined.value
        XCTAssertEqual([firstAnswer, joinedAnswer], [.refused, .refused], "neither handler asks again after the invalidation")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "one configure for both events, none after it")
        XCTAssertThrowsError(try audio.ensureLive())
    }

    func testAnAudioPathUnderAHoldTakesAnEventsAnswerOverAClaimChangeTheHoldDeferred() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        audio.wantRecord(true, for: .warm)
        audio.wantAlive(true, for: .awaitingReply("n1"))
        audio.interruptionBegan()
        seams.forget()
        // The interruption's end activates for the record claim; while it is out the warm claim
        // goes, which the hold defers.
        slow.arm()
        let event = Task { @MainActor in await audio.activate() }
        await settle("the end's configure to begin") { slow.entered }
        audio.wantRecord(false, for: .warm)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { slow.release() }
        try audio.ensureActive()
        XCTAssertEqual(seams.records, [true], "the path took the end's answer and reconfigured nothing under the hold")
        let answer = await event.value
        XCTAssertEqual(answer, .live)
        await audio.settled()
        XCTAssertEqual(seams.lines, ["activate ok"])
        XCTAssertNoThrow(try audio.ensureLive())
        audio.wantAlive(false, for: .awaitingReply("n1"))
    }

    func testAHandlerWaitingOnAnActivationAsksNothingAfterAnInterruptionBeganMeanwhile() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        slow.arm()
        center.post(name: reset, object: nil)
        await settle("the reset's configure to begin") { slow.entered }
        // A configuration change's or an interruption end's handler, waiting on the reset's.
        let waiting = Task { @MainActor in await audio.activate() }
        await drain()
        // Then an interruption begins: whoever interrupted has the session now.
        audio.interruptionBegan()
        slow.release()
        let answer = await waiting.value
        await audio.settled()
        XCTAssertEqual(answer, .stoodDown, "the waiting handler stands down for the interruption's end")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "no activation asked for under the new interruption")
        XCTAssertThrowsError(try audio.ensureLive())
    }

    func testAnAudioPathBeforeAnActivationsTaskHasRunConfiguresBehindItAndNotAhead() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        audio.invalidate()
        slow.arm()
        // The event's handler runs to its first suspension, and this path runs straight after it,
        // ahead of anything that handler scheduled on the main actor.
        let event = Task { @MainActor in await audio.activate() }
        await Task.yield()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { slow.release() }
        try audio.ensureActive()
        XCTAssertEqual(slow.onMain, [false], "the event's configure was on the session's queue before the path asked")
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "the path took the event's answer")
        _ = await event.value
        await audio.settled()
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "no older configure made after the path's")
        XCTAssertNoThrow(try audio.ensureLive())
    }

    func testAnAudioPathDuringAnEventsActivationTakesItsAnswerRatherThanConfiguringAgain() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let slow = SlowConfigure()
        let audio = AudioSession(center: center, configure: { try slow.configure($0, $1, seams) },
                                 deactivate: seams.deactivate, isActive: { true })
        try audio.ensureActive()
        slow.arm()
        center.post(name: reset, object: nil)
        await settle("the reset's configure to begin") { slow.entered }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { slow.release() }
        try audio.ensureActive()
        XCTAssertNoThrow(try audio.ensureLive())
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"], "one configure for the reset, none more for the path")
        await audio.settled()
        XCTAssertEqual(seams.lines, ["activate ok", "activate ok"])
    }

    // MARK: VoiceInput — the order of a press

    /// The situation the crash logs came from: the reset landed while Topo was behind Settings,
    /// where activation is refused, so the session is invalid when the thumb comes down.
    private func behindSettings(_ seams: Seams, _ audio: AudioSession,
                                _ center: NotificationCenter) async {
        // The foreground's warm claim, so a press changes no claim and touches the session only
        // through `ensureActive` — which is what made the old press activate nothing.
        audio.wantRecord(true, for: .warm)
        seams.activationError = Seams.Refused()
        center.post(name: reset, object: nil)
        await settle { seams.lines == ["activate ok", "activate failed"] }
        seams.activationError = nil
        seams.forget()
    }

    func testAPressActivatesTheSessionBeforeItBuildsAnEngineOrReadsAFormat() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = await voiceInput(seams, audio, center)
        await behindSettings(seams, audio, center)
        XCTAssertEqual(seams.engines.count, 0, "nothing is built in the handler")
        await voice.press(as: .chat, mine: 1)
        XCTAssertEqual(seams.lines, ["activate ok", "engine made", "formats read"])
        XCTAssertNil(voice.refusal)
        XCTAssertTrue(voice.inputTapped, "the tap is installed only after all three")
        XCTAssertTrue(voice.listening)
        voice.cancel()
    }

    func testTheTapCarriesTheVeryFormatTheGuardJudged() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = await voiceInput(seams, audio, center)
        await behindSettings(seams, audio, center)
        CapturingInputNode.installed = nil
        await voice.press(as: .chat, mine: 1)
        XCTAssertTrue(voice.inputTapped)
        XCTAssertEqual(seams.formatReads, 1, "the input node's format is read once and no more")
        XCTAssertTrue(CapturingInputNode.installed === seams.lastClient,
                      "a second read could be a route change later, which is what installTap raises on")
        voice.cancel()
    }

    // MARK: VoiceInput — activation refused

    func testAPressWhoseSessionWillNotActivateBuildsNothingAndRefuses() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = await voiceInput(seams, audio, center)
        seams.activationError = Seams.Refused()
        await voice.press(as: .chat, mine: 1)
        XCTAssertEqual(seams.engines.count, 0, "no engine is built under a dead session")
        XCTAssertEqual(seams.formatReads, 0, "no format is read from one either")
        XCTAssertFalse(voice.inputTapped)
        XCTAssertEqual(voice.refusal?.hasPrefix("the audio session did not activate:"), true)
        XCTAssertNil(voice.owner)
        XCTAssertFalse(voice.listening)
        XCTAssertEqual(seams.records.last, false, "the record claim is released")
        let tried = seams.lines.count
        await voice.press(as: .chat, mine: 2)
        XCTAssertGreaterThan(seams.lines.count, tried, "the next press configures again")
        XCTAssertEqual(seams.engines.count, 0)
    }

    // MARK: VoiceInput — the input guard

    func testTheGuardRefusesEveryFormatInstallTapWouldRaiseOn() {
        let live = VoiceInput.Format(rate: 48_000, channels: 1)
        XCTAssertTrue(VoiceInput.inputIsUsable(client: live, hardware: live))
        for (name, client, hardware) in Self.deadInputs {
            XCTAssertFalse(VoiceInput.inputIsUsable(client: VoiceInput.Format(client),
                                                    hardware: VoiceInput.Format(hardware)), name)
        }
    }

    /// Every way the input node can be reported that `installTap` raises on, as the formats a
    /// press would be handed.
    private static let deadInputs: [(String, AVAudioFormat, AVAudioFormat)] = {
        let live = StubFormat(rate: 48_000, channels: 1)!
        return [
            ("client rate 0", StubFormat(rate: 0, channels: 1)!, live),
            ("client channels 0", StubFormat(rate: 48_000, channels: 0)!, live),
            ("hardware rate 0", live, StubFormat(rate: 0, channels: 1)!),
            ("hardware channels 0", live, StubFormat(rate: 48_000, channels: 0)!),
            ("rates differ", StubFormat(rate: 44_100, channels: 1)!, live),
        ]
    }()

    func testADeadInputInstallsNoTapAndDropsTheEngineAndTheSession() async {
        for (name, client, hardware) in Self.deadInputs {
            let seams = Seams()
            let center = NotificationCenter()
            let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
            let voice = await voiceInput(seams, audio, center)
            audio.wantRecord(true, for: .warm)
            seams.forget()
            seams.stubFormats = (client, hardware)
            await voice.press(as: .chat, mine: 1)
            XCTAssertFalse(voice.inputTapped, name)
            XCTAssertEqual(voice.refusal, VoiceInput.noInput, name)
            XCTAssertNil(voice.owner, name)
            XCTAssertFalse(voice.listening, name)
            XCTAssertEqual(seams.lines, ["engine made", "formats read"], name)
            // The next press finds neither the engine nor the session it just refused on.
            await voice.press(as: .chat, mine: 2)
            XCTAssertEqual(seams.lines, ["engine made", "formats read",
                                         "activate ok", "engine made", "formats read"],
                           "\(name): the engine was dropped and the session invalidated")
        }
    }

    // MARK: VoiceInput — the reset itself

    func testAResetCancelsThePressAndDropsTheEngineWithoutBuildingOne() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = await voiceInput(seams, audio, center)
        audio.wantRecord(true, for: .warm)
        seams.forget()
        await voice.press(as: .chat, mine: 1)
        XCTAssertTrue(voice.listening)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        XCTAssertEqual(seams.engines.count, 1)
        center.post(name: reset, object: nil)
        await settle { !voice.listening }
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "the press was torn down")
        XCTAssertNil(voice.owner)
        XCTAssertFalse(voice.handsFree)
        XCTAssertFalse(voice.inputTapped)
        XCTAssertEqual(seams.engines.count, 1, "no engine is built in the handler")
        await voice.press(as: .chat, mine: 2)
        XCTAssertEqual(seams.engines.count, 2, "the next press builds one")
        voice.cancel()
    }

    func testATeardownWithNoTapDoesNotReadTheInput() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = await voiceInput(seams, audio, center)
        voice.cancel()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await drain()
        XCTAssertEqual(seams.engines.count, 0, "a teardown with no press builds and reads nothing")
        XCTAssertFalse(voice.inputTapped)
    }

    // MARK: Speaker

    /// A speaker over a resident voice, which is what a reply needs: a voice that is not
    /// resident speaks nothing and reaches none of these seams.
    private func speaker(_ seams: Seams, _ audio: AudioSession, _ center: NotificationCenter,
                         engine: any VoiceEngine = ScriptedVoice(), ready: Bool = true,
                         ceiling: Duration = .seconds(120),
                         outerBound: Duration = .seconds(15 * 60),
                         clock: ManualClock? = nil,
                         heard: AVAudioPlayerNodeCompletionCallbackType = .dataPlayedBack) async -> Speaker {
        CapturingPlayerNode.scheduled = []
        let voice = Voice(engine: engine)
        voice.load(folder: URL(fileURLWithPath: "/dev/null"))
        await settle("the voice to load") { voice.state == (ready ? .ready : .failed) }
        return Speaker(audio: audio, voice: voice, center: center,
                       makeEngine: { seams.makePlayEngine(rate: Voice.rate) },
                       ceiling: ceiling,
                       outerBound: outerBound,
                       now: clock.map { clock in { clock.now } } ?? PrimaryLease.continuousUptime,
                       heard: heard)
    }

    func testAReplyActivatesTheSessionBeforeItBuildsTheQueueAndScheduling() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.speak("Hello there.")
        XCTAssertTrue(speaker.speaking)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        await settle { speaker.report.started }
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"],
                       "the session is active before the queue exists")
        XCTAssertEqual(speaker.report.engine, .phonon, "there is one voice")
        speaker.stop()
    }

    /// The cost of each sentence is marked where a release build logs it, as numbers alone.
    func testEachSentenceMadeIsMarkedWithWhatItCostAndNoneOfItsWords() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        let marks = SpokenMarks()
        await Perf.$observer.withValue(marks.add) {
            speaker.speak("Hello there. One more sentence follows.")
            await settle("two sentences marked") { marks.sentences.count == 2 }
        }
        let shape = #/^speak\.sentence synth=\d+\.\d{2} first=\d+\.\d{2} audio=\d+\.\d{2} words=(\d+)$/#
        XCTAssertEqual(marks.sentences.map { (try? shape.wholeMatch(in: $0))?.1 }, ["2", "4"], "\(marks.sentences)")
        speaker.stop()
    }

    /// A reply's voice names its turn and a replay's names none, so `topo perf` gives a turn only
    /// its own reply's first sound.
    func testAReplysVoiceBeginsUnderItsTurnAndAReplayUnderNone() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        let marks = SpokenMarks("speak.begin")
        await Perf.$observer.withValue(marks.add) {
            speaker.speak("Hello there.", answering: "C0FFEE12-3456-7890-ABCD-EF0123456789")
            await settle("the reply begun") { marks.sentences.count == 1 }
            speaker.stop()
            speaker.speak("Hello again.")
            await settle("the replay begun") { marks.sentences.count == 2 }
        }
        XCTAssertEqual(marks.sentences, ["speak.begin turn=c0ffee12", "speak.begin replay"])
        speaker.stop()
    }

    /// No press anywhere: Say it again is what reactivates the session and rebuilds the queue.
    func testAReplyAfterAResetActivatesTheSessionAgainAndBuildsAFreshQueue() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        seams.activationError = Seams.Refused()
        center.post(name: reset, object: nil)
        await settle { !speaker.speaking && seams.lines.last == "activate failed" }
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "the speaking claim is released")
        seams.activationError = nil
        seams.forget()
        speaker.speak("Again then.")
        await settle("the reply to start") { speaker.report.started }
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"])
        XCTAssertEqual(seams.engines.count, 2, "the engine the reset dropped is not reused")
        XCTAssertEqual(speaker.report.text, "Again then.")
        XCTAssertTrue(speaker.report.started)
        speaker.stop()
    }

    /// A frame the voice yields after the reset is never heard: what it lands on is a queue the
    /// handler has already dropped, and the reply it belonged to is over.
    func testAFrameTheVoiceYieldsAfterAResetIsNeverScheduled() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let held = HeldVoice()
        let speaker = await self.speaker(seams, audio, center, engine: held)
        speaker.speak("Hello there.")
        await settle("the first sentence's frame") { CapturingPlayerNode.scheduled.count >= 1 }
        let before = speaker.generation
        center.post(name: reset, object: nil)
        await settle { speaker.generation != before }
        // The frame that was in flight when the reset landed, delivered before anything is read.
        held.releaseTheHeldFrame()
        await settle { held.yieldedTheHeldFrame }
        await drain()
        XCTAssertEqual(CapturingPlayerNode.scheduled.count, 1, "the held frame reached no player")
        XCTAssertEqual(seams.engines.count, 1, "and built no queue to reach one on")
    }

    /// The voice is handed the reply as it is said (`Speakable`), not the markdown the transcript
    /// draws: the file name read with its dot, the emphasis gone, the code block its number.
    func testTheVoiceIsHandedTheReplyAsItIsSaid() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let heard = Heard()
        let voice = ScriptedVoice(frames: { sentence in
            heard.append(sentence)
            return [toneFrame(0.5)]
        })
        let speaker = await self.speaker(seams, audio, center, engine: voice)
        speaker.speak("Should I read `look.json`?\n\n**Yes.**\n\n```swift\nlet x = 1\n```")
        await settle("every sentence to reach the voice") { heard.sentences.count == 3 }
        XCTAssertEqual(heard.sentences, ["Should I read look dot json?", "Yes.", "See code block 1."])
        speaker.stop()
    }

    /// Each code block's sentence is a cue as it begins to be heard, in the order the reply says
    /// them: nothing is cued while the sentences are only made and queued, and each block's cue
    /// comes when everything before its sentence has been heard. The engine renders offline, so
    /// hearing is rendering, a slice at a time.
    func testEachCodeBlockIsCuedInOrderAsItsSentenceBeginsToBeHeard() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, heard: .dataRendered)
        let reply = TurnRef(device: DeviceID("phone"), sequence: 7)
        speaker.speak("Here is the first.\n\n```\nlet a = 1\n```\n\nThen the second.\n\n```\nlet b = 2\n```\n\n"
                      + "```\nlet c = 3\n```", reply: reply)
        // Five sentences, one frame each, all made and queued with nothing heard.
        await settle("every sentence to be queued") {
            CapturingPlayerNode.scheduled.filter { $0 == 1_920 }.count == 5
        }
        await drain()
        XCTAssertEqual(speaker.report.blocks, [], "a block was cued before a word was heard")
        XCTAssertNil(speaker.cue)

        let engine = try XCTUnwrap(seams.engines.last)
        let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                 frameCapacity: engine.manualRenderingMaximumFrameCount))
        var seen: [CodeBlockCue] = []
        for _ in 0..<200 where seen.count < 3 {
            _ = try engine.renderOffline(256, to: out)
            await drain()
            if let cue = speaker.cue, cue != seen.last { seen.append(cue) }
        }
        XCTAssertEqual(seen.map(\.number), [1, 2, 3], "the blocks were not cued one by one in order")
        XCTAssertEqual(seen.map(\.reply), [reply, reply, reply])
        XCTAssertEqual(seen.map(\.serial), [1, 2, 3])
        XCTAssertEqual(speaker.report.blocks, [1, 2, 3])
        speaker.stop()
    }

    /// A reply stopped before its block is heard cues nothing, and one said again cues its block
    /// afresh under a new serial.
    func testAStoppedReplyCuesNothingAndOneSaidAgainCuesAfresh() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, heard: .dataRendered)
        let reply = TurnRef(device: DeviceID("phone"), sequence: 8)
        let text = "First.\n\n```\nlet a = 1\n```"
        speaker.speak(text, reply: reply)
        await settle("both sentences queued") { CapturingPlayerNode.scheduled.filter { $0 == 1_920 }.count == 2 }
        speaker.stop()
        let engine = try XCTUnwrap(seams.engines.last)
        let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                 frameCapacity: engine.manualRenderingMaximumFrameCount))
        // The engine is stopped with the reply; whatever it renders, nothing is cued.
        for _ in 0..<20 { _ = try? engine.renderOffline(256, to: out) }
        await drain()
        XCTAssertNil(speaker.cue, "a stopped reply's block was cued")

        CapturingPlayerNode.scheduled = []
        // Its block first: said again, it is cued as it starts to be heard, with nothing before it.
        speaker.speak("```\nlet a = 1\n```", reply: reply)
        try await render(seams, until: "the block cued") { speaker.cue != nil }
        XCTAssertEqual(speaker.cue?.number, 1)
        XCTAssertEqual(speaker.cue?.serial, 1)
        speaker.speak("```\nlet a = 1\n```", reply: reply)
        try await render(seams, until: "the block cued again") { speaker.cue?.serial == 2 }
        XCTAssertEqual(speaker.cue?.number, 1)
        speaker.stop()
    }

    /// Renders the newest engine offline a slice at a time, as hearing is in these tests, until
    /// `condition` holds, or `slices` of it; the condition failing then is the test's failure.
    private func render(_ seams: Seams, until what: String, slices: Int = 400,
                        file: StaticString = #filePath, line: UInt = #line,
                        _ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<slices {
            if condition() { return }
            let engine = try XCTUnwrap(seams.engines.last, file: file, line: line)
            let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                     frameCapacity: engine.manualRenderingMaximumFrameCount))
            _ = try? engine.renderOffline(256, to: out)
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        await drain()
        XCTAssertTrue(condition(), "rendered \(slices) slices waiting for \(what)", file: file, line: line)
    }

    /// A reply that opens with a code block has nothing queued before the block's first frame:
    /// the cue still waits for that frame to begin to be heard, and not for it to be queued.
    func testABlockThatOpensTheReplyIsCuedOnlyAsItBeginsToBeHeard() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, heard: .dataRendered)
        CapturingPlayerNode.scheduled = []
        CapturingPlayerNode.peaks = []
        speaker.speak("```\nlet a = 1\n```\n\nAfter.", reply: TurnRef(device: DeviceID("phone"), sequence: 9))
        await settle("both sentences queued") { CapturingPlayerNode.scheduled.filter { $0 == 1_920 }.count == 2 }
        // What carries the block's mark is a lead-in of silence ahead of its first frame: queued
        // first, its length, and every sample of it zero.
        let lead = try XCTUnwrap(CapturingPlayerNode.scheduled.firstIndex(of: PlayQueue.leadIn), "no lead-in")
        let frame = try XCTUnwrap(CapturingPlayerNode.scheduled.firstIndex(of: 1_920))
        XCTAssertLessThan(lead, frame, "the lead-in is not ahead of the block's frame")
        XCTAssertEqual(CapturingPlayerNode.peaks[lead], 0, "the lead-in is not silence")
        XCTAssertGreaterThan(CapturingPlayerNode.peaks[frame], 0, "the block's frame is silence")
        await drain()
        XCTAssertNil(speaker.cue, "the block was cued as it was queued, before a frame was heard")
        XCTAssertEqual(speaker.report.blocks, [])
        try await render(seams, until: "the block cued") { speaker.cue != nil }
        XCTAssertEqual(speaker.cue?.number, 1)
        XCTAssertEqual(speaker.report.blocks, [1])
        speaker.stop()
    }

    /// A reply with a code block that lands while the microphone is open waits for it to close,
    /// and is read then as the turn it is: its block is cued under that turn, as it would have
    /// been had it been read when it landed.
    func testAReplyThatWaitedForTheMicrophoneCuesItsBlocksUnderItsTurn() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, heard: .dataRendered)
        var open = true
        speaker.microphoneOpen = { open }
        let reply = TurnRef(device: DeviceID("phone"), sequence: 12)
        XCTAssertTrue(speaker.speak("First.\n\n```\nlet a = 1\n```", answering: "asked", reply: reply))
        XCTAssertTrue(speaker.waitingForMicrophone)
        await drain()
        XCTAssertEqual(speaker.report.speaks, 0, "read into the open microphone")

        open = false
        speaker.microphoneClosed()
        XCTAssertFalse(speaker.waitingForMicrophone)
        try await render(seams, until: "the block cued") { speaker.cue != nil }
        XCTAssertEqual(speaker.cue?.reply, reply, "the block was cued under another turn")
        XCTAssertEqual(speaker.cue?.number, 1)
        XCTAssertEqual(speaker.report.blocks, [1])
        speaker.stop()
    }

    /// Only a code block's own line is a cue: prose that says "See code block 1." in so many words
    /// is read as prose, beside the block's line or with no block at all.
    func testProseThatSaysSeeCodeBlockIsNotACue() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, heard: .dataRendered)
        let reply = TurnRef(device: DeviceID("phone"), sequence: 10)
        CapturingPlayerNode.scheduled = []
        speaker.speak("See code block 1.\n\n```\nlet a = 1\n```\n\nDone.", reply: reply)
        await settle("every sentence queued") { CapturingPlayerNode.scheduled.filter { $0 == 1_920 }.count == 3 }
        try await render(seams, until: "the reply heard to its end") { !speaker.speaking }
        XCTAssertEqual(speaker.report.blocks, [1], "the prose was cued as the block, or the block twice")
        XCTAssertEqual(speaker.cue?.serial, 1)

        CapturingPlayerNode.scheduled = []
        speaker.speak("See code block 2.\n\nThere is no block.", reply: reply)
        await settle("both sentences queued") { CapturingPlayerNode.scheduled.filter { $0 == 1_920 }.count == 2 }
        try await render(seams, until: "the reply heard to its end") { !speaker.speaking }
        XCTAssertEqual(speaker.report.blocks, [], "a block that is not there was cued")
        XCTAssertEqual(speaker.cue?.serial, 1, "a cue for a block that is not there")
        speaker.stop()
    }

    /// An interruption between a block's frame being queued and the frame before it being heard:
    /// the mark goes with the frames it waits on into the rebuilt engine, and the block is cued
    /// once, as its sentence begins to be heard there.
    func testAnInterruptionBeforeABlockIsHeardCuesItOnceAfterTheRebuild() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, heard: .dataRendered)
        CapturingPlayerNode.scheduled = []
        speaker.speak("First.\n\n```\nlet a = 1\n```\n\nDone.", reply: TurnRef(device: DeviceID("phone"), sequence: 11))
        await settle("every sentence queued") { CapturingPlayerNode.scheduled.filter { $0 == 1_920 }.count == 3 }
        let engine = try XCTUnwrap(seams.engines.last)

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }
        await drain()
        XCTAssertEqual(speaker.report.blocks, [], "cued by the interruption")
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the queue rebuilt") { seams.engines.last !== engine }
        await settle("what nobody heard scheduled again") {
            CapturingPlayerNode.scheduled.filter { $0 == 1_920 }.count == 6
        }
        await drain()
        XCTAssertEqual(speaker.report.blocks, [], "cued by the rebuild, before a frame was heard")
        try await render(seams, until: "the reply heard to its end") { !speaker.speaking }
        XCTAssertEqual(speaker.report.blocks, [1], "not cued exactly once after the rebuild")
        XCTAssertEqual(speaker.cue?.serial, 1)
        speaker.stop()
    }

    func testAReplyWhoseSessionWillNotActivateBuildsNothing() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        seams.activationError = Seams.Refused()
        speaker.speak("Hello there.")
        await drain()
        XCTAssertEqual(seams.engines.count, 0, "no play queue is built under a dead session")
        XCTAssertFalse(speaker.speaking)
        XCTAssertFalse(speaker.report.started)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "the speaking claim is released")
    }

    func testAReplyToAVoiceThatIsNotResidentIsNotSpoken() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center,
                                         engine: ScriptedVoice(loads: false), ready: false)
        speaker.speak("Hello there.")
        await drain()
        XCTAssertEqual(seams.lines, [], "the session is not even activated for a voice there is not")
        XCTAssertFalse(speaker.speaking)
        XCTAssertEqual(speaker.report.speaks, 0)
    }

    /// There is no scene in it: a reply is spoken wherever the process is, and the hold it takes
    /// is what keeps the process there.
    func testAReplyIsSpokenWithNoSceneToBeInAndHoldsTheProcessOpen() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"])
        XCTAssertEqual(speaker.report.speaks, 1)
        XCTAssertTrue(speaker.holding, "the reply holds the process open while it is read")
        XCTAssertTrue(speaker.keeping, "and the keeper is what holds it")
        speaker.stop()
        XCTAssertFalse(speaker.holding, "a stopped reply lets go")
        XCTAssertFalse(speaker.keeping)
    }

    /// `first` is the time from `speak` to the reply's first frame, and nothing else: the clock
    /// moves two tenths between the two, so that is what the report says.
    func testTheReplysFirstFrameIsTheTimeFromSpeakToIt() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let clock = ManualClock()
        let voice = ScriptedVoice(frames: { _ in clock.advance(0.2); return [toneFrame(0.5)] })
        let speaker = await self.speaker(seams, audio, center, engine: voice, clock: clock)
        speaker.speak("Two tenths.")
        await settle("the reply's frame") { CapturingPlayerNode.scheduled.count >= 1 }
        XCTAssertEqual(speaker.report.first, 0.2, "what a listener waited, off the clock")
        speaker.stop()
    }

    /// `rtf` is the time the reply spent being made over the audio it made: half a second over
    /// two seconds is a quarter, exactly, since neither number is measured against the wall.
    func testTheReplysRealTimeFactorIsItsSynthesisOverItsAudio() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let clock = ManualClock()
        let voice = ScriptedVoice(frames: { _ in clock.advance(0.5); return [toneFrame(seconds: 2)] })
        let speaker = await self.speaker(seams, audio, center, engine: voice, clock: clock)
        speaker.speak("Two seconds of it.")
        await settle("the sentence to be measured") { speaker.report.rtf != nil }
        XCTAssertEqual(speaker.report.rtf, 0.25, "half a second of making, two seconds made")
        speaker.stop()
    }

    /// The measurements are the reply's, and made rather than defaulted: a stream that ends with
    /// no frame times nothing, so a reply nobody heard reports no number at all.
    func testASentenceThatSchedulesNoFrameLeavesTheReplyUnmeasured() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center,
                                         engine: ScriptedVoice(frames: { _ in [] }))
        speaker.speak("Nothing comes of this.")
        // Nothing is scheduled, so the queue is idle the moment the sentence is made and the
        // reply comes to its end: `speaking` going false is the reply having run.
        await settle("the reply to end") { !speaker.speaking }
        XCTAssertNil(speaker.report.first, "no frame was scheduled, so nothing was timed")
        XCTAssertNil(speaker.report.rtf)
        XCTAssertFalse(speaker.report.started)
        XCTAssertEqual(CapturingPlayerNode.scheduled.count, 0)
        speaker.stop()
    }

    /// And it is written once, by the first frame of the reply: a later sentence that makes
    /// nothing schedules nothing and leaves that time where it was.
    func testALaterSentenceThatSchedulesNoFrameLeavesTheReplysFirstFrame() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = ScriptedVoice(frames: { $0.hasPrefix("Loud") ? [toneFrame(0.5)] : [] })
        let speaker = await self.speaker(seams, audio, center, engine: voice)
        speaker.speak("Loud one. Nothing two. Loud three.")
        // The report is written in the same step as the frame it times, so a scheduled buffer is
        // the measurement being there. The waits are `>=` because the count only grows and two
        // sentences can pass between two polls; what the reply scheduled is asserted below, once
        // every sentence of it has been made.
        await settle("the first sentence's frame") { CapturingPlayerNode.scheduled.count >= 1 }
        let first = speaker.report.first
        XCTAssertNotNil(first, "the first sentence's frame was timed")
        await settle("the third sentence's frame") { CapturingPlayerNode.scheduled.count >= 2 }
        await drain()
        XCTAssertEqual(speaker.report.first, first, "the first frame's time is the first sentence's")
        XCTAssertEqual(CapturingPlayerNode.scheduled.count, 2,
                       "the sentence that made nothing scheduled nothing")
        speaker.stop()
    }

    /// A sentence whose stream throws after frames of it were yielded keeps those frames: they
    /// are queued behind nothing heard yet when the error arrives, the speaker takes the error as
    /// that sentence's end and goes on to the next, and all of it is heard in order.
    func testASentenceThatThrowsAfterItsFramesKeepsThemAndTheReplyGoesOn() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let heard = Heard()
        let voice = ScriptedVoice(frames: { sentence in
            heard.append(sentence)
            return [toneFrame(0.5)]
        }, cutShort: { $0.hasPrefix("Cut") })
        let speaker = await self.speaker(seams, audio, center, engine: voice, heard: .dataRendered)
        speaker.speak("Cut one. Whole two.")
        // Nothing is rendered yet, so the first sentence's frame is still waiting in the queue
        // when its stream throws and the second sentence is asked for.
        await settle("both sentences' frames to be queued") { CapturingPlayerNode.scheduled.count >= 2 }
        await drain()
        XCTAssertEqual(heard.sentences, ["Cut one.", "Whole two."], "the error ended the reply")
        XCTAssertEqual(CapturingPlayerNode.scheduled.count, 2, "the frame made before the error was dropped")
        XCTAssertFalse(speaker.report.finished, "the reply finished with nothing heard")
        try await render(seams, until: "the reply to be heard to its end") { speaker.report.finished }
        speaker.stop()
    }

    // MARK: The hold behind the lock

    /// A release that will be answered aloud holds the process open from there, and the keeper is
    /// what holds it: the silence is rendering before the turn has even been written.
    func testASpokenReleaseHoldsTheProcessOpenAndTheKeeperPlays() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.holding)
        XCTAssertTrue(speaker.keeping)
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"],
                       "the session is active before the engine the keeper needs")
        speaker.stop()
    }

    /// Nothing is held for a reply that could not be heard: the setting off, or a voice that is
    /// not resident at the release. A typed turn takes no hold because the chat never asks for
    /// one; what is held here is the ask itself.
    func testNothingIsHeldForAReplyThatCouldNotBeHeard() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        // The answer is also what makes a turn spoken, so a false here is a turn the chat does
        // not record — no later launch can read its reply aloud.
        XCTAssertFalse(speaker.awaitReply("a-turn", readAloud: false).spoken, "replies are not read aloud")
        XCTAssertFalse(speaker.holding)
        XCTAssertFalse(speaker.keeping)
        XCTAssertEqual(seams.lines, [], "and nothing is built for one")

        // Its own session: one `AudioSession` answers to one `Speaker`, as the app has one of each.
        let quietSeams = Seams()
        let quietAudio = AudioSession(center: center, configure: quietSeams.configure, deactivate: quietSeams.deactivate, isActive: { true })
        let quiet = await self.speaker(quietSeams, quietAudio, center,
                                       engine: ScriptedVoice(loads: false), ready: false)
        XCTAssertFalse(quiet.awaitReply("a-turn", readAloud: true).spoken, "the voice is not resident")
        XCTAssertFalse(quiet.holding)
        XCTAssertFalse(quiet.keeping)
        XCTAssertEqual(quietSeams.lines, [])
        XCTAssertEqual(seams.lines, [])
        let taken = speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(taken.spoken, "with the setting on and the voice resident, a spoken turn")
        XCTAssertTrue(taken.held, "and one the keeper is rendering for")
        speaker.stop()
    }

    /// The handover between the two owners: the reply arrives, `.speaking` is taken and the wait
    /// is let go, and the keeper never stops in between — a gap there is the process suspended
    /// with the reply half read.
    func testTheKeeperDoesNotStopBetweenTheWaitAndTheReply() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertEqual(speaker.keeperTransitions, ["playing"])
        speaker.speak("Hello there.", answering: "a-turn")
        await settle { speaker.report.started }
        XCTAssertTrue(speaker.holding)
        XCTAssertEqual(speaker.keeperTransitions, ["playing"],
                       "the silence carried on from the wait into the reply")
        speaker.stop()
        XCTAssertEqual(speaker.keeperTransitions, ["playing", "stopped"])
        XCTAssertFalse(speaker.holding)
    }

    /// A second turn's claim arriving while the first's hold still stands is the moment to bring
    /// back a keeper that is down: nothing else is coming for it, since the hold's answer has not
    /// changed, and a hold nothing renders for is a hold on paper.
    func testAClaimTakenWhileAHoldStandsBringsBackAKeeperThatIsDown() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.keeping)

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }
        XCTAssertTrue(speaker.holding, "the first turn's wait stands, with nothing rendering for it")

        XCTAssertTrue(speaker.awaitReply("another-turn", readAloud: true).held)
        XCTAssertTrue(speaker.keeping, "the second claim brought the keeper back")
    }

    /// What iOS counts as audio under the `audio` background mode is a running engine, not a
    /// playing node: a keeper stopped on an engine left running is a process that never suspends,
    /// which is a phone awake in a pocket for as long as the app lives.
    func testNothingRunsWhenNothingIsHeld() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.running, "the hold is a running engine")

        speaker.speak("Hello there.", answering: "a-turn")
        await settle { speaker.report.started }
        speaker.stop()
        XCTAssertEqual(speaker.keeperTransitions, ["playing", "stopped"])
        XCTAssertFalse(speaker.holding)
        XCTAssertFalse(speaker.running, "the engine stops with the last hold")

        // And the nodes are still attached, so the next hold is the engine started again.
        speaker.awaitReply("another-turn", readAloud: true)
        XCTAssertTrue(speaker.running)
        XCTAssertTrue(speaker.keeping)
    }

    /// Two things said before the first is answered: the chat lets a second press append while
    /// the harness is busy, and each turn holds for itself. The first being answered and heard to
    /// its end does not let go of the second's wait, and the keeper never stops between them.
    func testASecondSpokenTurnIsStillHeldForWhenTheFirstIsAnswered() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        // A voice that makes no audio: the reply is over the moment its sentence is made, which
        // is the drain this is about.
        let speaker = await self.speaker(seams, audio, center,
                                         engine: ScriptedVoice(frames: { _ in [] }))
        speaker.awaitReply("A", readAloud: true)
        speaker.awaitReply("B", readAloud: true)
        XCTAssertTrue(speaker.keeping)

        speaker.speak("Paris.", answering: "A")
        await settle("A's reply to end") { !speaker.speaking }
        XCTAssertTrue(speaker.holding, "B was said too, and nothing has answered it")
        XCTAssertTrue(speaker.keeping)
        XCTAssertEqual(speaker.keeperTransitions, ["playing"], "the silence never stopped")

        speaker.speak("Rome.", answering: "B")
        await settle("B's reply to end") { !speaker.speaking }
        XCTAssertFalse(speaker.holding, "both are answered")
        XCTAssertFalse(speaker.keeping)
    }

    /// The reply coming to its end is what lets go, and the reply is over only when every
    /// sentence is made and the queue is empty: a queue idle between two sentences is not it.
    func testTheHoldOutlastsAQueueThatIsIdleWhileASentenceIsStillBeingMade() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let held = HeldSecondSentence()
        let speaker = await self.speaker(seams, audio, center, engine: held)
        speaker.speak("One. Two.")
        await settle("the second sentence to be asked for") { held.sentencesAsked == 2 }
        XCTAssertTrue(speaker.speaking, "one sentence is made and the queue is empty; the reply is not over")
        XCTAssertTrue(speaker.holding)
        XCTAssertTrue(speaker.keeping)
        held.releaseTheSecondSentence()
        await settle("the reply to end") { !speaker.speaking }
        XCTAssertFalse(speaker.holding, "the last sentence made, and nothing left to hear")
        XCTAssertFalse(speaker.keeping)
    }

    /// The wait is let go when the turn it was taken for cannot land: the chat calls this on a
    /// failure and when it stops answering at all.
    func testTheWaitIsLetGoWhenTheTurnFails() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.keeping)
        speaker.endAwaiting("a-turn", "the turn failed")
        XCTAssertFalse(speaker.holding)
        XCTAssertFalse(speaker.keeping)
    }

    /// An uncapped wait would keep a pocketed phone awake for as long as nothing came back.
    func testTheWaitIsCappedSoAReplyThatNeverComesLetsGo() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, ceiling: .milliseconds(20))
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.holding)
        await settle("the ceiling to run out") { !speaker.holding }
        XCTAssertFalse(speaker.keeping)
    }

    /// A wait the person hears (`waitCarried`, here a conversation's input) over a turn still running (`turnRunning`) stands
    /// past the ceiling, pass after pass, and is capped at the outer bound from when it was taken.
    func testAHeardWaitOverARunningTurnStandsPastTheCeilingUntilTheOuterBound() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { false })
        let speaker = await self.speaker(seams, audio, center, ceiling: .milliseconds(40), outerBound: .milliseconds(600))
        speaker.conversationHears = { true }
        speaker.turnRunning = { true }
        let taken = ContinuousClock.now
        speaker.awaitReply("a-turn", readAloud: true)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(speaker.holding, "a heard wait over a running turn ended at the ceiling")
        XCTAssertEqual(speaker.awaiting, ["a-turn"])
        await settle("the outer bound to end the wait") { !speaker.holding }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - taken, .milliseconds(600), "the wait ended before its outer bound")
        XCTAssertEqual(speaker.awaiting, [])
        XCTAssertFalse(speaker.keeping)
    }

    /// A wait nothing carries (Receipts or Off, replies muted, no conversation) ends at the first
    /// ceiling though its turn is still running: no silent session is held to wait.
    func testASilentWaitEndsAtTheCeilingThoughItsTurnRuns() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { false })
        let speaker = await self.speaker(seams, audio, center, ceiling: .milliseconds(40), outerBound: .seconds(60))
        speaker.conversationHears = { false }
        speaker.turnRunning = { true }
        let taken = ContinuousClock.now
        speaker.awaitReply("a-turn", readAloud: true)
        await settle("the ceiling to end the silent wait") { !speaker.holding }
        XCTAssertLessThan(ContinuousClock.now - taken, .seconds(5), "a silent wait stood past its ceiling")
        XCTAssertEqual(speaker.capped("gone"), "capped at 0.04 seconds; the reply never landed")
    }

    /// A heard wait whose turn the harness has closed ends at the next pass: the bound is the
    /// turn's running, not the bed's playing.
    func testAHeardWaitEndsAtTheNextPassOnceItsTurnStops() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { false })
        let speaker = await self.speaker(seams, audio, center, ceiling: .milliseconds(40), outerBound: .seconds(60))
        var running = true
        speaker.conversationHears = { true }
        speaker.turnRunning = { running }
        speaker.awaitReply("a-turn", readAloud: true)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(speaker.holding)
        running = false
        await settle("the next pass to end the wait") { !speaker.holding }
        XCTAssertEqual(speaker.awaiting, [])
    }

    /// The pass's own answer, read as a run would: the line said for a wait that stands, and for
    /// one the outer bound ends.
    func testTheCeilingsLineSaysWhetherTheWaitStandsOrTheOuterBoundEndedIt() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { false })
        let standing = await self.speaker(seams, audio, center, outerBound: .seconds(60))
        standing.conversationHears = { true }
        standing.turnRunning = { true }
        standing.awaitReply("a-turn", readAloud: true)
        XCTAssertEqual(standing.capped("a-turn"), "the ceiling passed with the turn running and the wait heard; it stands")
        XCTAssertEqual(standing.awaiting, ["a-turn"])
        standing.endAwaiting("a-turn", "the test is done")

        let bounded = await self.speaker(seams, audio, center, outerBound: .zero)
        bounded.conversationHears = { true }
        bounded.turnRunning = { true }
        bounded.awaitReply("b-turn", readAloud: true)
        XCTAssertEqual(bounded.capped("b-turn"), "capped at 0.0 seconds; the turn was still running")
        XCTAssertEqual(bounded.awaiting, [])
    }

    /// A reply that is refused every pass ends the same wait as one that never comes, so the
    /// ceiling's line says which: a run that read "the reply never landed" while the reply was in
    /// fact landing and being turned away sent the reading somewhere else entirely.
    func testTheCapSaysWhetherTheReplyLandedAndWasRefused() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertEqual(speaker.capped("no-reply"), "capped at 120.0 seconds; the reply never landed")

        // What the phone met: a session something had invalidated, and a configure the system
        // refuses, so every pass offers the reply and every pass turns it away.
        seams.activationError = Seams.Refused()
        audio.invalidate()
        XCTAssertFalse(speaker.speak("Paris.", answering: "a-turn"))
        audio.invalidate()
        XCTAssertFalse(speaker.speak("Paris.", answering: "a-turn"))
        XCTAssertEqual(speaker.capped("a-turn"),
                       "capped at 120.0 seconds; the reply landed and was not taken, 2 times")
        XCTAssertFalse(speaker.holding, "the cap lets the wait go either way")
    }

    /// iOS posts an interruption at the lock screen with no call and no Siri in it. Dropping the
    /// hold there is the process suspended with the reply unheard, so a `.began` ends nothing: it
    /// marks the engine dead, and the rebuild that follows brings the keeper back.
    func testAnInterruptionWhileAwaitingKeepsTheHoldAndTheRebuildBringsTheKeeperBack() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.keeping)

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }
        XCTAssertTrue(speaker.holding, "the wait stands: nothing said the reply was not coming")

        seams.forget()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the keeper to come back") { speaker.keeping }
        XCTAssertTrue(speaker.holding)
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"],
                       "the session is active before the engine that was rebuilt for it")
        speaker.stop()
    }

    /// The same mid-reply, recovered by the configuration change a real interruption's end posts:
    /// what nobody had heard is scheduled again and the reply carries on.
    func testAnInterruptionMidReplyKeepsWhatWasOwedAndAConfigurationChangePutsItBack() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        let scheduled = CapturingPlayerNode.scheduled.count
        XCTAssertGreaterThan(scheduled, 0)
        let engine = try? XCTUnwrap(seams.engines.last)

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }
        XCTAssertTrue(speaker.holding, "both owners stand")
        XCTAssertTrue(speaker.speaking, "and the reply is not over")

        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the keeper to come back") { speaker.keeping }
        XCTAssertEqual(CapturingPlayerNode.scheduled.count, scheduled * 2,
                       "what nobody heard was scheduled again")
        XCTAssertTrue(speaker.holding)
        speaker.stop()
    }

    /// A call still up when the end arrives: activation is refused, so nothing is rebuilt and the
    /// keeper stays down — but the hold is not dropped by that, it is dropped by its ceiling.
    func testARebuildThatCannotActivateLeavesTheHoldUpUntilTheCeiling() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center, ceiling: .seconds(2))
        speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(speaker.keeping)

        seams.activationError = Seams.Refused()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the refused activation") { seams.lines.contains("activate failed") }
        // The line is written on the session's queue; the end's handler acts on it after.
        await audio.settled()
        await drain()
        XCTAssertFalse(speaker.keeping, "nothing is built under a session that will not activate")
        XCTAssertTrue(speaker.holding, "and the refusal is not the reply's end")

        await settle("the ceiling to run out") { !speaker.holding }
    }

    /// The other owner's bound: a reply whose audio stopped and whose engine nothing rebuilt is
    /// over when the ceiling says so, so a hold cannot outlive its reply by more than that.
    func testAReplyThatStopsMakingProgressIsEndedByTheCeiling() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let held = HeldSecondSentence()
        let speaker = await self.speaker(seams, audio, center, engine: held, ceiling: .milliseconds(100))
        speaker.speak("One. Two.")
        await settle("the reply to be held up") { held.sentencesAsked == 2 }
        XCTAssertTrue(speaker.speaking)
        await settle("the ceiling to end it") { !speaker.speaking }
        XCTAssertFalse(speaker.holding, "no hold stands past the ceiling without progress")
        XCTAssertFalse(speaker.keeping)
        held.releaseTheSecondSentence()
    }

    /// Signing out mid-reply: the login goes, so the reply goes with it. What the chat calls is
    /// `stop`, and a reply that had begun must not carry on reading for an account that is gone,
    /// nor leave `.speaking` standing until a drain nobody is waiting for.
    func testStoppingMidReplyEndsTheReplyAndBothHolds() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let held = HeldVoice()
        let speaker = await self.speaker(seams, audio, center, engine: held)
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.")
        await settle("the reply to start") { speaker.report.started }
        XCTAssertTrue(speaker.speaking)
        XCTAssertTrue(speaker.holding)

        speaker.stop()

        XCTAssertFalse(speaker.speaking, "the reply is over")
        XCTAssertFalse(speaker.holding, "and neither owner is still holding the process open")
        XCTAssertFalse(speaker.keeping)
        // The frame that was in flight belongs to a reply nobody is hearing.
        held.releaseTheHeldFrame()
        await settle("the held frame") { held.yieldedTheHeldFrame }
        await drain()
        XCTAssertEqual(CapturingPlayerNode.scheduled.count, 1, "nothing was queued after the stop")
        XCTAssertFalse(speaker.holding)
    }

    /// A reset takes the engine, so it takes the keeper too; both owners go with the reply.
    func testAResetWhileAHoldStandsDropsBothOwnersAndTheKeeper() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.")
        await settle { speaker.report.started }
        XCTAssertTrue(speaker.keeping)
        center.post(name: reset, object: nil)
        await settle("the reply to end") { !speaker.speaking }
        XCTAssertFalse(speaker.holding, "both owners let go")
        XCTAssertFalse(speaker.keeping, "and the keeper went with the engine")
    }


    /// The frames Pocket was still yielding when the interruption landed. Playing them would mean
    /// restarting a dead engine, and that throw reads to the voice as the sentence's end, so the
    /// rest of the sentence would be lost. They are owed instead, and the rebuild plays the lot.
    func testFramesThatArriveWhileTheEngineIsDeadAreOwedAndPlayedByTheRebuild() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = FramesAfterTheInterruption()
        let speaker = await self.speaker(seams, audio, center, engine: voice)
        let lengths = FramesAfterTheInterruption.lengths.map { AVAudioFrameCount(toneFrame(seconds: $0).count) }
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.", answering: "a-turn")
        await settle("the first frame") { CapturingPlayerNode.scheduled == [lengths[0]] }
        let engine = seams.engines.last

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        // Pocket yields the rest of the sentence into a queue with no engine under it.
        voice.releaseTheRest()
        await settle("the rest of the sentence") { voice.yieldedTheRest }
        await drain()
        XCTAssertEqual(CapturingPlayerNode.scheduled, [lengths[0]],
                       "nothing was played on the dead engine")
        XCTAssertTrue(speaker.speaking, "and the sentence did not end at a throw")

        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the rebuild") { speaker.keeping }
        XCTAssertEqual(CapturingPlayerNode.scheduled, [lengths[0]] + lengths,
                       "every frame of the sentence reached the new player, in order")
        speaker.stop()
    }


    /// A rebuild refused earlier leaves no engine at all, and what it owed is owed still. The end
    /// that comes after does not read "no engine" as "nothing to do": it builds one from nothing
    /// and plays what was owed.
    func testAnEndAfterARefusedRebuildStillPlaysWhatWasOwed() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        CapturingPlayerNode.scheduled = []
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.", answering: "a-turn")
        await settle("the first frame") { CapturingPlayerNode.scheduled.count == 1 }
        let owed = CapturingPlayerNode.scheduled

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        // The end that arrives while a call still has the session: nothing is built.
        seams.activationError = Seams.Refused()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the refusal") { seams.lines.contains("activate failed") }
        // The line is written on the session's queue; the end's handler acts on it after.
        await audio.settled()
        await drain()
        XCTAssertFalse(speaker.keeping, "no engine, and the frame still owed")
        XCTAssertEqual(CapturingPlayerNode.scheduled, owed)
        XCTAssertTrue(speaker.holding)

        // The call ends: the second end builds from nothing and plays what was owed.
        seams.activationError = nil
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the keeper to come back") { speaker.keeping }
        XCTAssertEqual(CapturingPlayerNode.scheduled, owed + owed,
                       "the owed frame reached the engine built after the refusal")
        speaker.stop()
    }

    /// A start that throws is a refused rebuild, not a rebuild: buffers left scheduled on a
    /// stopped engine are a reply nobody hears reported as playing.
    func testARebuildWhoseEngineWillNotStartKeepsWhatWasOwedForTheNextOne() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        CapturingPlayerNode.scheduled = []
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.", answering: "a-turn")
        await settle("the first frame") { CapturingPlayerNode.scheduled.count == 1 }
        let owed = CapturingPlayerNode.scheduled
        let engine = seams.engines.last

        // The next engine built will not start.
        seams.playEngineRefusals = 1
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the engine that will not start") { seams.engines.count == 2 }
        await drain()
        XCTAssertEqual(CapturingPlayerNode.scheduled, owed,
                       "nothing was scheduled on an engine that would not start")
        XCTAssertFalse(speaker.keeping)
        XCTAssertTrue(speaker.holding, "and the reply is still owed")

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the rebuild that works") { speaker.keeping }
        XCTAssertEqual(CapturingPlayerNode.scheduled, owed + owed,
                       "the owed frame played on the engine that started")
        speaker.stop()
    }


    /// A release whose keeper cannot start: the reply is still one to read aloud, so the turn is
    /// still spoken, but nothing is rendering and nothing says otherwise. The reply is read when
    /// it lands and the session comes back, which is also what brings the keeper up.
    func testAReleaseWhoseKeeperCannotStartIsSpokenButNotHeld() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = await self.speaker(seams, audio, center)
        seams.activationError = Seams.Refused()

        let wait = speaker.awaitReply("a-turn", readAloud: true)
        XCTAssertTrue(wait.spoken, "its reply would be read aloud, so the turn is a spoken one")
        XCTAssertFalse(wait.held, "but nothing is rendering, so nothing is held")
        XCTAssertFalse(speaker.keeping)
        XCTAssertFalse(speaker.holding, "and the chat is not told the process is held")
        XCTAssertEqual(seams.engines.count, 0, "nothing was built under a session that refused")

        seams.activationError = nil
        XCTAssertTrue(speaker.speak("Paris.", answering: "a-turn"), "the reply is taken")
        await settle("the reply to start") { speaker.report.started }
        XCTAssertTrue(speaker.keeping, "and reading it is what brings the keeper up")
        XCTAssertTrue(speaker.holding)
        speaker.stop()
    }

    /// The frames Pocket yields after a rebuild that was refused. The format is the voice's rate
    /// and not the engine's, so a frame made while there is no engine at all is still owed; the
    /// end that works plays the whole sentence, in order.
    func testFramesThatArriveAfterARefusedRebuildAreOwedAndPlayedInOrder() async {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = FramesAfterTheInterruption()
        let speaker = await self.speaker(seams, audio, center, engine: voice)
        let lengths = FramesAfterTheInterruption.lengths.map { AVAudioFrameCount(toneFrame(seconds: $0).count) }
        speaker.awaitReply("a-turn", readAloud: true)
        speaker.speak("Hello there.", answering: "a-turn")
        await settle("the first frame") { CapturingPlayerNode.scheduled == [lengths[0]] }

        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: began])
        await settle("the engine to be marked dead") { !speaker.keeping }

        // An end while a call still holds the session: refused, and the engine goes with it.
        seams.activationError = Seams.Refused()
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the refusal") { seams.lines.contains("activate failed") }
        // The line is written on the session's queue; the end's handler acts on it after.
        await audio.settled()
        await drain()

        // Pocket yields the rest of the sentence into a queue with no engine and no session.
        voice.releaseTheRest()
        await settle("the rest of the sentence") { voice.yieldedTheRest }
        await drain()
        XCTAssertEqual(CapturingPlayerNode.scheduled, [lengths[0]], "nothing reached a player")

        seams.activationError = nil
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: ended])
        await settle("the rebuild that works") { speaker.keeping }
        XCTAssertEqual(CapturingPlayerNode.scheduled, [lengths[0]] + lengths,
                       "every frame of the sentence was owed and played, in order")
        speaker.stop()
    }

    // MARK: PlayQueue


    /// The category flipping as the phone locks, or a route change: the engine stops and posts a
    /// configuration change, taking what was scheduled on its node with it. What had not been
    /// heard is put back, in order, on a fresh engine over a session activated first.
    func testAConfigurationChangeRebuildsTheQueueAndReschedulesWhatWasNotHeard() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let queue = PlayQueue(makeEngine: { seams.makePlayEngine(rate: Voice.rate) }, center: center)
        queue.ensureActive = { try audio.ensureActive() }
        CapturingPlayerNode.scheduled = []
        // Two lengths, so the order they come back in is readable and a reversed reschedule fails.
        let short = toneFrame(seconds: 0.1)
        let long = toneFrame(seconds: 0.2)
        try queue.play(short, rate: Voice.rate)
        try queue.play(long, rate: Voice.rate)
        let lengths = [AVAudioFrameCount(short.count), AVAudioFrameCount(long.count)]
        XCTAssertEqual(CapturingPlayerNode.scheduled, lengths)
        let engine = try XCTUnwrap(seams.engines.last)
        seams.forget()

        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the rebuild") { queue.rescheduled != nil }
        XCTAssertEqual(queue.rescheduled, 2, "both buffers were still owed")
        XCTAssertEqual(seams.lines, ["activate ok", "engine made"],
                       "the session is active before the new engine exists")
        XCTAssertEqual(seams.engines.count, 2, "the dead engine is not reused")
        XCTAssertEqual(CapturingPlayerNode.scheduled, lengths + lengths,
                       "what was not heard was scheduled again, in the order it was scheduled")
        XCTAssertFalse(queue.isIdle, "the same two buffers are owed, not four")
        XCTAssertFalse(queue.keeping, "no hold stood, so no keeper came back")
    }

    /// The buffers the dead node discards fire their completions as if they had played. Under a
    /// new epoch they move nothing: after the rebuild the frame is owed on the new engine and
    /// nothing has announced a drain, so a reply is not ended by the engine it lost.
    func testTheStaleCompletionsOfARebuildMoveTheCountNowhere() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let queue = PlayQueue(makeEngine: { seams.makePlayEngine(rate: Voice.rate) }, center: center)
        queue.ensureActive = { try audio.ensureActive() }
        let drained = Drains()
        queue.onDrained = { drained.count() }
        try queue.play(toneFrame(0.1), rate: Voice.rate)
        let engine = try XCTUnwrap(seams.engines.last)

        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the rebuild") { queue.rescheduled != nil }
        await drain()
        XCTAssertEqual(drained.value, 0, "the discarded buffer's completion drained nothing")
        XCTAssertFalse(queue.isIdle, "the frame is still owed on the new engine")
    }

    /// A hold that stood through the rebuild is still standing after it, on the new engine.
    func testARebuildBringsTheKeeperBackWhenAHoldStands() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let queue = PlayQueue(makeEngine: { seams.makePlayEngine(rate: Voice.rate) }, center: center)
        queue.ensureActive = { try audio.ensureActive() }
        queue.hold(true)
        XCTAssertTrue(queue.keeping)
        let engine = try XCTUnwrap(seams.engines.last)

        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        await settle("the rebuild") { queue.rescheduled != nil }
        XCTAssertEqual(queue.rescheduled, 0, "nothing was owed")
        XCTAssertTrue(queue.keeping, "the silence came back with the engine")
        XCTAssertEqual(queue.keeperTransitions, ["playing", "stopped", "playing"])
        queue.hold(false)
    }

    /// One engine's configuration change is not another's: a queue told about a change in the
    /// microphone's engine rebuilds nothing.
    func testAConfigurationChangeForAnotherEngineChangesNothing() async throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let queue = PlayQueue(makeEngine: { seams.makePlayEngine(rate: Voice.rate) }, center: center)
        queue.ensureActive = { try audio.ensureActive() }
        try queue.play(toneFrame(0.1), rate: Voice.rate)
        seams.forget()
        let somebodyElse = AVAudioEngine()

        center.post(name: .AVAudioEngineConfigurationChange, object: somebodyElse)
        await drain()
        XCTAssertNil(queue.rescheduled, "nothing was rebuilt")
        XCTAssertEqual(seams.lines, [])
        XCTAssertEqual(seams.engines.count, 1)
    }

    /// The speed setting is read as each frame is queued, so a change is heard from the next
    /// frame and never waits for the engine to be rebuilt.
    func testASpeedChangeIsHeardFromTheNextFrame() throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let pace = Pace(1.0)
        let queue = PlayQueue(makeEngine: { seams.makePlayEngine(rate: Voice.rate) }, center: center, speed: { pace.value })
        queue.ensureActive = { try audio.ensureActive() }
        try queue.play(toneFrame(0.1), rate: Voice.rate)
        XCTAssertEqual(queue.timePitch?.rate, 1.0)
        pace.value = 1.3
        try queue.play(toneFrame(0.1), rate: Voice.rate)
        XCTAssertEqual(queue.timePitch?.rate, 1.3)
        XCTAssertEqual(seams.engines.count, 1, "a speed change rebuilt the engine")
    }

    /// A media services reset speaks to no node, the time-pitch unit included: the speed is not
    /// read there, the old unit is neither read nor written, and the next frame's build takes it.
    func testAResetDoesNotTouchTheSpeed() throws {
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let pace = Pace(1.2)
        var units: [WatchedTimePitch] = []
        let queue = PlayQueue(makeEngine: { seams.makePlayEngine(rate: Voice.rate) }, center: center, speed: { pace.value },
                              makeTimePitch: { let unit = WatchedTimePitch(); units.append(unit); return unit })
        queue.ensureActive = { try audio.ensureActive() }
        try queue.play(toneFrame(0.1), rate: Voice.rate)
        let reads = pace.reads
        let old = try XCTUnwrap(units.first)
        XCTAssertTrue(queue.timePitch === old)
        old.touches = []
        old.watching = true
        queue.reset()
        old.watching = false
        XCTAssertEqual(old.touches, [], "the reset spoke to the old time-pitch unit")
        XCTAssertEqual(pace.reads, reads, "the reset read the speed")
        XCTAssertNil(queue.timePitch)
        pace.value = 0.9
        try queue.play(toneFrame(0.1), rate: Voice.rate)
        XCTAssertEqual(queue.timePitch?.rate, 0.9)
    }

    func testAResetQueueBuildsANewEngineAndNewNodesOnTheNextPlay() throws {
        var built = 0
        let rate = 24_000
        // Offline manual rendering: the engine starts and the node plays without an audio device.
        let queue = PlayQueue(makeEngine: {
            built += 1
            let engine = AVAudioEngine()
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
            try? engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
            return engine
        })
        let clip = [Float](repeating: 0.1, count: 480)
        try queue.play(clip, rate: rate)
        try queue.play(clip, rate: rate)
        XCTAssertEqual(built, 1, "the engine is kept between clips")
        let node = try XCTUnwrap(queue.node)
        let timePitch = try XCTUnwrap(queue.timePitch)
        queue.reset()
        XCTAssertNil(queue.node, "a node cannot be attached to a second engine")
        XCTAssertNil(queue.timePitch)
        try queue.play(clip, rate: rate)
        XCTAssertEqual(built, 2)
        XCTAssertFalse(queue.node === node, "a new player")
        XCTAssertFalse(queue.timePitch === timePitch, "a new time-pitch unit")
    }
}


/// A time-pitch unit that writes down each read and write of its parameters while it is watched.
final class WatchedTimePitch: AVAudioUnitTimePitch {
    var watching = false
    var touches: [String] = []
    private func touch(_ what: String) { if watching { touches.append(what) } }
    override var rate: Float {
        get { touch("rate read"); return super.rate }
        set { touch("rate set"); super.rate = newValue }
    }
    override var pitch: Float {
        get { touch("pitch read"); return super.pitch }
        set { touch("pitch set"); super.pitch = newValue }
    }
    override var overlap: Float {
        get { touch("overlap read"); return super.overlap }
        set { touch("overlap set"); super.overlap = newValue }
    }
    override var bypass: Bool {
        get { touch("bypass read"); return super.bypass }
        set { touch("bypass set"); super.bypass = newValue }
    }
}

/// The marks one task made under `prefix`, in order (`Perf.observer`).
final class SpokenMarks: @unchecked Sendable {
    private let lock = NSLock()
    private let prefix: String
    private var kept: [String] = []
    init(_ prefix: String = "speak.sentence") { self.prefix = prefix }
    var sentences: [String] { lock.withLock { kept } }
    var add: @Sendable (String) -> Void {
        { [self] name in if name.hasPrefix(prefix) { lock.withLock { kept.append(name) } } }
    }
}

/// A speed setting the test moves, counting its reads.
final class Pace: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: Float
    private var count = 0
    init(_ value: Float) { kept = value }
    var value: Float {
        get { lock.withLock { count += 1; return kept } }
        set { lock.withLock { kept = newValue } }
    }
    var reads: Int { lock.withLock { count } }
}
