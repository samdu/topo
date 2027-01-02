import Foundation
import TopoAuth
import TopoCore
import TopoTools
import TopoUserland
import XCTest

@testable import Topo

/// The app's half of Claude Code's login in the guest: what reaches the sign-in's sheet, what the
/// login's output and exit say, and where the credential it writes rests.
@MainActor
final class GuestLoginTests: XCTestCase {
    let authorize = "https://claude.com/cai/oauth/authorize?code=true&client_id=x&redirect_uri=http%3A%2F%2Flocalhost%3A65479%2Fcallback&state=s"
    let page = "https://claude.com/cai/oauth/authorize?code=true&client_id=x&redirect_uri=https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback&state=s"

    /// `topo open-url` reaches the sheet only while a sign-in waits for its browser, and only with
    /// an https URL on Claude's own hosts: outside a sign-in the mind cannot put a page on the phone.
    func testOpenURLReachesOnlyAWaitingSignInAndOnlyClaudesHosts() async throws {
        let browser = LoginBrowser()
        let tool = OpenURLTool(browser: { url in await browser.offer(url) })
        let refused = await tool.run([authorize])
        XCTAssertEqual(refused.status, ToolReply.refused, "a URL opened with no sign-in waiting")

        let heard = Heard()
        let id = browser.open { heard.add($0) }
        let opened = await tool.run([authorize])
        XCTAssertEqual(opened.status, ToolReply.ok)
        XCTAssertEqual(heard.urls, [URL(string: authorize)!])

        for url in ["http://claude.com/cai/oauth/authorize", "https://example.com/", "https://claude.com.example.com/",
                    "https://user:pass@claude.com/", "https://claude.com:8443/", "topo://open", "file:///etc/passwd"] {
            let reply = await tool.run([url])
            XCTAssertEqual(reply.status, ToolReply.refused, url)
        }
        let none = await tool.run([])
        XCTAssertEqual(none.status, ToolReply.usage)
        let two = await tool.run([authorize, "more"])
        XCTAssertEqual(two.status, ToolReply.usage)
        XCTAssertEqual(heard.urls.count, 1, "a refused URL reached the sheet")

        browser.close(id)
        let after = await tool.run([authorize])
        XCTAssertEqual(after.status, ToolReply.refused, "a URL opened after the sign-in let go")
    }

    /// A second login's registration replaces the first, and the first's close does not undo it.
    func testAnOlderLoginsCloseLeavesTheNewerOneWaiting() async {
        let browser = LoginBrowser()
        let first = browser.open { _ in }
        let heard = Heard()
        _ = browser.open { heard.add($0) }
        browser.close(first)
        XCTAssertTrue(browser.offer(URL(string: authorize)!))
        XCTAssertEqual(heard.urls.count, 1)
    }

    /// The paste-page URL is the one whose redirect is Claude's hosted page; the loopback one, and
    /// anything that is not Claude's, is not.
    func testThePastePageIsTheURLRedirectingToClaudesCodePage() {
        XCTAssertEqual(GuestLogin.pastePage(in: "If the browser didn't open, visit: \(page)"), URL(string: page))
        XCTAssertEqual(GuestLogin.pastePage(in: page), URL(string: page))
        XCTAssertNil(GuestLogin.pastePage(in: authorize))
        XCTAssertNil(GuestLogin.pastePage(in: "Opening browser to sign in…"))
        XCTAssertNil(GuestLogin.pastePage(in: "visit https://example.com/?redirect_uri=https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback"))
    }

    /// Claude Code prints a short link unless it is asked for the whole one, and a short link says
    /// nothing of its redirect, so it is not taken for the paste page: the login asks.
    func testTheLoginAsksForTheWholeLink() {
        XCTAssertNil(GuestLogin.pastePage(in: "https://claude.ai/oauth/authorize?z-\(String(repeating: "a", count: 43))"))
        let login = GuestLogin.loginEnvironment(["HOME": "/root", "BROWSER": "/bin/other"], browser: true)
        XCTAssertEqual(login, ["HOME": "/root", "CLAUDE_CODE_FULL_SIGN_IN_LINK": "1",
                               "BROWSER": ClaudeLauncher.home + "/" + GuestTools.browserPath])
        XCTAssertEqual(GuestLogin.loginEnvironment(["HOME": "/root", "BROWSER": "/bin/other"], browser: false), ["HOME": "/root"])
    }

