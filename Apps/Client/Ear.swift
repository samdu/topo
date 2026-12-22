#if os(iOS)
import TopoCore
import AVFoundation
import Observation
#if canImport(FluidAudio)
import FluidAudio
#endif

private let log = TopoLog(.models)

/// Speech to text on this phone: Parakeet Ultra (moondream's post-training of parakeet-tdt-0.6b-v3)
/// through FluidAudio, rescored against the person's own `Vocabulary`, the words the recogniser
/// breaks on. The microphone's audio never leaves the device. Daphne chose it on Sam's own
/// recordings, through the same path, booster and gates (samdu/daphne-assistant#205): boosted WER
/// 0.027 against v2's 0.059, seventeen of twenty vocabulary words against eighteen, and no invented
/// jargon from either — measured on FluidAudio 0.17.7's decode path, which 0.18.5's long-form
/// path has changed since.
///
/// The model is a bundle (`BundleStore`, `parakeet-ultra`, 632 MB of CoreML), copied and
/// checked into `Application Support/Ear` from whichever source the build has: the Apple-hosted
/// pack, the app's own resources (an install-page build) or a folder a debug launch names. The
/// CTC spotter the vocabulary is rescored with (98 MB) is a download of `ModelDownloads`'s, into
/// FluidAudio's own cache, where its boosting session reads the tokenizer; it is not a condition of
/// the ear. Ultra recognising bare is still the ear, so the ear is ready once Ultra is resident,
/// and the boost joins it when the spotter has arrived and compiled, without a press waiting on it.
/// Until Ultra is resident, or if it fails to load, `VoiceInput` refuses a press with `summary`:
/// this is the phone's one ear.
///
/// A phone whose earlier build downloaded Parakeet v2 hears with v2 while Ultra's copy is not yet
/// in its store (an update's first launch fetches a TestFlight build's pack), and the copy is made
/// beside it; the launch after, the ear is Ultra and v2's folder is removed. Nothing downloads v2.
///
/// Published state lives on the main actor; recognition itself runs in `EarEngine`, an actor,
/// because a CoreML decode on the main thread is a visible freeze.
@MainActor
@Observable
final class Ear {
    /// `fetching` is the store making Ultra's copy — a pack's download first where the system has
    /// not finished it; `loading` is the CoreML compile from disk, which after an install is the
    /// Neural Engine compiling the model for this phone, and takes its time.
    enum State: Equatable { case cold, fetching, loading, ready, failed }

    private(set) var state: State = .cold
    /// Why the ear is not available when it is not, or why the vocabulary is not applied when
    /// the ear is ready without it. Cleared by the next `prepare`, or by the rebuild that works.
    private(set) var trouble: String?
    /// Where the load has got to: a state that says only that it is preparing for a minute reads as hung.
    private(set) var progress = ""
    /// The acoustic model resident or compiling, nil before a load.
    private(set) var model: EarModel?
    /// How far a pack's download has come, while the store waits on one.
    private(set) var fraction: Double?
    /// Whether the store has begun a copy, rather than still finding its copy whole.
    private(set) var copyingNow = false
    /// Whether the spotter is resident, and with it the boost the vocabulary rides.
    private(set) var spotterResident = false

    /// The manifest entries the ear downloads: the spotter alone. Parakeet v2's entry stays in the
    /// manifest so a phone's earlier download of it is kept until Ultra replaces it, and is never
    /// asked for.
    static let models = [ModelManifest.ctc]

    /// What `loading` reads as: the step a first load after an install spends its time in.
    static let preparing = "preparing the models for this phone"
    /// What the line says while the store finds its copy whole, which every launch does and draws
    /// no meter for (`Setup.launchWords`).
    nonisolated static let checking = "checking Topo's ear"
    nonisolated static let downloading = "downloading Topo's ear"
    nonisolated static let copying = "copying Topo's ear"

    /// Parakeet eats 16 kHz mono, so the microphone is converted to that and nothing else.
    nonisolated static let rate = 16000

    /// The words the recogniser is rescored towards, canonical spellings only, the person's to
    /// edit. Every edit rebuilds the spotter's session, so a word works from the next press.
    let vocabulary: Vocabulary

    /// The rescorer's gate. No aliases: the stt-tune sweep (160 configurations over Sam's own
    /// recordings) found that multiword aliases and FluidAudio's default similarity were the
    /// whole corruption engine ("get some" → "jetsam"). The similarity bar and FluidAudio's
    /// confident-word bias gate are the person's (`NameMatch`, kept beside the list), and every
    /// move of either rebuilds the session as an edit does. The rescorer's other knobs stay stock
    /// because past these gates they measurably do nothing. A term shorter than `minTermLength`
    /// is ignored by the rescorer, so the store refuses one. The booster rescores on the
    /// spotter's own tokenizer, so it is the same over Ultra as over v2.
    nonisolated static let minTermLength = 3

