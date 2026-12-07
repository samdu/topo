import XCTest

@testable import Topo

@MainActor
final class VocabularyTests: XCTestCase {
    /// Defaults of its own per test, so nothing here reaches the real ones or another test.
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "topo.tests.\(UUID().uuidString)")!
    }

    func testTheListIsEmptyUntilSomeoneAddsToIt() {
        XCTAssertEqual(Vocabulary(defaults: makeDefaults()).terms, [])
    }

    func testTheListRoundTripsThroughTheDefaults() {
        let defaults = makeDefaults()
        let store = Vocabulary(defaults: defaults)
        XCTAssertTrue(store.add("Daphne"))
        XCTAssertTrue(store.add("  Helen "))
        XCTAssertEqual(store.terms, ["Daphne", "Helen"])

        XCTAssertEqual(Vocabulary(defaults: defaults).terms, ["Daphne", "Helen"])
    }

    func testRemovingIsSavedToo() {
        let defaults = makeDefaults()
        let store = Vocabulary(defaults: defaults)
        store.add("Daphne")
        store.add("Helen")
        store.remove(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(store.terms, ["Helen"])
        XCTAssertEqual(Vocabulary(defaults: defaults).terms, ["Helen"])
    }

    func testAWordTheRescorerWouldIgnoreOrAlreadyHasIsRefused() {
        let store = Vocabulary(defaults: makeDefaults())
        XCTAssertFalse(store.add("ab"))
        XCTAssertFalse(store.add("   "))
        XCTAssertTrue(store.add("Ceph"))
        XCTAssertFalse(store.add("ceph"))
        XCTAssertEqual(store.terms, ["Ceph"])
    }

    func testEveryEditTellsTheEar() {
        let store = Vocabulary(defaults: makeDefaults())
        var told = 0
        store.changed = { told += 1 }
        store.add("Daphne")
        store.add("ab")
        store.remove(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(told, 2)
    }

    // MARK: The gate

    func testAPhoneNeverAskedMatchesThroughTheStandardGate() {
        let match = Vocabulary(defaults: makeDefaults()).match
        XCTAssertEqual(match, NameMatch(similarity: 0.65, keepsHeard: true))
    }

    func testTheGateRoundTripsThroughTheDefaults() {
        let defaults = makeDefaults()
        let store = Vocabulary(defaults: defaults)
        store.setSimilarity(0.7)
        store.setKeepsHeard(false)
        XCTAssertEqual(Vocabulary(defaults: defaults).match, NameMatch(similarity: 0.7, keepsHeard: false))
    }

    func testABarTheRescorerWouldNotTakeIsRefused() {
        let store = Vocabulary(defaults: makeDefaults())
        var told = 0
        store.changed = { told += 1 }
        for value in [0.49, 0.496, 0.904, 0.91, .nan, .infinity, -1] { store.setSimilarity(value) }
        XCTAssertEqual(store.match, .standard)
        XCTAssertEqual(told, 0)
    }

    func testEveryMoveOfTheGateTellsTheEarOnce() {
        let store = Vocabulary(defaults: makeDefaults())
        var told = 0
        store.changed = { told += 1 }
        store.setSimilarity(0.8)
        store.setSimilarity(0.8)
        store.setKeepsHeard(false)
        store.setKeepsHeard(false)
        XCTAssertEqual(told, 2, "a value already held moves nothing")
    }

    func testAnotherKeysWriteTellsTheEarNothing() async {
        let defaults = makeDefaults()
        let store = Vocabulary(defaults: defaults)
        var told = 0
        store.changed = { told += 1 }
        defaults.set(true, forKey: "somethingElse")
        await Task.yield()
        XCTAssertEqual(told, 0)
    }

    /// A slider's sums land between hundredths; what is kept is the hundredth it reads as.
    func testABarIsKeptToTheHundredth() {
        XCTAssertEqual(NameMatch.judged(0.7000000001), 0.7)
        XCTAssertEqual(NameMatch.judged(0.5), 0.5)
        XCTAssertEqual(NameMatch.judged(0.9), 0.9)
        XCTAssertNil(NameMatch.judged(nil))
    }

    /// Something kept there that is no bar reads as the standard one.
    func testAKeptValueThatIsNoBarReadsAsTheStandard() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: NameMatch.similarityKey)
        XCTAssertEqual(NameMatch.read(defaults).similarity, 0.65)
        defaults.set(0.2, forKey: NameMatch.similarityKey)
        XCTAssertEqual(NameMatch.read(defaults).similarity, 0.65)
        defaults.set("high", forKey: NameMatch.similarityKey)
        XCTAssertEqual(NameMatch.read(defaults).similarity, 0.65)
    }
}