    /// Exit 0 is signed in, exit 1 is what Claude Code said went wrong, and a login the app ended,
    /// or one ended any other way, is stopped.
    func testWhatALoginsExitSays() {
        let said = ["Opening browser to sign in…", "Couldn't log in: Invalid state parameter", "a line after it"]
        XCTAssertEqual(GuestLogin.end(status: 0, ended: false, said: said), .succeeded)
        XCTAssertEqual(GuestLogin.end(status: 1, ended: false, said: said), .failed("Couldn't log in: Invalid state parameter"))
        XCTAssertEqual(GuestLogin.end(status: 1, ended: false, said: ["something else"]), .failed("something else"))
        XCTAssertEqual(GuestLogin.end(status: 1, ended: false, said: []), .failed("Claude Code's sign-in failed."))
        XCTAssertEqual(GuestLogin.end(status: 143, ended: false, said: said), .stopped)
        XCTAssertEqual(GuestLogin.end(status: nil, ended: false, said: said), .stopped)
        XCTAssertEqual(GuestLogin.end(status: 0, ended: true, said: said), .stopped)
        XCTAssertEqual(GuestLogin.end(status: 1, ended: true, said: said), .stopped)
    }

    /// The login runs `claude auth login --claudeai` from the home, as the resident is started.
    func testTheLoginIsClaudeCodesOwnCommand() {
        XCTAssertEqual(GuestLogin.command(["auth", "login", "--claudeai"]),
                       ["-c", "cd \"$HOME\" && exec \"$@\"", "sh", "/usr/local/bin/claude", "auth", "login", "--claudeai"])
    }

    /// The guest's home, where Claude Code keeps its Claude.ai credential, is excluded from
    /// backup, and it and its `.claude` are given the protection the keychain item had. The
    /// simulator keeps no protection class, so what is checked is what was asked for.
    func testTheHomeIsExcludedFromBackupAndProtected() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("login-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var asked: [String: FileProtectionType] = [:]
        try GuestResident.makeHome(home) { attributes, path in
            asked[path] = attributes[.protectionKey] as? FileProtectionType
            try FileManager.default.setAttributes(attributes, ofItemAtPath: path)
        }
        XCTAssertEqual(try home.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        for url in [home, home.appendingPathComponent(".claude", isDirectory: true)] {
            XCTAssertEqual(asked[url.path], .completeUntilFirstUserAuthentication, url.path)
        }
        // Made again over itself, as every launch does.
        try GuestResident.makeHome(home)
    }

    /// A link the guest left at `~/.claude` is a real link on the host: the home is refused, naming
    /// it, and nothing is made or protected where it points.
    func testALinkAtClaudeIsRefusedAndWhatItNamesIsLeftAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("login-link-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let claude = home.appendingPathComponent(".claude")
        for target in ["../outside/made", "../outside"] {
            try? FileManager.default.removeItem(at: claude)
            try FileManager.default.createSymbolicLink(atPath: claude.path, withDestinationPath: target)
            var asked: [String] = []
            XCTAssertThrowsError(try GuestResident.makeHome(home) { _, path in asked.append(path) }, target) { error in
                XCTAssertEqual(error as? GuestBridgeError, .notReady(".claude in the guest's home is not a folder"),
                               "the refusal is the home's own, naming the link: \(error)")
            }
            XCTAssertFalse(asked.contains(claude.path), "nothing is protected through the link to \(target)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("made").path), target)
            if target == "../outside/made" {
                XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path), "no folder is made where the link points")
                try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            }
        }
    }

    /// A file the guest left at `~/.claude` is refused the same way, and is left as it was.
    func testAFileAtClaudeIsRefusedAndLeftAsItWas() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("login-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let claude = home.appendingPathComponent(".claude")
        try Data("the guest's own".utf8).write(to: claude)
        var asked: [String] = []
        XCTAssertThrowsError(try GuestResident.makeHome(home) { _, path in asked.append(path) }) { error in
            XCTAssertEqual(error as? GuestBridgeError, .notReady(".claude in the guest's home is not a folder"),
                           "the refusal is the home's own, naming the file: \(error)")
        }
        XCTAssertFalse(asked.contains(claude.path), "the file was given the folder's protection")
        XCTAssertEqual(try Data(contentsOf: claude), Data("the guest's own".utf8))
    }