    private let engine: any SpeechEngine
    private let downloads: ModelDownloads
    private let store: BundleStore
    private let source: any BundleSource
    /// Whether this launch's copy of Ultra beside a resident v2 is under way, so a foreground
    /// asks for one only.
    private var copyingBeside = false
    /// Whether the spotter's compile has been asked for, so it is asked for once.
    private var spotterAsked = false
    /// Whether `prepare` has made this ear, so a foreground carries on its spotter's download.
    private var prepared = false

    /// Counts the lists handed to the engine, so of two edits in flight the later one is the
    /// session that stands whichever finishes first.
    private var vocabularyVersion = 0

    init(vocabulary: Vocabulary = Vocabulary(), engine: any SpeechEngine = Ear.defaultEngine(),
         store: BundleStore = .ear(), source: (any BundleSource)? = nil, downloads: ModelDownloads = .shared) {
        self.vocabulary = vocabulary
        self.engine = engine
        self.downloads = downloads
        self.store = store
        self.source = source ?? FolderSource.embedded(BundleStore.earName)
            ?? AssetPackSource(id: BundleStore.earName, noun: "ear")
        vocabulary.changed = { [weak self] in self?.rebuild() }
    }

    static func defaultEngine() -> any SpeechEngine {
        #if canImport(FluidAudio)
        return EarEngine.shared
        #else
        return NoEngine()
        #endif
    }

    var ready: Bool { state == .ready }

    /// What the line says while the state is `fetching`.
    var fetchWords: String {
        if let fraction { return "\(Self.downloading) (\(Int((fraction * 100).rounded()))%)" }
        return copyingNow ? Self.copying : Self.checking
    }

    /// One line for the diagnostics screen.
    var summary: String {
        switch state {
        case .cold: return "not loaded"
        case .fetching: return fetchWords
        case .loading: return progress.isEmpty ? Self.preparing : "\(Self.preparing): \(progress)"
        case .ready:
            let name = model?.name ?? "Parakeet"
            if let trouble { return "\(name) resident; vocabulary boost unavailable: \(trouble)" }
            if !spotterResident { return "\(name) resident; vocabulary boost waiting for its spotter (\(downloads.describe(Self.models)))" }
            return "\(name) resident"
        case .failed: return "failed: \(trouble ?? "unknown")"
        }
    }

    /// Makes the ear resident: Ultra from its store, made from this build's source where the store
    /// does not hold it whole, or, on a phone with Parakeet v2 on disk and no whole copy of Ultra
    /// yet, v2 at once while Ultra's copy is made beside it for the next launch. Asks for the
    /// spotter too, whose arrival joins the boost to a resident ear. Idempotent, and called on every
    /// foreground so that the ear is resident by the first press and a copy, a download or a load
    /// that failed is tried again; a press that beats the load is refused with `summary`.
    func prepare() {
        // An ear a debug launch loaded itself (`load`, never `prepare`) asks for no spotter.
        if prepared {
            askForSpotter()
            if state == .ready { loadSpotterIfDue() }
        }
        guard state == .cold || state == .failed else { return }
        prepared = true
        askForSpotter()
        trouble = nil
        if !(store.installed() != nil && store.isWhole()), downloads.present.contains(ModelManifest.parakeet),
           let v2 = try? downloads.directory(for: ModelManifest.parakeet) {
            load(acoustic: v2, model: .v2)
            copyBeside()
            return
        }
        state = .fetching
        fraction = nil
        copyingNow = false
        install { [weak self] result in
            guard let self, self.state == .fetching else { return }
            switch result {
            case .success(let home):
                self.load(acoustic: home, model: .ultra)
            case .failure(let error):
                log.error("ear: Ultra's copy was not made: \(String(describing: error))")
                self.state = .failed
                self.trouble = error.localizedDescription
                self.settled?()
            }
        }
    }

