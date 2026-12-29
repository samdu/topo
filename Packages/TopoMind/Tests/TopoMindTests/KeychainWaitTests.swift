import Foundation
import Testing
@testable import TopoMind

/// A keychain read that blocks until let go, as `SecItemCopyMatching` does on the approval prompt
/// for an item another identity wrote, and counts how often it was asked.
final class BlockedKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var asked = 0
    private var answers: [Result<String, any Error>]

    init(answers: [Result<String, any Error>]) { self.answers = answers }

    var reads: Int { lock.withLock { asked } }

    func read() throws -> String {
        let answer = lock.withLock { () -> Result<String, any Error> in
            asked += 1
            return answers.isEmpty ? .success("mac-late") : answers.removeFirst()
        }
        // Bounded, so a read put back on the main actor fails the suite rather than hanging it.
        guard gate.wait(timeout: .now() + 5) == .success else { throw StillBlocked() }
        return try answer.get()
    }

    /// The person answers the prompt: every read standing, and the next, goes on.
    func letGo(_ count: Int = 1) { for _ in 0..<count { gate.signal() } }
}

struct StillBlocked: Error {}

struct Refused: Error, CustomStringConvertible {
    var description: String { "refused (-25293)" }
}

@MainActor
@Suite struct KeychainWaitTests {
    @Test func aReadBlockedOnThePromptLeavesTheMainActorFreeAndTheMenuSaysWhatItWaitsOn() async throws {
        let keychain = BlockedKeychain(answers: [.success("mac-1")])
        defer { keychain.letGo(4) }
        let wait = KeychainWait(read: keychain.read)
        let began = ContinuousClock.now
        wait.begin()
        // begin() came back on the main actor with the read still blocked.
        #expect(ContinuousClock.now - began < .seconds(1))
        #expect(wait.state == .reading)
        #expect(wait.line == "Waiting on the keychain. Allow Topo Hub at this Mac's screen.")
        // The main actor runs other work while the read stands: the menu draws.
        try await Task.sleep(for: .milliseconds(200))
        #expect(wait.state == .reading)
        #expect(keychain.reads == 1)
    }

    @Test func everyCallerWhileTheReadStandsAwaitsThatOneRead() async throws {
        let keychain = BlockedKeychain(answers: [.success("mac-1")])
        let wait = KeychainWait(read: keychain.read)
        wait.begin()
        async let first = wait.value()
        async let second = wait.value()
        try await Task.sleep(for: .milliseconds(200))
        #expect(keychain.reads == 1)
        keychain.letGo()
        #expect(try await first == "mac-1")
        #expect(try await second == "mac-1")
        #expect(keychain.reads == 1)
        #expect(wait.state == .read)
        #expect(wait.line == nil)
        // Once read, the value is the read's, asked of nobody.
        #expect(try await wait.value() == "mac-1")
        #expect(keychain.reads == 1)
    }

    @Test func aReadThatThrowsIsSaidAndTheNextCallerReadsAgain() async throws {
        let keychain = BlockedKeychain(answers: [.failure(Refused()), .success("mac-1")])
        let wait = KeychainWait(read: keychain.read)
        keychain.letGo()
        await #expect(throws: Refused.self) { try await wait.value() }
        #expect(wait.state == .failed("refused (-25293)"))
        #expect(wait.line == "This Mac's keychain could not be read: refused (-25293)")
        #expect(keychain.reads == 1)
        keychain.letGo()
        #expect(try await wait.value() == "mac-1")
        #expect(keychain.reads == 2)
        #expect(wait.line == nil)
    }

    @Test func nothingIsSaidBeforeTheReadIsAsked() {
        let wait = KeychainWait { "mac-1" }
        #expect(wait.state == .idle)
        #expect(wait.line == nil)
    }
}