    /// The mind is told of its memory in the guest's Claude Code folder, beside what is there, and a
    /// link the guest put at the file's name is neither followed nor replaced.
    func testTheMindIsToldOfItsMemoryAndALinkIsLeft() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("told-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true), outside = root.appendingPathComponent("outside.md")
        try GuestResident.makeHome(home)
        let told = home.appendingPathComponent(".claude/CLAUDE.md")
        try GuestResident.tellOfMemory(home: home)
        XCTAssertEqual(try String(contentsOf: told, encoding: .utf8), MindMemory.told(in: "", vault: "/home/topo/memory"))
        try Data("Mine.\n".utf8).write(to: told)
        for _ in 0..<2 { try GuestResident.tellOfMemory(home: home) }
        XCTAssertEqual(try String(contentsOf: told, encoding: .utf8), MindMemory.told(in: "Mine.\n", vault: "/home/topo/memory"))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: home.appendingPathComponent(".claude").path), ["CLAUDE.md"])

        try Data("theirs".utf8).write(to: outside)
        try files.removeItem(at: told)
        try files.createSymbolicLink(atPath: told.path, withDestinationPath: "../../outside.md")
        XCTAssertThrowsError(try GuestResident.tellOfMemory(home: home))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "theirs")
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: told.path), "../../outside.md")
    }

    /// The guest's files are out of `Documents`, which Finder's file sharing shows: the standard
    /// place is Application Support.
    func testTheGuestsFilesAreOutOfDocuments() {
        for url in [GuestResident.homeDirectory, GuestResident.sessionFile.url, GuestResident.cutFile.url, GuestResident.ledgerFile] {
            XCTAssertFalse(url.path.hasPrefix(URL.documentsDirectory.path), url.path)
            XCTAssertTrue(url.path.hasPrefix(URL.applicationSupportDirectory.path), url.path)
        }
    }

    /// An install from before keeps the home (with a login and a transcript), the session, the cut
    /// and the ledger in `Documents`: each is moved, its bytes with it, and nothing stays behind for
    /// file sharing to show. A file in neither place is answered with the new one.
    func testEverythingInDocumentsIsMovedWithItsBytes() throws {
        let (files, root) = try placedFiles()
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = ["home/.claude/.credentials.json": "login", "home/.claude/projects/p/s.jsonl": "transcript",
                    ".guest-session": "session", ".guest-cut.json": "cut", ".guest-bridge.json": "ledger"]
        for (path, bytes) in kept { try write(bytes, to: files.old.appendingPathComponent(path)) }

        let home = files.place("home", isDirectory: true)
        XCTAssertEqual(home.path, files.new.appendingPathComponent("home").path)
        let placed = [".guest-session", ".guest-cut.json", ".guest-bridge.json"].map { files.place($0) }
        XCTAssertEqual(placed.map(\.path), [".guest-session", ".guest-cut.json", ".guest-bridge.json"].map { files.new.appendingPathComponent($0).path })
        for (path, bytes) in kept {
            XCTAssertEqual(try Data(contentsOf: files.new.appendingPathComponent(path)), Data(bytes.utf8), path)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.old.path), [])
        XCTAssertEqual(files.place(".nothing").path, files.new.appendingPathComponent(".nothing").path)
    }

    /// Each file is placed on its own: a session whose move is refused stays in `Documents` with
    /// its bytes, and the cut, moved, is read where it went, since the session is handed it by
    /// path (`GuestResident.cutFile`) rather than finding it beside the session file.
    func testARefusedSessionMoveLeavesTheCutWhereItWent() throws {
        let (placed, root) = try placedFiles()
        defer { try? FileManager.default.removeItem(at: root) }
        var files = placed
        files.files = RefusingMoves(refusing: ".guest-session")
        try write("session", to: files.old.appendingPathComponent(".guest-session"))
        try write("cut", to: files.old.appendingPathComponent(".guest-cut.json"))

        let session = files.place(".guest-session")
        let cut = files.place(".guest-cut.json")
        XCTAssertEqual(session.path, files.old.appendingPathComponent(".guest-session").path)
        XCTAssertEqual(try Data(contentsOf: session), Data("session".utf8))
        XCTAssertEqual(cut.path, files.new.appendingPathComponent(".guest-cut.json").path)
        XCTAssertEqual(try Data(contentsOf: cut), Data("cut".utf8))
    }

    /// A sign-out takes away the credential wherever it rests, a copy left in `Documents`
    /// included, and does not say it is gone while either stands.
    func testSignOutRemovesEveryCopyOfTheCredential() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("credentials-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("old/.claude").path)
            try? FileManager.default.removeItem(at: root)
        }
        let new = root.appendingPathComponent("new/.claude/.credentials.json")
        let old = root.appendingPathComponent("old/.claude/.credentials.json")
        try write("login", to: new)
        try write("login", to: old)
        XCTAssertTrue(GuestLogin.removeCredentials([new, old]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))

        try write("login", to: new)
        try write("login", to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: old.deletingLastPathComponent().path)
        XCTAssertFalse(GuestLogin.removeCredentials([new, old]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(GuestLogin.credentialsFiles.first, GuestLogin.credentialsFile)
    }

    /// A link the guest left at `.claude` is a real link on the host: a sign-out removes nothing
    /// through it, and does not say the credential is gone, since what stands behind the link is
    /// not a place the app can see.
    func testSignOutRemovesNothingThroughALinkAtClaude() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("credentials-link-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside/.credentials.json")
        try write("someone else's", to: outside)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".claude").path, withDestinationPath: "../outside")
        XCTAssertFalse(GuestLogin.removeCredentials([home.appendingPathComponent(".claude/.credentials.json")]))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "someone else's", "nothing is removed through the link")
        // No folder at all is no credential.
        XCTAssertTrue(GuestLogin.removeCredentials([root.appendingPathComponent("none/.claude/.credentials.json")]))
    }

    /// A file at `.claude` is no folder to remove the credential from: a sign-out does not say it
    /// is gone, and leaves the file as it was.
    func testSignOutDoesNotCountAFileAtClaudeAsTheCredentialGone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("credentials-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("home/.claude")
        try write("the guest's own", to: claude)
        XCTAssertFalse(GuestLogin.removeCredentials([claude.appendingPathComponent(".credentials.json")]))
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8), "the guest's own")
    }

    /// A link at `.credentials.json` that a sign-out could not remove still stands, whatever it
    /// points at: one pointing nowhere is not the credential gone.
    func testSignOutCountsADanglingLinkItCouldNotRemoveAsStanding() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("credentials-dangling-\(UUID().uuidString)", isDirectory: true)
        let claude = root.appendingPathComponent("home/.claude", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let credential = claude.appendingPathComponent(".credentials.json")
        try FileManager.default.createSymbolicLink(atPath: credential.path, withDestinationPath: "nowhere")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: claude.path)
        XCTAssertFalse(GuestLogin.removeCredentials([credential]))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: credential.path), "nowhere")
    }

    /// One in the new place is the one; a copy left in `Documents` is stale and is taken away.
    func testTheNewPlaceWinsAndTheOldCopyGoes() throws {
        let (files, root) = try placedFiles()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("old".utf8).write(to: files.old.appendingPathComponent(".guest-session"))
        try FileManager.default.createDirectory(at: files.new, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: files.new.appendingPathComponent(".guest-session"))

        let session = files.place(".guest-session")
        XCTAssertEqual(try Data(contentsOf: session), Data("new".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.old.appendingPathComponent(".guest-session").path))
    }

    /// A move that fails leaves the login where it is and answers that place, so the launch reads
    /// it there rather than an empty home that would sign the phone out.
    func testAFailedMoveKeepsTheOldPlace() throws {
        let (placed, root) = try placedFiles()
        defer { try? FileManager.default.removeItem(at: root) }
        var files = placed
        files.files = RefusingMoves()
        let credential = files.old.appendingPathComponent("home/.claude/.credentials.json")
        try FileManager.default.createDirectory(at: credential.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("login".utf8).write(to: credential)

        XCTAssertEqual(files.place("home", isDirectory: true).path, files.old.appendingPathComponent("home").path)
        XCTAssertEqual(try Data(contentsOf: credential), Data("login".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.new.appendingPathComponent("home").path))
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func placedFiles() throws -> (GuestFiles, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guest-files-\(UUID().uuidString)", isDirectory: true)
        let old = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        return (GuestFiles(old: old, new: root.appendingPathComponent("Library/Application Support", isDirectory: true)), root)
    }

    /// A launch with no login is refused before Claude Code is started, and the refusal says so.
    func testTheResidentIsNotLaunchedSignedOut() async throws {
        let cache = LoginCache.standard
        let kept = cache.status
        defer { if let kept { cache.save(kept) } else { cache.clear() } }
        cache.clear()
        do {
            try await ResidentConversation().ready()
            XCTFail("a signed-out phone readied the resident")
        } catch GuestBridgeError.notReady(let why) {
            XCTAssertEqual(why, "signed out")
        }
    }

    /// The launcher's own guard: every launch of the resident, whatever path started the guest,
    /// asks for its credential here, and a signed-out cache refuses it.
    func testTheLauncherRefusesALaunchWhileSignedOut() throws {
        let cache = LoginCache(defaults: UserDefaults(suiteName: "launch-\(UUID().uuidString)")!)
        XCTAssertThrowsError(try GuestResident.launchCredential(cache: cache)) { error in
            guard case GuestBridgeError.notReady("signed out") = error else { return XCTFail("\(error)") }
        }
        cache.save(ClaudeLoginStatus(loggedIn: true, authMethod: "claude.ai"))
        XCTAssertNoThrow(try GuestResident.launchCredential(cache: cache))
        XCTAssertNil(try GuestResident.launchCredential(cache: cache)["ANTHROPIC_BASE_URL"], "a launch was told a base URL")
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [URL] = []
        func add(_ url: URL) { lock.withLock { all.append(url) } }
        var urls: [URL] { lock.withLock { all } }
    }

    /// The credential's state as the log says it, read without a byte of it or a link followed:
    /// no folder, no file, an emptied credential that opens, a file that cannot be opened (as one
    /// before the first unlock), a link to a file or to `/dev/zero`, and a `.claude` link.
    func testTheCredentialsStateIsSaidWithoutReadingIt() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("credential-\(UUID().uuidString)")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.appendingPathComponent(".claude/.credentials.json").path)
            try? FileManager.default.removeItem(at: home)
        }
        let claude = home.appendingPathComponent(".claude", isDirectory: true)
        let file = claude.appendingPathComponent(".credentials.json")
        XCTAssertEqual(GuestLogin.credential(at: file), "no .claude folder")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        XCTAssertEqual(GuestLogin.credential(at: file), "no credentials file")
        let emptied = #"{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0}}"#
        try Data(emptied.utf8).write(to: file)
        XCTAssertEqual(GuestLogin.credential(at: file), "the credentials file is there and opens")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let why = GuestLogin.credential(at: file)
        XCTAssertTrue(why.hasPrefix("the credentials file is there and cannot be opened"), why)
        XCTAssertFalse(why.contains("claudeAiOauth"), why)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try FileManager.default.removeItem(at: file)
        // A link to a file the guest cannot open is not followed to it.
        let elsewhere = home.appendingPathComponent("elsewhere")
        try Data("x".utf8).write(to: elsewhere)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: elsewhere.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: elsewhere.path) }
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: elsewhere.path)
        XCTAssertEqual(GuestLogin.credential(at: file), "the credentials file is not a file")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "/dev/zero")
        XCTAssertEqual(GuestLogin.credential(at: file), "the credentials file is not a file")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.removeItem(at: claude)
        try FileManager.default.createSymbolicLink(atPath: claude.path, withDestinationPath: "/tmp")
        XCTAssertEqual(GuestLogin.credential(at: file), ".claude is not a folder")
    }
}

/// A file manager whose moves fail, as one before the first unlock might: every move, or only
/// the move of the one name given.
private final class RefusingMoves: FileManager, @unchecked Sendable {
    let refusing: String?

    init(refusing: String? = nil) {
        self.refusing = refusing
        super.init()
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        guard refusing == nil || srcURL.lastPathComponent == refusing else {
            return try super.moveItem(at: srcURL, to: dstURL)
        }
        throw CocoaError(.fileWriteNoPermission)
    }


}