    /// The store's copy from this build's source, its progress drawn while the ear is fetching.
    private func install(_ done: @escaping @MainActor (Result<URL, Error>) -> Void) {
        let store = store, source = source
        Task {
            do {
                let home = try await store.install(from: source, progress: { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.state == .fetching, !self.copyingNow else { return }
                        self.fraction = fraction
                    }
                }, copying: {
                    Task { @MainActor [weak self] in
                        guard let self, self.state == .fetching else { return }
                        self.fraction = nil
                        self.copyingNow = true
                    }
                })
                done(.success(home))
            } catch {
                done(.failure(error))
            }
        }
    }

    /// Ultra's copy made while v2 is the ear, for the next launch to take; never loaded beside v2.
    private func copyBeside() {
        guard !copyingBeside else { return }
        copyingBeside = true
        install { [weak self] result in
            if case .failure(let error) = result {
                log.error("ear: Ultra's copy beside v2 was not made, tried again at the next launch: \(String(describing: error))")
                self?.copyingBeside = false
            } else {
                log.notice("ear: Ultra's copy is in, and the ear is Ultra from the next launch")
            }
        }
    }

    /// The spotter: asked for once, and compiled once its files are on disk and the acoustic model
    /// is resident, so the two compiles are never shared.
    private func askForSpotter() {
        downloads.start(Self.models)
        guard !spotterAsked else { return }
        spotterAsked = true
        downloads.whenPresent(Self.models) { [weak self] in
            guard let self, let ctc = try? self.downloads.directory(for: ModelManifest.ctc) else { return }
            self.spotterDirectory = ctc
            self.loadSpotterIfDue()
        }
    }

    /// The spotter's directory once its files are on disk.
    private var spotterDirectory: URL?
    /// Whether the spotter's compile has begun.
    private var spotterLoading = false

    private func loadSpotterIfDue() {
        guard state == .ready, let ctc = spotterDirectory, !spotterLoading, !spotterResident else { return }
        spotterLoading = true
        Task {
            do {
                try await engine.loadSpotter(ctc) { [weak self] line in
                    Task { @MainActor in self?.note(line) }
                }
                spotterResident = true
                rebuild()
            } catch {
                trouble = error.localizedDescription
                log.error("ear: the spotter did not load, so the vocabulary is not applied: \(String(describing: error))")
            }
            spotterLoading = false
        }
    }

    private func note(_ line: String) { log.info("ear: \(line)") }

    /// Removes v2's download once Ultra is the resident ear, so the phone keeps one acoustic model,
    /// through the store's own removal, which leaves a folder reached through a link alone.
    private func retireV2() {
        guard model == .ultra, let v2 = try? downloads.directory(for: ModelManifest.parakeet),
              FileManager.default.fileExists(atPath: v2.path) else { return }
        do {
            if try downloads.remove(ModelManifest.parakeet) {
                log.notice("ear: Parakeet v2 removed, Ultra is resident")
            } else {
                log.error("ear: Parakeet v2's folder is reached through a link, so it is left where it is")
            }
        } catch {
            log.error("ear: Parakeet v2 was not removed, tried again at the next launch: \(String(describing: error))")
        }
    }

    /// Called when a compile of the acoustic model ends, resident or failed, and when Ultra's
    /// copy fails: the voice's compile waits on it.
    var settled: (@MainActor () -> Void)?

    /// The CoreML compile of the acoustic model from `acoustic`, then the spotter's where `spotter`
    /// names one (a debug launch's folder) or the download has brought it. The ear is ready once the
    /// acoustic model is; the session is built after, through `rebuild`, whose failure is
    /// `summary`'s to report and not the ear's to fall on.
    func load(acoustic: URL, model: EarModel = .ultra, spotter: URL? = nil) {
        state = .loading
        self.model = model
        if let spotter { spotterDirectory = spotter }
        Perf.mark("ear.load.begin")
        Task {
            do {
                try await engine.load(acoustic: acoustic, model: model) { [weak self] line in
                    Task { @MainActor in self?.progress = line }
                }
                Perf.mark("ear.load.end")
                log.notice("ear: \(model.name) resident")
                state = .ready
                progress = ""
                retireV2()
                settled?()
                loadSpotterIfDue()
            } catch {
                progress = ""
                log.error("ear: \(model.name) did not load from \(acoustic.lastPathComponent): \(String(describing: error))")
                // Ultra that will not load on a phone that still has v2 hears with v2, which stays
                // until Ultra is resident; the next launch tries Ultra again.
                if model == .ultra, downloads.present.contains(ModelManifest.parakeet),
                   let v2 = try? downloads.directory(for: ModelManifest.parakeet) {
                    log.error("ear: Ultra did not load, so the ear is v2 for this launch: \(String(describing: error))")
                    load(acoustic: v2, model: .v2)
                    return
                }
                state = .failed
                trouble = error.localizedDescription
                settled?()
            }
        }
    }

    /// The spotter's session around the list as it is now: an edit landing, or the spotter's
    /// load finishing. Nothing until the acoustic model and the spotter are both resident; an edit
    /// before then is read by the rebuild the spotter's load ends in. A rebuild that fails leaves the session that was standing and
    /// says so in `summary`; one that works clears that.
    private func rebuild() {
        vocabularyVersion += 1
        let version = vocabularyVersion
        guard state == .ready, spotterResident else { return }
        let terms = vocabulary.terms
        let match = vocabulary.match
        Task {
            do {
                try await engine.rebuild(terms: terms, match: match, version: version)
                if vocabularyVersion == version { trouble = nil }
            } catch {
                if vocabularyVersion == version { trouble = error.localizedDescription }
            }
        }
    }

    /// A glance mid-utterance, for the caption: the caption's window of the audio (`CaptionWindow`),
    /// decoded bare, with when each word was heard. No rescore, because the caption is
    /// provisional by definition and the CTC pass would double the cost of something thrown away
    /// a second later.
    func glance(_ samples: [Float]) async throws -> Glimpse {
        try await engine.glimpse(samples)
    }

    /// The whole utterance, decoded and rescored on the vocabulary: what becomes the turn.
    func hear(_ samples: [Float]) async throws -> String {
        try await engine.transcribe(samples, boosted: true)
    }
}

