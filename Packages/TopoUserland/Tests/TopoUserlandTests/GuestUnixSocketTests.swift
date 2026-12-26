import XCTest
import TopoUserland

/// A blocking `accept` on a unix socket in the booted guest under clients that connect at once
/// (`patches/ish/0021-unix-accept-peer-lock.patch`): every client is served. `connect` writes its
/// token to the acceptor holding the lock every socket's close takes, so an `accept` that waits for
/// the token under that lock parks both, and the next close of any socket in the guest after them.
final class GuestUnixSocketTests: XCTestCase {
    private let fm = FileManager.default
    private var host: URL?

    override func setUpWithError() throws {
        _ = try SharedGuest.booted()
    }

    override func tearDownWithError() throws {
        if let host { try? fm.removeItem(at: host) }
    }

    func testABlockingAcceptServesEveryClientThatConnectsAtOnce() async throws {
        // The program is a static aarch64 build of the C beside it (`Tests/Programs/unixaccept.c`),
        // mounted from a copy the guest may execute.
        let program = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Programs/unixaccept")
        let dir = fm.temporaryDirectory.appendingPathComponent("unixaccept-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        host = dir
        let copy = dir.appendingPathComponent("unixaccept")
        try fm.copyItem(at: program, to: copy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        let point = "/opt/unixaccept-\(UUID().uuidString.prefix(8))"
        try Guest.shared.mount(dir, at: point)

        let exit = try await Guest.shared.run("\(point)/unixaccept")
        XCTAssertEqual(exit.output, "every client served\n")
        XCTAssertEqual(exit.status, 0)
    }
}
