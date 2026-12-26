import XCTest
import TopoUserland

/// `sendfile` in the booted guest from a file to a pipe read slowly, its sender stopped and continued
/// all the while (`patches/ish/0022-sendfile-unwritten.patch`): every byte arrives, in order. A stop
/// interrupts a write to a full pipe, and what was read for it is lost unless it is given back to the
/// file. A freeze stops the guest's background tasks, and BusyBox's `cat` copies with `sendfile`.
final class GuestSendfileTests: XCTestCase {
    private let fm = FileManager.default
    private var host: URL?

    override func setUpWithError() throws {
        _ = try SharedGuest.booted()
    }

    override func tearDownWithError() throws {
        if let host { try? fm.removeItem(at: host) }
    }

    func testEveryByteArrivesThroughAStoppedSender() async throws {
        // The program is a static aarch64 build of the C beside it (`Tests/Programs/sendfile.c`),
        // mounted from a copy the guest may execute.
        let program = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Programs/sendfile")
        let dir = fm.temporaryDirectory.appendingPathComponent("sendfile-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        host = dir
        let copy = dir.appendingPathComponent("sendfile")
        try fm.copyItem(at: program, to: copy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        let point = "/opt/sendfile-\(UUID().uuidString.prefix(8))"
        try Guest.shared.mount(dir, at: point)

        // The stop lands on a parked write by chance: one run in three loses bytes without the patch.
        for _ in 1...5 {
            let exit = try await Guest.shared.run("\(point)/sendfile")
            XCTAssertEqual(exit.output, "position: every byte in order, offset: every byte in order, pipe: refused\n")
            XCTAssertEqual(exit.status, 0)
        }
    }
}