/// The acoustic models the ear runs: Ultra, and v2 on a phone that downloaded it before Ultra's
/// copy was in.
enum EarModel: Sendable, Equatable {
    case ultra, v2

    var name: String {
        switch self {
        case .ultra: "Parakeet Ultra"
        case .v2: "Parakeet v2"
        }
    }
}

/// The engine as the ear drives it: `EarEngine` in the app, a double in the tests.
protocol SpeechEngine: Sendable {
    /// The acoustic model from disk. Throws when it cannot be loaded, which fails the ear.
    func load(acoustic: URL, model: EarModel, onProgress: @escaping @Sendable (String) -> Void) async throws
    /// The spotter from disk. Throws when it cannot be loaded, which leaves the ear ready
    /// without the vocabulary.
    func loadSpotter(_ ctc: URL, onProgress: @escaping @Sendable (String) -> Void) async throws
    /// The boosting session around `terms`, matched through `match`, or none for an empty list.
    /// Throws when the session cannot be built, which leaves the ear ready without it.
    func rebuild(terms: [String], match: NameMatch, version: Int) async throws
    func transcribe(_ samples: [Float], boosted: Bool) async throws -> String
    /// `samples` decoded bare, with each word's times.
    func glimpse(_ samples: [Float]) async throws -> Glimpse
}

extension SpeechEngine {
    /// A double's glimpse is its bare decode's text, with no word's times.
    func glimpse(_ samples: [Float]) async throws -> Glimpse {
        Glimpse(text: try await transcribe(samples, boosted: false), words: [])
    }

    /// A double with no spotter loads one by doing nothing.
    func loadSpotter(_ ctc: URL, onProgress: @escaping @Sendable (String) -> Void) async throws {}
}

/// Stands in where FluidAudio is not linked: every call fails, so the ear never becomes ready
/// and `VoiceInput` refuses every press.
struct NoEngine: SpeechEngine {
    private static let why = "FluidAudio is not linked in this build"
    func load(acoustic: URL, model: EarModel, onProgress: @escaping @Sendable (String) -> Void) async throws {
        throw EarError.unavailable(Self.why)
    }
    func rebuild(terms: [String], match: NameMatch, version: Int) async throws { throw EarError.unavailable(Self.why) }
    func transcribe(_ samples: [Float], boosted: Bool) async throws -> String { throw EarError.unavailable(Self.why) }
}

enum EarError: LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self { case .unavailable(let why): return why }
    }
}

