import XCTest
import TopoUserland

/// `sendfile` in the booted guest (`patches/ish/0022-sendfile-unwritten.patch`). From a file to a pipe
/// read slowly, its sender stopped and continued all the while, every byte arrives in order: a stop
/// interrupts a write to a full pipe, and what was read for it from the file's own position would be
/// lost. A freeze stops the guest's background tasks, and BusyBox's `cat` copies with `sendfile`. A
/// pipe that fills or has no reader leaves the file's position at what was sent, a second reader of
/// the same open file loses nothing to a sender that waits, and both files closed under one are held
/// until the call ends: let go sooner, they are freed memory the kernel uses, and the kernel is this
/// process. On a tmpfs, whose reads are the kernel's own, the same, and two readers of one open file
/// read each word once between them.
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

        // The stop lands on a parked write by chance, so that part is run more than once.
        for _ in 1...3 {
            let exit = try await Guest.shared.run("\(point)/sendfile")
            XCTAssertEqual(
                exit.output,
                "position: every byte in order, offset: every byte in order, unwritten: not taken, shared: kept, closed: every byte in order, pipe: refused, tmpfs shared: kept, closed: every byte in order, readers: each word once\n")
            XCTAssertEqual(exit.status, 0)
        }
    }
}
