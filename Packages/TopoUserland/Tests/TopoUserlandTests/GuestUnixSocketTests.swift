import XCTest
import TopoUserland

/// `accept` on a unix socket in the booted guest under clients that connect at once
/// (`patches/ish/0021-unix-accept-peer-lock.patch`): every client is served and reads back its own
/// bytes. `connect` writes a token ahead of them, holding the lock every socket's close takes. An
/// `accept` that waits for it under that lock parks both, and the next close of any socket in the
/// guest after them; one that does not wait, its listener being non-blocking as an event loop's is,
/// leaves the token for the guest to read as data. A datagram socket, which nothing accepts, is sent
/// no token, however often it connects. The lock is held across the host's `connect`, which refuses
/// a client at once when the listener's queue is full, where Linux's waits for room: one that waited
/// would park the `accept` that makes it. A server and client that share a table of descriptors close
/// their ends while the other is in `accept` or `connect`: an accept that asks for the table's lock
/// while it holds the sockets' parks both, and every later close of a socket in the guest.
final class GuestUnixSocketTests: XCTestCase {
    private let fm = FileManager.default
    private var host: URL?

    override func setUpWithError() throws {
        _ = try SharedGuest.booted()
    }

    override func tearDownWithError() throws {
        if let host { try? fm.removeItem(at: host) }
    }

    func testAcceptServesEveryClientThatConnectsAtOnce() async throws {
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
        XCTAssertEqual(exit.output, "datagram: its own bytes, blocking: every client served, polled: every client served, full: every client served, shared: every turn taken, closing: held\n")
        XCTAssertEqual(exit.status, 0)
    }
}