/// A word as a decode heard it, its times in seconds from the start of the samples decoded.
struct HeardWord: Sendable, Equatable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval

    /// One of a decode's pieces (a token, as FluidAudio times it): its text with the word
    /// boundary's mark taken off, and whether it begins a word.
    struct Piece: Sendable, Equatable {
        let text: String
        let beginsWord: Bool
        let start: TimeInterval
        let end: TimeInterval
    }

    /// The words the pieces spell: each begun by a piece that begins a word (or by the first),
    /// running to the end of its last piece. A word with no letters in it is none.
    static func words(_ pieces: [Piece]) -> [HeardWord] {
        var words: [HeardWord] = []
        for piece in pieces {
            if let last = words.last, !piece.beginsWord {
                words[words.count - 1] = HeardWord(text: last.text + piece.text, start: last.start, end: piece.end)
            } else {
                words.append(HeardWord(text: piece.text, start: piece.start, end: piece.end))
            }
        }
        return words.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// A glance's decode: what it heard, and its words with their times, which are empty where the
/// engine gives none (a double), and then `text` is all there is.
struct Glimpse: Sendable, Equatable {
    let text: String
    let words: [HeardWord]
}

/// The caption of one press, glanced a window at a time. A glance decodes from `from` to the
/// audio's end and never more than `longest`, one window of the model's, so its cost and what it
/// holds are the same at a minute and a half as at ten seconds: a glance at the whole utterance
/// grows the process's footprint with the utterance on the Neural Engine and never gives it back
/// (#1067). Once the window holds `settleAt`, the words that end `context` before its end can be
/// settled: kept as heard and drawn ahead of the rest, with the window moved on past them. Where
/// it moves to is read off the audio, not the decode's times: Parakeet's times share a pause out
/// between the words either side of it and run a word's start into the pause before it, and a
/// window begun inside a word's sound hears the word again. So the cut is the middle of a pause
/// (150 ms below the level of speech), and the words before it are counted by the decode's
/// boundary inside that pause (`seam`); with no pause, nothing is settled until one comes or the
/// window is 13 s, when its quietest place has to do. What is settled is drawn as heard from then
/// on, and the turn is the release's own decode of the whole utterance, not the caption. A glance
/// held up past `settleAt`'s margin, which finds more than `longest` waiting, decodes the last
/// window, and what lies before it is missing from the caption alone. What a glance draws after
/// the settled words is its decode's text, as on main. A decode whose words' times do not spell
/// all of its text (a double's, which has none, or a head repair kept with none of its own)
/// settles nothing that glance; with no settling, the window is the last `longest` of the audio.
struct CaptionWindow: Equatable {
    /// The most a glance decodes: one window of Parakeet's, 15 s at the ear's rate.
    static let longest = 15 * Ear.rate
    /// How much the window holds before its early words are settled: 5 s short of `longest`, a
    /// margin of glances at `VoiceInput.glanceEvery` for a slow decode.
    static let settleAt = 10 * Ear.rate
    /// How long after a word the glance must have heard before the word is settled: its right
    /// context, so a word is settled only as a decode with what follows it heard it.
    static let context: TimeInterval = 4

    /// The words settled, in order.
    private(set) var settled: [String] = []
    /// The sample the window starts at.
    private(set) var from = 0

    /// The samples a glance at `count` samples of audio decodes.
    mutating func window(of count: Int) -> Range<Int> {
        if count - from > Self.longest { from = count - Self.longest }
        return from..<count
    }

    /// The caption once `window` has been heard as `glimpse`, settling what it can. `audio` is
    /// the window's samples, the ones the glance decoded.
    mutating func heard(_ glimpse: Glimpse, over window: Range<Int>, audio: [Float]) -> String {
        var live = glimpse.text
        // The words' times can be trusted to place the text only when they spell all of it: a
        // decode whose times leave part of its text out (a head repair kept with none of its
        // own) is drawn as its text, and settles nothing.
        let words = glimpse.words
        let spelled = !words.isEmpty && words.map(\.text) == glimpse.text.split(whereSeparator: \.isWhitespace).map(String.init)
        if spelled, window.count >= Self.settleAt {
            let heardFor = Double(window.count) / Double(Ear.rate)
            let ready = words.prefix { $0.end <= heardFor - Self.context }.count
            let late = window.count >= Self.longest - Self.lastResort
            if ready > 0, let seam = Self.seam(words, ready: ready, heardFor: heardFor, audio: audio, anyway: late) {
                settled += words[..<seam.words].map(\.text)
                from = window.lowerBound + seam.at
                live = words[seam.words...].map(\.text).joined(separator: " ")
            }
        }
        return (settled + [live]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The pause a seam is cut in: 150 ms of the audio below the level of speech, longer than the
    /// gap between two words said together or the closure of a stop inside one, neither of which a
    /// decode's times tell from a pause.
    static let pause = Ear.rate * 3 / 20
    /// The step the audio is read at for quiet: 10 ms.
    static let step = Ear.rate / 100
    /// How close to `longest` a window comes before it is cut at its quietest place whether or
    /// not that is a pause: a seam that may split a word is one word's slip in the caption, and a
    /// window clipped at `longest` drops everything before it from the caption.
    static let lastResort = 2 * Ear.rate

    /// Where to cut and how many words come before it. The pause is found first and the words
    /// counted after: the latest run of the audio below the level of speech
    /// (`HeadRepair.speechLevel`, over the window) that lasts `pause`, before `context` from the
    /// end, is cut at its middle, and the words settled are those before the decode's boundary
    /// nearest that middle, among the first `ready` words', when that boundary lies inside the
    /// run. A decode shares a pause out between the words either side of it, so a boundary inside
    /// the run is the pause's, and one outside it is another's. A run the window opens on is the
    /// quiet before its first word, and no seam. With no such run, nil, unless the window is out
    /// of time (`anyway`): then the quietest `pause` centred at or after the first word's
    /// boundary, so the cut never comes before the first word settled, and the boundary nearest
    /// that.
    static func seam(_ words: [HeardWord], ready: Int, heardFor: TimeInterval,
                     audio: [Float], anyway: Bool = false) -> (words: Int, at: Int)? {
        let rate = Double(Ear.rate)
        let limit = min(audio.count, Int((heardFor - context) * rate))
        let boundaries = (1...ready).map { settling in
            (words: settling, at: settling < words.count
                ? (words[settling - 1].end + words[settling].start) / 2 : words[settling - 1].end)
        }
        func nearest(_ at: TimeInterval) -> (words: Int, at: TimeInterval) {
            boundaries.min { abs($0.at - at) < abs($1.at - at) }!
        }
        let gate = HeadRepair.speechLevel(audio)
        var runs: [Range<Int>] = []
        var at = 0, quietFrom: Int?
        while at + step <= limit {
            let quiet = HeadRepair.rms(audio[at..<(at + step)]) < gate
            if quiet, quietFrom == nil { quietFrom = at }
            if !quiet, let from = quietFrom { runs.append(from..<at); quietFrom = nil }
            at += step
        }
        if let from = quietFrom { runs.append(from..<at) }
        for run in runs.reversed() where run.count >= pause && run.lowerBound > 0 {
            let middle = Double(run.lowerBound + run.upperBound) / 2 / rate
            let boundary = nearest(middle)
            if boundary.at * rate >= Double(run.lowerBound), boundary.at * rate <= Double(run.upperBound) {
                return (boundary.words, (run.lowerBound + run.upperBound) / 2)
            }
        }
        guard anyway else { return nil }
        var quietest: (at: Int, level: Float)?
        at = max(0, Int(boundaries[0].at * rate) - pause / 2)
        while at + pause <= limit {
            let level = HeadRepair.rms(audio[at..<(at + pause)])
            if quietest == nil || level < quietest!.level { quietest = (at + pause / 2, level) }
            at += step
        }
        guard let quietest else { return nil }
        return (nearest(Double(quietest.at) / rate).words, quietest.at)
    }
}

/// The microphone's samples, converted to the ear's format and accumulated under a lock rather
/// than hopped to the main actor: a buffer in flight when the thumb lifts must land here, not
/// after the samples were taken, or the last word of every utterance is clipped.
final class SampleSink: @unchecked Sendable {
    /// The ear's format: mono float at `Ear.rate`.
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Ear.rate),
                               channels: 1, interleaved: false)!
    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?

    /// Takes a buffer in the input's own format and keeps it at the ear's rate. The converter
    /// is built for the first buffer's format and rebuilt if a later one differs.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            if converter == nil || converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: format)
            }
            guard let converter else { return }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var fed = false
            converter.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            let frames = Int(out.frameLength)
            guard frames > 0, let channel = out.floatChannelData else { return }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: frames))
        }
    }

    /// Everything so far, for a caption glance; the session keeps recording.
    func peek() -> [Float] { lock.withLock { copy(samples[...]) } }

    #if DEBUG
    /// How many samples the sink has copied out, for the suite: the tail's bound is a count.
    private(set) var copied = 0
    #endif

    private func copy(_ slice: ArraySlice<Float>) -> [Float] {
        #if DEBUG
        copied += slice.count
        #endif
        return Array(slice)
    }

    /// What has arrived from sample `start` on, and where the stream now ends: what the
    /// voice detector is fed, without copying the utterance from its start each time.
    func peek(from start: Int) -> (samples: [Float], end: Int) {
        lock.withLock {
            let from = min(max(start, 0), samples.count)
            return (copy(samples[from...]), samples.count)
        }
    }

    /// The last `count` samples, or everything when fewer have arrived: what the turn's judge is
    /// asked about. Only the tail is copied, so asking five times a second costs eight seconds of
    /// samples each time however long the utterance has run.
    func tail(_ count: Int) -> [Float] {
        lock.withLock { copy(samples.suffix(max(count, 0))) }
    }

    /// Everything so far, emptied: the utterance.
    func take() -> [Float] {
        lock.withLock {
            let out = samples
            samples = []
            return out
        }
    }

    func reset() {
        lock.withLock {
            samples = []
            converter = nil
        }
    }
}

