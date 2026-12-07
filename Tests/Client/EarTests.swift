import XCTest

@testable import Topo

/// The ear's engine as a double: records the lists it is handed, and fails to build a session
/// when told to, the way FluidAudio's does when its tokenizer is not where it expects.
private actor FakeEngine: SpeechEngine {
    var rebuilds: [[String]] = []
    var matches: [NameMatch] = []
    var refuseSessions = false

    func refuse() { refuseSessions = true }

    func load(acoustic: URL, model: EarModel, onProgress: @escaping @Sendable (String) -> Void) async throws {
        onProgress("loaded")
    }

    func rebuild(terms: [String], match: NameMatch, version: Int) async throws {
        rebuilds.append(terms)
        matches.append(match)
        if refuseSessions { throw EarError.unavailable("tokenizer.json not found") }
    }

    func transcribe(_ samples: [Float], boosted: Bool) async throws -> String { "heard" }
}

private struct StubBoost: Boost {
    func rescored(_ text: String, timings: EarTimings, samples: [Float]) async -> String? { nil }
}

@MainActor
final class EarTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "topo.tests.\(UUID().uuidString)")!
    }

    /// The ear's work is on tasks of its own; a test waits for the state it expects.
    private func settle(until condition: @escaping @MainActor () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let settled = await condition()
        XCTAssertTrue(settled)
    }

    // MARK: EarEngine

    func testAnEmptyVocabularyBuildsNoSession() async throws {
        let asked = Counter()
        let engine = EarEngine(builder: { _, _ in asked.bump(); return StubBoost() })
        try await engine.rebuild(terms: [], match: .standard, version: 1)
        let boosted = await engine.boosted
        XCTAssertFalse(boosted)
        XCTAssertEqual(asked.count, 0, "no session is built over nothing")
    }

    func testATermAddedLaterBuildsOneAndRemovingItClearsIt() async throws {
        let engine = EarEngine(builder: { _, _ in StubBoost() })
        try await engine.rebuild(terms: [], match: .standard, version: 1)
        try await engine.rebuild(terms: ["Daphne"], match: .standard, version: 2)
        var boosted = await engine.boosted
        XCTAssertTrue(boosted)
        try await engine.rebuild(terms: [], match: .standard, version: 3)
        boosted = await engine.boosted
        XCTAssertFalse(boosted, "removing the last term removes the boost")
    }

    func testASessionThatCannotBeBuiltLeavesTheOneStanding() async throws {
        let fail = Counter()
        let engine = EarEngine(builder: { terms, _ in
            if terms.contains("broken") { fail.bump(); throw EarError.unavailable("tokenizer.json not found") }
            return StubBoost()
        })
        try await engine.rebuild(terms: ["Daphne"], match: .standard, version: 1)
        do {
            try await engine.rebuild(terms: ["Daphne", "broken"], match: .standard, version: 2)
            XCTFail("the failure is reported")
        } catch {}
        let boosted = await engine.boosted
        XCTAssertTrue(boosted)
        XCTAssertEqual(fail.count, 1)
    }

    func testTheSessionIsBuiltThroughTheGateItIsHanded() async throws {
        let handed = Handed()
        let engine = EarEngine(builder: { _, match in handed.keep(match); return StubBoost() })
        let loose = NameMatch(similarity: 0.55, keepsHeard: false)
        try await engine.rebuild(terms: ["Daphne"], match: loose, version: 1)
        try await engine.rebuild(terms: ["Daphne"], match: .standard, version: 2)
        XCTAssertEqual(handed.all, [loose, .standard])
    }

    // MARK: Ear

    func testMovingTheGateRebuildsOverTheSameList() async {
        let engine = FakeEngine()
        let vocabulary = Vocabulary(defaults: makeDefaults())
        vocabulary.add("Daphne")
        let ear = Ear(vocabulary: vocabulary, engine: engine)
        ear.load(acoustic: URL(fileURLWithPath: "/parakeet"), spotter: URL(fileURLWithPath: "/ctc"))
        await settle { ear.state == .ready && ear.spotterResident }
        await settle { await engine.rebuilds.count == 1 }
        vocabulary.setSimilarity(0.8)
        await settle { await engine.rebuilds.count == 2 }
        vocabulary.setKeepsHeard(false)
        await settle { await engine.rebuilds.count == 3 }
        let rebuilds = await engine.rebuilds
        let matches = await engine.matches
        XCTAssertEqual(rebuilds, [["Daphne"], ["Daphne"], ["Daphne"]])
        XCTAssertEqual(matches, [.standard, NameMatch(similarity: 0.8, keepsHeard: true),
                                 NameMatch(similarity: 0.8, keepsHeard: false)])
    }

    /// `topo voice` writes the defaults from the tool service's task, never through the store.
    func testAGateWrittenStraightToTheDefaultsRebuildsToo() async {
        let engine = FakeEngine()
        let defaults = makeDefaults()
        let vocabulary = Vocabulary(defaults: defaults)
        vocabulary.add("Daphne")
        let ear = Ear(vocabulary: vocabulary, engine: engine)
        ear.load(acoustic: URL(fileURLWithPath: "/parakeet"), spotter: URL(fileURLWithPath: "/ctc"))
        await settle { ear.state == .ready && ear.spotterResident }
        await settle { await engine.rebuilds.count == 1 }
        // UserDefaults is thread-safe; the test hands the one instance the ear watches to another task.
        nonisolated(unsafe) let written = defaults
        await Task.detached { written.set(0.75, forKey: NameMatch.similarityKey) }.value
        await settle { await engine.rebuilds.count == 2 }
        let matches = await engine.matches
        XCTAssertEqual(matches.last, NameMatch(similarity: 0.75, keepsHeard: true))
    }

    func testTheEarIsReadyWithoutAVocabularyAndTheSpotterIsToldSo() async {
        let engine = FakeEngine()
        let ear = Ear(vocabulary: Vocabulary(defaults: makeDefaults()), engine: engine)
        ear.load(acoustic: URL(fileURLWithPath: "/parakeet"), spotter: URL(fileURLWithPath: "/ctc"))
        await settle { ear.state == .ready }
        // `.ready` lands before the rebuild it starts has reached the engine, and `trouble` is nil
        // before either, so the wait is for the rebuild itself.
        await settle { await !engine.rebuilds.isEmpty }
        XCTAssertNil(ear.trouble)
        XCTAssertEqual(ear.summary, "Parakeet Ultra resident")
        let rebuilds = await engine.rebuilds
        XCTAssertEqual(rebuilds, [[]], "the load ends in one rebuild over the list as it is")
    }

    func testAnEditRebuildsOverTheNewListOnceTheEarIsReady() async {
        let engine = FakeEngine()
        let vocabulary = Vocabulary(defaults: makeDefaults())
        let ear = Ear(vocabulary: vocabulary, engine: engine)
        vocabulary.add("early")
        ear.load(acoustic: URL(fileURLWithPath: "/parakeet"), spotter: URL(fileURLWithPath: "/ctc"))
        await settle { ear.state == .ready && ear.spotterResident }
        await settle { await engine.rebuilds.count == 1 }
        vocabulary.add("Daphne")
        await settle { await engine.rebuilds.count == 2 }
        let rebuilds = await engine.rebuilds
        XCTAssertEqual(rebuilds, [["early"], ["early", "Daphne"]])
    }

    func testASessionThatThrowsLeavesTheEarUsable() async throws {
        let engine = FakeEngine()
        await engine.refuse()
        let vocabulary = Vocabulary(defaults: makeDefaults())
        vocabulary.add("Daphne")
        let ear = Ear(vocabulary: vocabulary, engine: engine)
        ear.load(acoustic: URL(fileURLWithPath: "/parakeet"), spotter: URL(fileURLWithPath: "/ctc"))
        await settle { ear.state == .ready && ear.trouble != nil }
        XCTAssertTrue(ear.ready)
        XCTAssertEqual(ear.summary, "Parakeet Ultra resident; vocabulary boost unavailable: tokenizer.json not found")
        let heard = try await ear.hear([0, 0, 0])
        XCTAssertEqual(heard, "heard")
    }

    // MARK: ModelStore

    func testTheSpotterIsRehomedRatherThanFetchedAgain() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("topo-rehome-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Models")
        let home = base.appendingPathComponent("FluidAudio/Models/parakeet-ctc-110m-coreml")
        let old = root.appendingPathComponent(ModelManifest.ctc)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: old.appendingPathComponent(".verified.json"))

        let store = ModelStore(root: root, homes: [ModelManifest.ctc: home])
        store.rehome()

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".verified.json").path))
        let model = ModelManifest.Model(id: ModelManifest.ctc, repo: "x/y", revision: "", files: [])
        XCTAssertEqual(store.directory(for: model), home)
    }

    /// The detector is kept where `VadManager` reads it, `<support>/Models/silero-vad`, not under
    /// its manifest id; one fetched under the id before this home is moved there, not fetched again.
    func testTheDetectorIsHomedWhereFluidAudioReadsIt() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("topo-vad-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let root = support.appendingPathComponent("Models")
        let home = ModelStore.vadHome(under: support)
        XCTAssertEqual(home.standardizedFileURL.path, root.appendingPathComponent("silero-vad").standardizedFileURL.path)
        let old = root.appendingPathComponent(ModelManifest.vad)
        let bundle = "silero-vad-unified-256ms-v6.2.1.mlmodelc"
        try FileManager.default.createDirectory(at: old.appendingPathComponent(bundle), withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: old.appendingPathComponent("\(bundle)/coremldata.bin"))

        let store = ModelStore(root: root, homes: [ModelManifest.vad: home])
        store.rehome()

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("\(bundle)/coremldata.bin").path))
        // What the loader is handed, two above the store's directory, is the base it appends
        // `Models/silero-vad` to.
        let model = ModelManifest.Model(id: ModelManifest.vad, repo: "x/y", revision: "", files: [])
        let base = store.directory(for: model).deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(base.standardizedFileURL.path, support.standardizedFileURL.path)
    }
}

/// The gates a `@Sendable` builder was handed, in order.
private final class Handed: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [NameMatch] = []
    var all: [NameMatch] { lock.withLock { kept } }
    func keep(_ match: NameMatch) { lock.withLock { kept.append(match) } }
}

/// A count a `@Sendable` closure can bump.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}
