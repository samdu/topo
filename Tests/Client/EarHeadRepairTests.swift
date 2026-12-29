import AVFoundation
import XCTest
@testable import Topo

/// The fixture's phrase, once.
private func fixture() throws -> [Float] {
    let wav = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/purple-elephants.wav")
    let file = try AVAudioFile(forReading: wav)
    XCTAssertEqual(file.processingFormat.sampleRate, Double(Ear.rate))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

/// `length` samples of the phrase looped end to end, from `start` samples in.
private func looped(_ phrase: [Float], start: Int, length: Int) -> [Float] {
    var loop: [Float] = []
    while loop.count < start + length { loop += phrase }
    return Array(loop[start..<(start + length)])
}

private func words(_ text: String) -> [String] {
    text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
}

/// When a head is decoded again: the gates, on the fixture, with no model.
final class HeadRepairTests: XCTestCase {
    func testAHeadWithSpeechBeforeALateFirstWordIsDecodedAgain() throws {
        let phrase = try fixture()
        let samples = phrase + phrase + phrase
        // The first word put at the third phrase, as the decode in #982 put it.
        let cut = try XCTUnwrap(HeadRepair.cut(samples, firstWordAt: Double(2 * phrase.count) / Double(Ear.rate)))
        XCTAssertEqual(cut % HeadRepair.frame, 0, "the head does not end on an encoder frame")
        XCTAssertLessThanOrEqual(cut, 2 * phrase.count)
        XCTAssertGreaterThan(cut, 2 * phrase.count - HeadRepair.frame)
    }

    func testASilentHeadIsNotDecodedAgain() throws {
        // A press, a wait, then the phrase: the first word is late and nothing was passed over.
        let samples = [Float](repeating: 0, count: 2 * Ear.rate) + (try fixture())
        XCTAssertNil(HeadRepair.cut(samples, firstWordAt: 2.2))
        // Room noise at -60 dBFS under the wait is not speech either.
        let hiss = (0..<(2 * Ear.rate)).map { _ in Float.random(in: -0.0017...0.0017) }
        XCTAssertNil(HeadRepair.cut(hiss + (try fixture()), firstWordAt: 2.2))
    }

    func testAnEarlyFirstWordOrNoneIsLeftAlone() throws {
        let samples = try fixture() + (try fixture())
        XCTAssertNil(HeadRepair.cut(samples, firstWordAt: 0.9), "a first word under a second has no head to decode")
        XCTAssertNil(HeadRepair.cut(samples, firstWordAt: nil), "a decode with no words is FluidAudio's own retry's")
    }

    func testAHeadIsKeptOnlyWhenItsMedianConfidenceClearsTheBar() {
        XCTAssertTrue(HeadRepair.credible([0.9, 0.38, 0.95, 0.8, 0.92]), "one weak function word does not cost the head")
        XCTAssertFalse(HeadRepair.credible([0.3, 0.5, 0.75]), "what noise makes the model say is dropped")
        XCTAssertFalse(HeadRepair.credible([0.4, 0.8]), "an even count's median is the mean of its middle two")
        XCTAssertTrue(HeadRepair.credible([0.6, 0.8]))
        XCTAssertFalse(HeadRepair.credible([]))
    }
}

/// The real Parakeet Ultra on the cuts the offline sweep found it drops a head on (#982): the
/// fixture looped end to end, 107012 samples (the failing run's utterance) from 15360 or 15680
/// samples in, the last 1.9 s of one phrase, the whole of the next and 1.9 s of a third, where a
/// bare decode answers "Purple elephants juggle seven.", the third alone. The head, decoded
/// again, comes before it. The model is the one `scripts/fetch-ear-models.sh` verified into the
/// directory `TOPO_UNIT_EAR_MODELS` names, on the full lane; the fast lane leaves the class out by
/// name, and without the directory it fails rather than skips.
final class HeadRepairRealTests: XCTestCase {
    func testUltraHearsEveryPhraseOnTheCutsItDroppedTheHeadOn() async throws {
        let models = try XCTUnwrap(ProcessInfo.processInfo.environment["TOPO_UNIT_EAR_MODELS"].flatMap { $0.isEmpty ? nil : $0 },
                                   "Parakeet Ultra in TEST_RUNNER_TOPO_UNIT_EAR_MODELS")
        let engine = EarEngine()
        try await engine.load(acoustic: URL(fileURLWithPath: models).appendingPathComponent("parakeet-ultra", isDirectory: true),
                              model: .ultra, onProgress: { _ in })
        let phrase = try fixture()
        for start in [15360, 15680] {
            let heard = try await engine.transcribe(looped(phrase, start: start, length: 107_012), boosted: false)
            print("head repair: from \(start), heard \"\(heard)\"")
            let said = words(heard)
            // The last of one phrase, the whole of the next and the third begun, each word once: a
            // dropped head, a head put after, or a word doubled at the seam all differ from this.
            XCTAssertEqual(said, ["elephants", "juggle", "seven", "lanterns",
                                  "purple", "elephants", "juggle", "seven", "lanterns",
                                  "purple", "elephants", "juggle", "seven"],
                           "from \(start), heard \"\(heard)\"")
        }
    }
}