/// Speech the decode passed over at the utterance's start. Parakeet v3's family (Ultra among it)
/// has cuts of audio on which the joint predicts blank through whole phrases and only begins
/// emitting after a pause, so a decode of a whole utterance can come back as its last phrase
/// alone (#982: "Purple elephants juggle seven." for most of the fixture's phrase, the whole of it
/// and a third begun). FluidAudio 0.18.5 retries a decode that comes back with no words at all
/// (its #909, on a single window too) and, on audio past one 15 s window, probes a word-less span
/// before the first word (its seam-gap repair); a decode under one window that keeps its last
/// phrase and drops the rest passes through both. So every decode of the ear's checks its own
/// head: the span from the start to the first word is decoded on its own when it is at least
/// `minimumSeconds` long (Topo's choice: FluidAudio's seam-gap repair starts at half a second)
/// and holds `speechSeconds` of 80 ms frames above the speech level that repair uses, and what
/// comes back is put in front when its median token confidence clears `confidence`, the bar that
/// repair splices at. Unlike that repair the splice drops no word that echoes the decode's
/// first, since the head ends where the decode's first word begins. A person who presses and
/// waits before speaking has a silent head, which the energy gate keeps from a second decode.
enum HeadRepair {
    static let sampleRate = Ear.rate
    /// An encoder frame: the unit FluidAudio's speech gate counts in.
    static let frame = 1_280
    /// The shortest head decoded again: Topo's choice, a second.
    static let minimumSeconds = 1.0
    /// FluidAudio's seam-gap repair: speech it looks for in a gap before probing it.
    static let speechSeconds = 0.5
    /// FluidAudio's seam-gap repair: the median confidence a probe's tokens are spliced at.
    static let confidence: Float = 0.7
    /// FluidAudio's seam-gap repair's adaptive speech level: 0.3 of the 75th percentile of the
    /// non-silent frames' RMS, between −66 and −42 dBFS.
    static let floor: Float = 0.0005
    static let ceiling: Float = 0.008

