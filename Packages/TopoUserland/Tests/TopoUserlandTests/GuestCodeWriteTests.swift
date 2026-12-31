import XCTest
import TopoUserland

/// Several guest threads writing to pages holding translated code while that code, and the code on
/// the pages sharing its page-hash buckets, is being run (`Tests/Programs/codewrite.c`): four
/// threads, each with two copies of a chain of four pages joined by direct branches, every chain
/// 1024 pages from the next so page i of each shares a bucket with page i of the rest. A thread
/// patches one page of one copy, runs both copies and compares every lane with what it wrote; a
/// thread's write invalidates every thread's blocks for that page, chained predecessors included,
/// under the others' feet. Only the owner runs its chains, so what it reads back is deterministic.
/// The whole app is the process the guest runs in, so an emulator fault here fails the run, not
/// only the assertion.
final class GuestCodeWriteTests: XCTestCase {
    private let fm = FileManager.default
    private var host: URL?

    override func setUpWithError() throws {
        _ = try SharedGuest.booted()
    }

    override func tearDownWithError() throws {
        if let host { try? fm.removeItem(at: host) }
    }

    func testThreadsWritingToPagesOfTranslatedCodeRunWhatTheyWrote() async throws {
        // The program is a static aarch64 build of the C beside it, mounted from a copy the guest
        // may execute.
        let program = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Programs/codewrite")
        let dir = fm.temporaryDirectory.appendingPathComponent("codewrite-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        host = dir
        let copy = dir.appendingPathComponent("codewrite")
        try fm.copyItem(at: program, to: copy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        let point = "/opt/codewrite-\(UUID().uuidString.prefix(8))"
        try Guest.shared.mount(dir, at: point)

        let exit = try await Guest.shared.run("\(point)/codewrite")
        XCTAssertEqual(exit.output, "rounds=20000 threads=4 copies=2 mismatches=0\n", exit.errors)
        XCTAssertEqual(exit.status, 0)
        // The emulator chains a block's exit only to a block below 4 GB, so every chain has to sit
        // there for the test to be of chained code at all; the program says where its region
        // starts and ends.
        func hex(_ name: String) -> UInt64? {
            exit.errors.split(separator: "\n").first { $0.hasPrefix("\(name)=0x") }
                .flatMap { UInt64($0.dropFirst("\(name)=0x".count), radix: 16) }
        }
        let region = hex("region"), end = hex("end")
        XCTAssertNotNil(region, exit.errors)
        XCTAssertNotNil(end, exit.errors)
        XCTAssertLessThanOrEqual(end ?? .max, 1 << 32, "the region reaches above 4 GB, where nothing chains")
        XCTAssertLessThan(region ?? .max, end ?? 0)
    }
    /// Writers storing into a page of translated code that other threads are running at that
    /// moment (`Tests/Programs/codeshare.c`): one chain of four pages, writer i patching page i and
    /// then running the chain, four runners running it all the while. A runner can compile the
    /// page between a writer's write miss and its store landing, a block of the old bytes, so the
    /// store's landing invalidates the page again before the writer runs it
    /// (`patches/ish/0012-code-store-after-miss.patch`), and every writer reads back its own write.
    func testAStoreToCodeAnotherThreadIsRunningIsWhatTheWriterRunsNext() async throws {
        try await runCodeshare("codeshare")
    }

    /// The same with the writers' stores made by `swp`, which the emulator makes in a C helper
    /// (`c_atomic_rmw`) rather than a gadget: the helper's store lands before the page is
    /// invalidated again too.
    func testAStoreAHelperMakesToCodeAnotherThreadIsRunningIsWhatTheWriterRunsNext() async throws {
        try await runCodeshare("codeshare-swp")
    }

    /// A writer that follows its store with DC CVAU, DSB, IC IVAU, DSB and ISB, as ARM asks of code
    /// that writes code, while another thread runs that code for the first time
    /// (`Tests/Programs/codefirst.c`): the IC IVAU waits for the block being compiled and drops it
    /// (`patches/ish/0013-ic-ivau-under-lock.patch`), so the writer runs what it wrote. The store
    /// goes through a second mapping of the page, so nothing but the IC IVAU drops the block.
    func testAStoreFollowedByICIVAUIsWhatTheWriterRunsNext() async throws {
        let point = try mountProgram("codefirst")
        // From its own directory, where it keeps its code in a file.
        let exit = try await Guest.shared.run("/bin/sh", ["-c", "cd \(point) && exec ./codefirst"])
        XCTAssertEqual(exit.output, "pages=8192 pairs=4 mismatches=0\n", exit.errors)
        XCTAssertEqual(exit.status, 0)
        // Rounds whose store came after the runner's compile had read the page: with none, the
        // race never happened and no mismatches says nothing.
        let old = exit.errors.split(separator: "\n").first { $0.hasPrefix("runs-of-old=") }
            .flatMap { Int($0.dropFirst("runs-of-old=".count)) }
        XCTAssertGreaterThan(old ?? 0, 0, "no runner compiled the old code: \(exit.errors)")
    }

    /// Mounts a directory holding `Tests/Programs/<name>` alone in the guest, and says where.
    private func mountProgram(_ name: String) throws -> String {
        let program = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Programs/\(name)")
        let dir = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        host = dir
        let copy = dir.appendingPathComponent(name)
        try fm.copyItem(at: program, to: copy)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        let point = "/opt/\(name)-\(UUID().uuidString.prefix(8))"
        try Guest.shared.mount(dir, at: point)
        return point
    }

    private func runCodeshare(_ name: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let exit = try await Guest.shared.run("\(try mountProgram(name))/\(name)")
        XCTAssertEqual(exit.output, "rounds=20000 writers=4 runners=4 lanes=0,0,0,0 mismatches=0\n", exit.errors,
                       file: file, line: line)
        XCTAssertEqual(exit.status, 0, file: file, line: line)
        let end = exit.errors.split(separator: "\n").first { $0.hasPrefix("end=0x") }
            .flatMap { UInt64($0.dropFirst("end=0x".count), radix: 16) }
        XCTAssertLessThanOrEqual(end ?? .max, 1 << 32, "the chain is above 4 GB, where nothing chains",
                                 file: file, line: line)
    }
}