    /// The sample the head ends at, when it is to be decoded on its own: the first word's start,
    /// late enough and with speech before it. Nil for a decode with no words (FluidAudio's own
    /// retry has had that), an early first word, or a head with no speech in it.
    static func cut(_ samples: [Float], firstWordAt start: TimeInterval?) -> Int? {
        guard let start, start >= minimumSeconds else { return nil }
        let end = min(samples.count, Int(start * Double(sampleRate)) / frame * frame)
        guard end >= Int(minimumSeconds * Double(sampleRate)) else { return nil }
        let level = speechLevel(samples)
        var voiced = 0
        var at = 0
        while at + frame <= end {
            if rms(samples[at..<(at + frame)]) > level { voiced += 1 }
            at += frame
        }
        return Double(voiced * frame) / Double(sampleRate) >= speechSeconds ? end : nil
    }

    /// Whether a head's decode is speech rather than what noise makes the model say.
    static func credible(_ confidences: [Float]) -> Bool {
        guard !confidences.isEmpty else { return false }
        let sorted = confidences.sorted(), middle = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        return median >= confidence
    }

    /// The level above which a frame counts as speech, scaled to the utterance's own loudness.
    static func speechLevel(_ samples: [Float]) -> Float {
        var levels: [Float] = []
        var at = 0
        while at + frame <= samples.count {
            let level = rms(samples[at..<(at + frame)])
            if level > 0 { levels.append(level) }
            at += frame
        }
        guard !levels.isEmpty else { return ceiling }
        levels.sort()
        let reference = levels[min(levels.count - 1, Int(Double(levels.count) * 0.75))]
        return min(ceiling, max(floor, reference * 0.3))
    }

    /// The root mean square of `slice`: its level.
    static func rms(_ slice: ArraySlice<Float>) -> Float {
        var sum: Float = 0
        for sample in slice { sum += sample * sample }
        return (sum / Float(slice.count)).squareRoot()
    }
}

#if canImport(FluidAudio)
/// Parakeet's per-token timings, which the rescore step lines the spotter's evidence up
/// against. Named here so a `Boost` outside this file needs no FluidAudio of its own.
typealias EarTimings = [TokenTiming]

/// The rescore step as the engine calls it: FluidAudio's session in the app, a stub in tests.
protocol Boost: Sendable {
    /// The text with the vocabulary's replacements applied, or nil where none were.
    func rescored(_ text: String, timings: EarTimings, samples: [Float]) async -> String?
}

extension VocabularyBoostingSession: Boost {
    func rescored(_ text: String, timings: EarTimings, samples: [Float]) async -> String? {
        await rescore(text: text, tokenTimings: timings, audioSamples: samples)?.text
    }
}

/// Everything FluidAudio, one instance for the process — Parakeet v2 and the CTC spotter measured
/// about 120 MB resident together; Ultra's footprint on the phone is the dev build's to measure —
/// and an actor because `transcribe` is a synchronous CoreML forward pass.
actor EarEngine: SpeechEngine {
    static let shared = EarEngine()

    /// The FluidAudio version each acoustic model loads as, named because `AsrModels` defaults
    /// to v3.
    static func version(_ model: EarModel) -> AsrModelVersion {
        switch model {
        case .ultra: .ultra
        case .v2: .v2
        }
    }

    /// The session around a list and its gate: FluidAudio's, over the resident spotter, or nil
    /// for a list with nothing in it the spotter could look for.
    typealias Builder = @Sendable ([String], NameMatch) async throws -> (any Boost)?

    private var asr: AsrManager?
    private var boost: (any Boost)?
    /// Set by `load` over the spotter's models and tokenizer, which stay resident in it so an
    /// edited list is a rebuilt context, not a second trip through the CoreML loads.
    private var builder: Builder?
    /// The version of the list the session holds; an older one arriving late is dropped.
    private var applied = 0

    /// The tests hand in a builder over no models; the app's instance gets its own from `load`.
    init(builder: Builder? = nil) {
        self.builder = builder
    }

    /// Whether a session stands: a rescored `transcribe` differs from a bare one only then.
    var boosted: Bool { boost != nil }

    /// The acoustic model from disk. `acoustic` is the model's folder, named as FluidAudio's
    /// loader expects (`parakeet-ultra`, the store's; `parakeet-tdt-0.6b-v2`, the
    /// manifest's), since it appends that name to the parent it is given.
    func load(acoustic: URL, model: EarModel, onProgress: @escaping @Sendable (String) -> Void) async throws {
        if asr != nil { return }
        // Every file is the store's or the manifest's and verified; a load that fails is
        // reported, and never answered by FluidAudio deleting the directory and fetching afresh
        // over a session of its own.
        ModelHub.offlineMode = true
        let models = try await AsrModels.load(from: acoustic, version: Self.version(model)) { p in
            if case .compiling(let name) = p.phase { onProgress("\(model.name): compiling \(name)") }
        }
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        asr = manager
    }

    /// The spotter from disk: `ctc` is its directory, which is also where FluidAudio's boosting
    /// session reads the tokenizer from (`ModelStore.homes`). The list is `rebuild`'s.
    func loadSpotter(_ ctc: URL, onProgress: @escaping @Sendable (String) -> Void) async throws {
        if builder != nil { return }
        ModelHub.offlineMode = true
        onProgress("compiling the CTC spotter")
        let ctcModels = try await CtcModels.loadDirect(from: ctc, variant: .ctc110m)
        let tokenizer = try await CtcTokenizer.load(from: ctc)
        builder = { terms, match in
            let vterms = terms.compactMap { term -> CustomVocabularyTerm? in
                let ids = tokenizer.encode(term)
                guard !ids.isEmpty else { return nil }
                return CustomVocabularyTerm(text: term, aliases: nil, ctcTokenIds: ids)
            }
            guard !vterms.isEmpty else { return nil }
            let context = CustomVocabularyContext(terms: vterms, minSimilarity: Float(match.similarity),
                                                  minTermLength: Ear.minTermLength)
            // The bar is handed to the session too: the session takes the stricter of its own and
            // a size default (0.55 past 10 terms, 0.60 past 100), so without it a lower bar the
            // person chose would not be the one applied.
            return try await VocabularyBoostingSession(
                vocabulary: context, ctcModels: ctcModels,
                config: .init(confidentWordBiasGate: match.keepsHeard),
                thresholds: .init(minSimilarity: Float(match.similarity)))
        }
    }

    /// The session around a fresh list or gate. Cheap against the loads above: tokenisation and
    /// a new context. Nothing until the spotter is resident, and a list older than the one applied
    /// is dropped, so two edits in flight end on the later one. An empty list is no session at
    /// all, so removing the last term removes the boost: a rescorer over nothing is pure cost.
    func rebuild(terms: [String], match: NameMatch, version: Int) async throws {
        guard let builder, version > applied else { return }
        let session: (any Boost)?
        if terms.isEmpty {
            session = nil
        } else {
            session = try await builder(terms, match)
        }
        guard version > applied else { return }
        applied = version
        boost = session
    }

    /// One utterance. A fresh decoder state per call: every session, and every caption glance,
    /// is its own utterance, and LSTM state carried across them would let one borrow context
    /// no real utterance gets. A head the decode passed over is decoded again on its own
    /// (`HeadRepair`) before the rescore, which is handed both decodes' timings.
    func transcribe(_ samples: [Float], boosted: Bool) async throws -> String {
        try await decoded(samples, boosted: boosted).text
    }

    /// The bare decode with its words' times, from FluidAudio's token timings grouped into words
    /// by its own word-boundary rule (`isWordBoundary`).
    func glimpse(_ samples: [Float]) async throws -> Glimpse {
        let (text, timings) = try await decoded(samples, boosted: false)
        let pieces = timings.map {
            HeardWord.Piece(text: stripWordBoundaryPrefix($0.token), beginsWord: isWordBoundary($0.token),
                            start: $0.startTime, end: $0.endTime)
        }
        return Glimpse(text: text, words: HeardWord.words(pieces))
    }

    private func decoded(_ samples: [Float], boosted: Bool) async throws -> (text: String, timings: [TokenTiming]) {
        guard let asr else { throw EarError.unavailable("Parakeet is not loaded") }
        let layers = await asr.decoderLayerCount
        func decode(_ audio: [Float]) async throws -> ASRResult {
            var state = TdtDecoderState.make(decoderLayers: layers)
            return try await asr.transcribe(audio, decoderState: &state)
        }
        let result = try await decode(samples)
        var text = result.text
        var timings = result.tokenTimings ?? []
        // The head the decode passed over, decoded on its own and put back in front (`HeadRepair`).
        // It starts at sample zero, so its timings share the utterance's origin. A head decode
        // that fails costs the repair alone: the decode already made is the answer.
        if let cut = HeadRepair.cut(samples, firstWordAt: timings.first?.startTime) {
            let began = ContinuousClock.now
            do {
                let head = try await decode(Array(samples[..<cut]))
                let headTimings = head.tokenTimings ?? []
                let kept = HeadRepair.credible(headTimings.map(\.confidence))
                if kept {
                    text = head.text + " " + text
                    timings = headTimings + timings
                }
                let took = ContinuousClock.now - began
                let ms = Int(took.components.seconds) * 1_000 + Int(took.components.attoseconds / 1_000_000_000_000_000)
                log.info("ear: head of \(String(format: "%.2f", Double(cut) / Double(Ear.rate))) s decoded again, \(kept ? "kept" : "dropped"), \(ms) ms")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.error("ear: head of \(String(format: "%.2f", Double(cut) / Double(Ear.rate))) s not decoded again: \(String(describing: type(of: error)))")
            }
        }
        if boosted, let boost {
            if let rescored = await boost.rescored(text, timings: timings, samples: samples) {
                text = rescored
            }
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), timings)
    }
}
#endif
#endif
