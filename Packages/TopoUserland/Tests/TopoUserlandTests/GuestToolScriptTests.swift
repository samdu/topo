import Foundation
import TopoTools
import TopoUserland
import XCTest

/// The guest's `topo`, run in the booted guest under the rootfs' own bash and BusyBox `wget`,
/// against a tool service in this process: its arguments reach the tool whatever they hold, the
/// tool's status is the command's, and a service that is gone or refuses it is status 3 with a
/// sentence and never the token.
final class GuestToolScriptTests: XCTestCase {
    private var home: URL!
    private var point: String!
    private var service: ToolService?
    /// What the service logged, which a failure message carries.
    private let lines = Lines()

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ line: String) { lock.withLock { all.append(line) } }
        var text: String { lock.withLock { all.joined(separator: "; ") } }
    }

    override func setUp() async throws {
        _ = try SharedGuest.booted()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("tools-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try GuestTools.install(home: home)
        point = "/opt/tools-\(UUID().uuidString.prefix(8))"
        try Guest.shared.mount(home, at: point)
    }

    override func tearDown() async throws {
        await service?.stop()
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    /// Echoes its arguments one to a line, each between brackets, and exits with the status the
    /// first names.
    private struct Echo: Tool {
        let name = "echo"
        let summary = "echoes"
        let usage = "topo echo <status> <arguments…>"
        func run(_ arguments: [String]) async -> ToolReply {
            ToolReply(status: Int32(arguments.first ?? "0") ?? 0,
                      text: arguments.dropFirst().map { "[\($0)]" }.joined(separator: "\n") + "\n")
        }
    }

    private func started() async throws -> [String: String] {
        let lines = lines
        let service = try ToolService(tools: [Echo()], log: { lines.add($0) })
        self.service = service
        let port = try await service.start()
        return ToolService.environment(port: port, token: await service.token)
    }

    private func topo(_ command: String, _ environment: [String: String]) async throws -> Guest.Exit {
        var env = Guest.environment
        env.merge(environment) { _, new in new }
        return try await Guest.shared.run("/bin/bash", ["-c", "\(point!)/\(GuestTools.scriptPath) \(command)"], environment: env)
    }

    func testTheScriptIsExecutableInTheGuest() async throws {
        let exit = try await Guest.shared.run("/bin/sh", ["-c", "[ -x \(point!)/\(GuestTools.scriptPath) ] && head -1 \(point!)/\(GuestTools.scriptPath)"])
        XCTAssertEqual(exit.output, "#!/bin/bash\n")
        let skill = try String(contentsOf: home.appendingPathComponent(GuestTools.skillPath), encoding: .utf8)
        XCTAssertTrue(skill.hasPrefix("---\nname: topo\ndescription: "))
    }

    /// Review focus 13: every argument arrives as it was given.
    func testArgumentsArriveAsTheyWereGivenAndTheStatusIsTheTools() async throws {
        let environment = try await started()
        let exit = try await topo(#"echo 0 "a b" "" 'ü $HOME' "it's" "$(printf 'x\ny')" '"q"'"#, environment)
        XCTAssertEqual(exit.status, 0, exit.errors + " service: " + lines.text)
        XCTAssertEqual(exit.output, "[a b]\n[]\n[ü $HOME]\n[it's]\n[x\ny]\n[\"q\"]\n")
        let failed = try await topo("echo 6 refused", environment)
        XCTAssertEqual(failed.status, 6)
        XCTAssertEqual(failed.output, "[refused]\n")
    }

    /// Codex on #189: a process's argv is readable by every process in the guest, so the token
    /// is never in one. Every command `topo` runs is put behind a wrapper that writes down its
    /// arguments before running the real one, and none of what was written holds the token.
    func testNoCommandTopoRunsIsGivenTheTokenAsAnArgument() async throws {
        let environment = try await started()
        let token = try XCTUnwrap(environment[ToolService.tokenVariable])
        let script = "\(point!)/\(GuestTools.scriptPath)"
        let commands = try String(contentsOf: home.appendingPathComponent(GuestTools.scriptPath), encoding: .utf8)
        let named = ["wget", "base64", "tr", "mktemp", "rm", "tail", "cat", "head", "sed"]
            .filter { commands.contains($0 + " ") || commands.contains("$(" + $0) }
        XCTAssertTrue(named.contains("wget"))
        let wrap = """
        wrapped=$(mktemp -d) || exit 90
        for name in \(named.joined(separator: " ")); do
            real=$(command -v "$name") || continue
            case "$real" in /*) ;; *) continue ;; esac
            printf '#!/bin/sh\\nprintf "%%s\\\\n" "%s $*" >> %s/argv\\nexec %s "$@"\\n' "$name" "$wrapped" "$real" > "$wrapped/$name"
            chmod +x "$wrapped/$name"
        done
        PATH="$wrapped:$PATH" \(script) echo 0 a; echo "status $?"
        cat "$wrapped/argv"
        """
        var env = Guest.environment
        env.merge(environment) { _, new in new }
        let exit = try await Guest.shared.run("/bin/bash", ["-c", wrap], environment: env)
        XCTAssertTrue(exit.output.hasPrefix("[a]\nstatus 0\n"), exit.output + exit.errors + " service: " + lines.text)
        XCTAssertTrue(exit.output.contains("\nwget "), "the wrapper never ran: " + exit.output)
        XCTAssertFalse(exit.output.contains(token), "a command was given the token: " + exit.output)
    }

    func testNoArgumentsIsHelp() async throws {
        let environment = try await started()
        let exit = try await topo("", environment)
        XCTAssertEqual(exit.status, 0, exit.errors)
        XCTAssertTrue(exit.output.contains("  echo  echoes"), exit.output)
    }

    /// Review focus 3: a refusal and a service that is gone are status 3, and neither says the token.
    func testARefusedCallAndAGoneServiceAreStatusThreeAndNeverShowTheToken() async throws {
        var environment = try await started()
        let token = try XCTUnwrap(environment[ToolService.tokenVariable])
        environment[ToolService.tokenVariable] = "not-the-token"
        let refused = try await topo("echo 0 x", environment)
        XCTAssertEqual(refused.status, 3)
        XCTAssertEqual(refused.output, "")
        XCTAssertTrue(refused.errors.contains("refused"), refused.errors)

        environment[ToolService.tokenVariable] = token
        await service?.stop()
        let gone = try await topo("echo 0 x", environment)
        XCTAssertEqual(gone.status, 3)
        XCTAssertTrue(gone.errors.contains("did not answer"), gone.errors)
        for exit in [refused, gone] {
            XCTAssertFalse((exit.output + exit.errors).contains(token))
        }

        let missing = try await topo("echo 0 x", [:])
        XCTAssertEqual(missing.status, 3)
        XCTAssertTrue(missing.errors.contains("not in this environment"), missing.errors)
    }

    // MARK: The GitHub shims

    /// `topo github`, as the app's `GitHubTool` answers it: connected with `token`, or not.
    private struct GitHub: Tool {
        let token: String?
        /// What it answers with no token: not connected, or the keychain's refusal.
        var unconnected = "GitHub is not connected\n"
        let name = "github"
        let summary = "github"
        let usage = "topo github [token|credential]"
        func run(_ arguments: [String]) async -> ToolReply {
            guard let token else { return .failed(unconnected) }
            switch arguments.first {
            case "token": return .ok(token + "\n")
            case "credential": return .ok("username=samdu\npassword=\(token)\n")
            default: return .ok("connected as samdu\n")
            }
        }
    }

    private func startedGitHub(token: String?, unconnected: String = "GitHub is not connected\n") async throws -> [String: String] {
        let lines = lines
        let service = try ToolService(tools: [GitHub(token: token, unconnected: unconnected)], log: { lines.add($0) })
        self.service = service
        let port = try await service.start()
        return ToolService.environment(port: port, token: await service.token)
    }

    /// Runs `command` in bash with the home's `.topo/bin` first on the path, as the app's links
    /// put `topo`, `git-credential-topo` and `gh` first in `/usr/local/bin`.
    private func shell(_ command: String, _ environment: [String: String]) async throws -> Guest.Exit {
        var env = Guest.environment
        env.merge(environment) { _, new in new }
        env["PATH"] = "\(point!)/.topo/bin:" + (env["PATH"] ?? "")
        return try await Guest.shared.run("/bin/bash", ["-c", command], environment: env)
    }

    func testTheShimsAreWrittenExecutable() async throws {
        for path in [GuestTools.credentialHelperPath, GuestTools.ghPath, GuestTools.appleDocPath] {
            let exit = try await Guest.shared.run("/bin/sh", ["-c", "[ -x \(point!)/\(path) ] && head -1 \(point!)/\(path)"])
            XCTAssertEqual(exit.output, "#!/bin/bash\n", path)
        }
        XCTAssertEqual(GuestTools.links.map(\.command), [GuestTools.command, GuestTools.credentialHelperCommand, GuestTools.ghCommand, GuestTools.appleDocCommand])
        // An empty helper first, which clears every helper configured before it, then this one.
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_COUNT"], "8")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_0"], "credential.https://github.com.helper")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_VALUE_0"], "")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_1"], "credential.https://github.com.helper")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_VALUE_1"], "topo")
        // The guest's commits are committed by Topo (GitIdentityTests runs git against them).
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_2"], "committer.name")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_3"], "committer.email")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_4"], "user.name")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_VALUE_4"], GuestTools.commitName)
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_5"], "user.email")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_VALUE_5"], GuestTools.commitEmail)
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_6"], "author.name")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_VALUE_6"], GuestTools.commitName)
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_KEY_7"], "author.email")
        XCTAssertEqual(GuestTools.environment["GIT_CONFIG_VALUE_7"], GuestTools.commitEmail)
        XCTAssertFalse(GuestTools.environment.keys.contains { $0.hasPrefix("GH_") || $0.hasPrefix("GITHUB_") },
                       "no GitHub token rides the environment the resident is given")
    }

    /// Claude Code's `BROWSER` during a sign-in: the URL it is given reaches `topo open-url` whole,
    /// and the tool's status is the script's, so a refusal is Claude Code's to see.
    func testTheBrowserScriptHandsItsURLToOpenURL() async throws {
        struct OpenURL: Tool {
            let name = "open-url"
            let summary = "opens"
            let usage = "topo open-url URL"
            func run(_ arguments: [String]) async -> ToolReply {
                arguments == ["https://claude.com/cai/oauth/authorize?a=1&redirect_uri=http%3A%2F%2Flocalhost%3A1%2Fcallback"]
                    ? .ok("opened\n") : ToolReply(status: ToolReply.refused, text: "\(arguments)\n")
            }
        }
        let lines = lines
        let service = try ToolService(tools: [OpenURL()], log: { lines.add($0) })
        self.service = service
        let environment = ToolService.environment(port: try await service.start(), token: await service.token)
        let url = "https://claude.com/cai/oauth/authorize?a=1&redirect_uri=http%3A%2F%2Flocalhost%3A1%2Fcallback"
        let exit = try await shell("[ -x \(point!)/\(GuestTools.browserPath) ] && \(point!)/\(GuestTools.browserPath) '\(url)'", environment)
        XCTAssertEqual(exit.status, 0, exit.output + exit.errors + " service: " + lines.text)
        XCTAssertEqual(exit.output, "opened\n")
        let refused = try await shell("\(point!)/\(GuestTools.browserPath) 'https://example.com/'", environment)
        XCTAssertEqual(refused.status, ToolReply.refused)
    }

    /// The helper answers github.com over https with what `topo github credential` says, and
    /// nothing for any other host, for another action, or when GitHub is not connected; the token
    /// is in none of the service's log lines.
    func testTheCredentialHelperAnswersGitHubOnly() async throws {
        let token = "gho_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let environment = try await startedGitHub(token: token)
        let helper = "git-credential-topo"
        let github = try await shell("printf 'protocol=https\\nhost=github.com\\n\\n' | \(helper) get", environment)
        XCTAssertEqual(github.status, 0, github.errors + " service: " + lines.text)
        XCTAssertEqual(github.output, "username=samdu\npassword=\(token)\n")
        let other = try await shell("printf 'protocol=https\\nhost=gitlab.com\\n\\n' | \(helper) get", environment)
        XCTAssertEqual(other.status, 0)
        XCTAssertEqual(other.output, "")
        let plain = try await shell("printf 'protocol=http\\nhost=github.com\\n\\n' | \(helper) get", environment)
        XCTAssertEqual(plain.output, "")
        let store = try await shell("printf 'protocol=https\\nhost=github.com\\npassword=x\\n\\n' | \(helper) store", environment)
        XCTAssertEqual(store.status, 0)
        XCTAssertEqual(store.output, "")
        XCTAssertFalse(lines.text.contains(token), "a log line carried the token: " + lines.text)
    }

    func testTheCredentialHelperSaysWhereToConnectAndAnswersNothing() async throws {
        let environment = try await startedGitHub(token: nil)
        let exit = try await shell("printf 'protocol=https\\nhost=github.com\\n\\n' | git-credential-topo get", environment)
        XCTAssertEqual(exit.status, 0)
        XCTAssertEqual(exit.output, "", "git gets no username or password")
        XCTAssertTrue(exit.errors.contains("GitHub is not connected"), exit.errors)
        XCTAssertTrue(exit.errors.contains("status 1"), exit.errors)
    }

    /// An app that does not answer is said as that, not as GitHub not being connected.
    func testTheShimsSayTheAppDidNotAnswer() async throws {
        let environment = try await startedGitHub(token: "gho_x")
        await service?.stop()
        let helper = try await shell("printf 'protocol=https\\nhost=github.com\\n\\n' | git-credential-topo get", environment)
        XCTAssertEqual(helper.output, "")
        XCTAssertTrue(helper.errors.contains("did not answer"), helper.errors)
        XCTAssertTrue(helper.errors.contains("status 3"), helper.errors)
        XCTAssertFalse(helper.errors.contains("not connected"), helper.errors)
    }

    /// What a tool answers never lands in a file: the request goes through a FIFO and the answer
    /// comes back on wget's standard output, so neither a finished `topo` nor one killed mid-call
    /// leaves GitHub's token, or the service's, in a file on the guest's disk.
    func testNoAnswerIsEverWrittenToAFile() async throws {
        let token = "gho_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let environment = try await startedGitHub(token: token)
        let exit = try await shell("""
        topo github token > /dev/null; echo "status $?"
        for delay in 0 0 0 0.001 0.002 0.003 0.005 0.008 0.01 0.015 0.02 0.03 0.05 0.08 0.1 0.15 0.2 0.3 0 0.001 0.002 0.004 0.006 0.01 0.02 0.04 0.06 0.1 0.2 0.4; do
            topo github token > /dev/null & pid=$!
            sleep $delay; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null
        done
        find /tmp /root -type f -exec grep -l -e \(token) -e "$TOPO_TOOLS_TOKEN" {} + 2>/dev/null; true
        """, environment)
        XCTAssertEqual(exit.output, "status 0\n", "the token is in a file: " + exit.output + exit.errors)
    }

    /// A `topo` killed before its `wget` has opened the FIFO leaves its writer blocked on the open
    /// until the writer's own bound (110 s), and that writer holds neither the output nor the
    /// error of its caller: a caller reading them to their end is answered once `topo` and its
    /// `wget` are gone, not at the writer's bound. The `wget` here never opens the FIFO, says when
    /// it has started (after the writer has) and is gone a second later. The wait is timed in the
    /// guest rather than cut short there: a signal can miss a guest task parked in a read.
    func testATopoKilledBeforeItsWgetLeavesNothingHoldingItsCallersPipes() async throws {
        let environment = try await startedGitHub(token: "gho_x")
        let exit = try await shell("""
        shim="$(mktemp -d)"
        printf '#!/bin/sh\\ntouch "%s/started"\\nexec sleep 1\\n' "$shim" > "$shim/wget"; chmod +x "$shim/wget"
        SECONDS=0
        held=$( {
            PATH="$shim:$PATH" topo github token & p=$!
            while [ ! -e "$shim/started" ]; do sleep 0.05; done
            kill -9 $p; wait $p; echo "topo $?"
        } 2>&1 )
        echo "answered in $SECONDS"
        echo "$held" | tail -1
        rm -rf "$shim"
        """, environment)
        let said = exit.output.split(separator: "\n").map(String.init)
        XCTAssertEqual(said.last, "topo 137", "the kill did not end topo: " + exit.output + exit.errors)
        let seconds = said.first.flatMap { Int($0.replacingOccurrences(of: "answered in ", with: "")) }
        XCTAssertNotNil(seconds, exit.output + exit.errors)
        XCTAssertLessThan(seconds ?? .max, 30, "a killed topo left something holding its caller's pipes: " + exit.output + exit.errors)
    }

    func testTheGhWrapperHandsTheTokenToGhAlone() async throws {
        let present = try await Guest.shared.run("/bin/sh", ["-c", "[ -e /usr/bin/gh ]"])
        try XCTSkipIf(present.status == 0, "this rootfs has a real gh; the stand-in would replace it")
        let fake = try await Guest.shared.run("/bin/sh", ["-c", "printf '#!/bin/sh\\necho \"token=${GH_TOKEN:-none} args=$*\"\\n' > /usr/bin/gh && chmod +x /usr/bin/gh"])
        XCTAssertEqual(fake.status, 0, fake.errors)
        let token = "gho_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let environment = try await startedGitHub(token: token)
        let wrapped = try await shell("gh api user; echo \"after=${GH_TOKEN:-unset}\"", environment)
        XCTAssertEqual(wrapped.output, "token=\(token) args=api user\nafter=unset\n", wrapped.errors)
        let own = try await shell("GH_TOKEN=mine gh auth status", environment)
        XCTAssertEqual(own.output, "token=mine args=auth status\n")

        await service?.stop()
        let none = try await startedGitHub(token: nil)
        // A login of the guest's own (`gh auth login`, `hosts.yml`) is never reached: gh is not run.
        let unconnected = try await shell("gh api user; echo \"status=$?\"", none)
        XCTAssertEqual(unconnected.output, "status=1\n", "gh ran without the app's token")
        XCTAssertTrue(unconnected.errors.contains("not connected"), unconnected.errors)
        _ = try await Guest.shared.run("/bin/rm", ["-f", "/usr/bin/gh"])
    }

    /// A body the guest writes on GitHub ends with the mark, once, however it was given, and every
    /// other argument reaches gh as it was; anything but the four subcommands reaches it whole.
    /// The stand-in replaces the wrapper's `/usr/bin/gh` and writes each argument with its length,
    /// so a newline inside one argument and two arguments read differently.
    func testTheGhWrapperSignsWhatItWrites() async throws {
        let present = try await Guest.shared.run("/bin/sh", ["-c", "[ -e /usr/bin/gh ]"])
        try XCTSkipIf(present.status == 0, "this rootfs has a real gh; the stand-in would replace it")
        let fake = try await Guest.shared.run("/bin/sh", ["-c", """
        cat > /usr/bin/gh <<'EOF'
        #!/bin/bash
        export LC_ALL=C
        for a; do printf '%d:%s;' "${#a}" "$a"; done
        EOF
        chmod +x /usr/bin/gh
        """])
        XCTAssertEqual(fake.status, 0, fake.errors)
        let environment = try await startedGitHub(token: "gho_test")
        func argv(_ arguments: String...) -> String { arguments.map { "\($0.utf8.count):\($0);" }.joined() }
        func signed(_ body: String) -> String { body + "\n\n" + GuestTools.bodyMark }
        let awkward = #"a "q" $x \\ 'single' -lead"#
        let cases: [(String, String)] = [
            ("gh pr comment 5 --body 'it held'", argv("pr", "comment", "5", "--body", signed("it held"))),
            ("gh issue create --title t -b x", argv("issue", "create", "--title", "t", "--body", signed("x"))),
            ("gh issue comment 3 --body=yo", argv("issue", "comment", "3", "--body", signed("yo"))),
            ("gh pr create --title -b --body \(shellQuoted(awkward)) --base main",
             argv("pr", "create", "--title", "-b", "--body", signed(awkward), "--base", "main")),
            ("gh pr comment 5 --body $'one\\ntwo'", argv("pr", "comment", "5", "--body", signed("one\ntwo"))),
            ("printf 'kept\\n\\n' > /tmp/b.md && gh pr create -F /tmp/b.md; rm -f /tmp/b.md",
             argv("pr", "create", "--body", signed("kept\n\n"))),
            ("printf 'kept\\n' > /tmp/b.md && gh issue comment 2 --body-file=/tmp/b.md; rm -f /tmp/b.md",
             argv("issue", "comment", "2", "--body", signed("kept\n"))),
            ("printf 'piped\\n\\n' | gh pr comment 1 --body-file -", argv("pr", "comment", "1", "--body", signed("piped\n\n"))),
            ("gh pr comment 1 --body \(shellQuoted(signed("again") + "\n"))", argv("pr", "comment", "1", "--body", signed("again") + "\n")),
            ("gh issue create -t x -- -b y", argv("issue", "create", "-t", "x", "--", "-b", "y")),
            ("gh pr new --body x", argv("pr", "new", "--body", signed("x"))),
            ("gh issue new --body x", argv("issue", "new", "--body", signed("x"))),
            ("gh issue create --attach -b -b x", argv("issue", "create", "--attach", "-b", "--body", signed("x"))),
            // A mark anywhere in the body is the mark: the body is not signed twice.
            ("gh pr comment 1 --body 'a <!-- topo --> b'", argv("pr", "comment", "1", "--body", "a <!-- topo --> b")),
            // gh's own flags before or between the two words do not hide the command.
            ("gh --repo a/b pr comment 5 --body x", argv("--repo", "a/b", "pr", "comment", "5", "--body", signed("x"))),
            ("gh pr --repo a/b comment 5 -b x", argv("pr", "--repo", "a/b", "comment", "5", "--body", signed("x"))),
            ("gh pr create -dt --body --body y", argv("pr", "create", "-dt", "--body", "--body", signed("y"))),
            // A body file with attachments goes as given, unsigned: gh finds its images from the file's directory.
            ("printf 'see ./a.png\\n' > /tmp/b.md && gh issue create -F /tmp/b.md --attach a.png; rm -f /tmp/b.md",
             argv("issue", "create", "-F", "/tmp/b.md", "--attach", "a.png")),
            // An empty body that creates an issue or PR is the mark alone: it is still Topo's.
            ("gh issue create --title t --body ''", argv("issue", "create", "--title", "t", "--body", GuestTools.bodyMark)),
            ("printf '\\n' > /tmp/b.md && gh pr create -F /tmp/b.md; rm -f /tmp/b.md", argv("pr", "create", "--body", GuestTools.bodyMark)),
            // An empty comment stays empty, for gh to judge, rather than becoming a comment of only the mark.
            ("gh pr comment 1 --body ''", argv("pr", "comment", "1", "--body", "")),
            // No body, or one in a joined short form, reaches gh as given, unsigned.
            ("gh pr create --fill", argv("pr", "create", "--fill")),
            ("gh pr comment 1 -bTEXT", argv("pr", "comment", "1", "-bTEXT")),
            ("gh pr comment 1 -FFILE", argv("pr", "comment", "1", "-FFILE")),
            ("gh pr create -db x", argv("pr", "create", "-db", "x")),
            // A flag left without its value reaches gh as it was, for gh to refuse.
            ("gh pr comment 1 --body", argv("pr", "comment", "1", "--body")),
            ("gh pr comment 1 -F", argv("pr", "comment", "1", "-F")),
            // A token the caller set is honoured, and what it writes is signed all the same.
            ("GH_TOKEN=mine gh pr comment 1 --body x", argv("pr", "comment", "1", "--body", signed("x"))),
            // Not one of the four: the same flags mean other things there, and nothing is added.
            ("gh pr edit 1 --body x", argv("pr", "edit", "1", "--body", "x")),
            ("gh pr review 1 -b x", argv("pr", "review", "1", "-b", "x")),
            ("gh release create v1 -F notes.md", argv("release", "create", "v1", "-F", "notes.md")),
            ("gh api repos/a/b/issues -F body=x", argv("api", "repos/a/b/issues", "-F", "body=x")),
        ]
        for (command, expected) in cases {
            let exit = try await shell(command, environment)
            XCTAssertEqual(exit.output, expected, command + "\n" + exit.errors)
        }
        let unreadable = try await shell("gh pr comment 1 -F /tmp/no-such-body.md; echo \"status=$?\"", environment)
        XCTAssertEqual(unreadable.output, "status=1\n", "gh ran with a body it could not read")
        XCTAssertTrue(unreadable.errors.contains("/tmp/no-such-body.md"), unreadable.errors)
        // An inline body with a body file is refused, as gh refuses it, in every spelling.
        for both in ["gh pr comment 1 --body x --body-file /tmp/b.md", "gh issue create -bX -F /tmp/b.md", "gh pr create --body-file=- --body=y"] {
            let refused = try await shell("echo z > /tmp/b.md; \(both) < /dev/null; echo \"status=$?\"; rm -f /tmp/b.md", environment)
            XCTAssertEqual(refused.output, "status=1\n", both)
            XCTAssertTrue(refused.errors.contains("specify only one of"), both + "\n" + refused.errors)
        }
        _ = try await Guest.shared.run("/bin/rm", ["-f", "/usr/bin/gh"])
    }

    private func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The wrapper and the helper say which of the three it was — not connected, the keychain
    /// unreadable (both the app's own words, status 1), or the app not answering (status 3) —
    /// with the status `topo` gave.
    func testTheShimsSayWhyAndWithWhichStatus() async throws {
        let present = try await Guest.shared.run("/bin/sh", ["-c", "[ -e /usr/bin/gh ]"])
        try XCTSkipIf(present.status == 0, "this rootfs has a real gh; the stand-in would replace it")
        let fake = try await Guest.shared.run("/bin/sh", ["-c", "printf '#!/bin/sh\\necho ran\\n' > /usr/bin/gh && chmod +x /usr/bin/gh"])
        XCTAssertEqual(fake.status, 0, fake.errors)
        let helper = "printf 'protocol=https\\nhost=github.com\\n\\n' | git-credential-topo get"
        let cases: [(String, String, [String])] = [
            ("not connected", "GitHub is not connected\n", ["GitHub is not connected", "status 1"]),
            ("keychain", "The GitHub connection could not be read from the keychain: -25308\n",
             ["could not be read from the keychain", "status 1"]),
        ]
        for (name, unconnected, said) in cases {
            let environment = try await startedGitHub(token: nil, unconnected: unconnected)
            let gh = try await shell("gh api user", environment)
            XCTAssertEqual(gh.output, "", "\(name): gh ran without the app's token")
            let credential = try await shell(helper, environment)
            XCTAssertEqual(credential.output, "", name)
            for words in said {
                XCTAssertTrue(gh.errors.contains(words), "\(name), gh: \(gh.errors)")
                XCTAssertTrue(credential.errors.contains(words), "\(name), helper: \(credential.errors)")
            }
            XCTAssertFalse(gh.errors.contains("status 0"), gh.errors)
            await service?.stop()
        }
        let gone = try await startedGitHub(token: "gho_x")
        await service?.stop()
        let gh = try await shell("gh api user; echo \"status=$?\"", gone)
        XCTAssertEqual(gh.output, "status=3\n", "gh ran without the app's token")
        XCTAssertTrue(gh.errors.contains("did not answer") && gh.errors.contains("status 3"), gh.errors)
        XCTAssertFalse(gh.errors.contains("not connected"), gh.errors)
        _ = try await Guest.shared.run("/bin/rm", ["-f", "/usr/bin/gh"])
    }

    /// SIGTERM ends a program at the FIFO it is opening, whenever it lands: the
    /// writer `topo` waits for is such a program when the app does not answer. Each try signals
    /// the writer as it goes into the open, where the host's one wake can be lost
    /// (`patches/ish/0020-fifo-open-signal.patch`): about one try in 200 with sixteen going at
    /// once, and far fewer with one. A lost wake holds `wait` for good, past the call's bound;
    /// the tries stop at 30 s, so a slow machine makes fewer of them.
    func testSigtermEndsAProgramGoingIntoAFifosOpen() async throws {
        let exit = try await Guest.shared.run("/bin/bash", ["-c", """
        d="$(mktemp -d)"; cd "$d"
        lane() {
            mkfifo f$1 ready$1; exec 3<>ready$1
            for ((i = 0; i < 250 && SECONDS < 30; i++)); do
                ( echo >&3; exec > f$1 ) & p=$!
                read -r -u3
                kill $p; wait $p 2>/dev/null
                s=$?; [ $s = 143 ] || echo "try $i: status $s"
            done
        }
        for ((n = 0; n < 16; n++)); do lane $n & done
        wait; echo "every one ended"; rm -rf "$d"
        """], environment: Guest.environment, within: .seconds(60))
        XCTAssertEqual(exit.output, "every one ended\n", exit.errors)
    }

    /// `topo` answers when the call has failed though its FIFO's writer takes no SIGTERM: bash
    /// swallows one that reaches a writer between its fork and its exec. The stand-in `busybox`
    /// ignores it, and the stand-in `wget` fails once that is so.
    func testTopoEndsAWriterThatTakesNoSigterm() async throws {
        let environment = try await startedGitHub(token: "gho_x")
        let exit = try await shell("""
        d="$(mktemp -d)"; export READY="$d/ready"
        printf '%s\n' '#!/bin/bash' "trap '' TERM" ': > "$READY"' 'shift 2' 'exec "$@"' > "$d/busybox"
        printf '%s\n' '#!/bin/bash' 'while [ ! -e "$READY" ]; do sleep 0.01; done' 'exit 1' > "$d/wget"
        chmod +x "$d/busybox" "$d/wget"
        PATH="$d:$PATH" topo github token; echo "status=$?"
        rm -rf "$d"
        """, environment)
        XCTAssertEqual(exit.output, "status=3\n", exit.errors)
        XCTAssertTrue(exit.errors.contains("did not answer"), exit.errors)
    }

    /// A `topo` ended by SIGTERM at any point of a call prints neither the service's token nor
    /// anything of the request on its standard output: the FIFO's writer writes only once it has
    /// opened the FIFO, which a `topo` ended first has removed.
    func testATerminatedTopoNeverPrintsTheRequest() async throws {
        let environment = try await startedGitHub(token: "gho_x")
        let exit = try await shell("""
        out="$(mktemp -d)"; n=0
        for i in $(seq 60); do
            d=$(( (i - 1) % 12 ))
            topo github token > "$out/$i" 2>/dev/null & p=$!
            [ "$d" -gt 0 ] && sleep "0.00$d"
            kill -TERM $p 2>/dev/null; wait $p 2>/dev/null
        done
        sleep 0.5
        grep -l -e "$TOPO_TOOLS_TOKEN" -e "$(printf github | base64)" "$out"/* 2>/dev/null | wc -l
        rm -rf "$out"
        """, environment)
        XCTAssertEqual(exit.output.trimmingCharacters(in: .whitespacesAndNewlines), "0",
                       "a terminated topo printed the request: " + exit.output + exit.errors)
    }

    /// A trace the caller's environment turns on reaches none of the three scripts: with
    /// `SHELLOPTS=xtrace` (on standard error, and with `BASH_XTRACEFD=1` on standard output) or a
    /// `set -x` in `BASH_ENV` (alone, and with `BASH_XTRACEFD=1`), `topo github token`, the
    /// credential helper and the `gh` wrapper (in front of a stand-in `gh`) print their answer and
    /// nothing else, and nothing at all on standard error, where GitHub's token and the service's
    /// were traced. The calls run under BusyBox `sh`, which reads none of the variables, so every
    /// line of trace would be one of the scripts'.
    func testATraceInTheEnvironmentPrintsNoToken() async throws {
        let token = "gho_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let environment = try await startedGitHub(token: token)
        let service = try XCTUnwrap(environment[ToolService.tokenVariable])
        let setup = try await Guest.shared.run("/bin/sh", ["-c", "f=$(mktemp) && echo 'set -x' > \"$f\" && echo \"$f\""])
        let traced = try XCTUnwrap(setup.output.split(separator: "\n").first.map(String.init), setup.errors)
        // The gh wrapper, as written, with its `gh` a stand-in in the home rather than
        // /usr/bin/gh, so the case runs whether or not the rootfs has gh.
        let real = "real=/usr/bin/gh\n"
        XCTAssertTrue(GuestTools.gh.contains(real), "the wrapper no longer names /usr/bin/gh; the stand-in would not be run")
        let wrapper = home.appendingPathComponent("trace-gh/wrapper/gh")
        let standIn = home.appendingPathComponent("trace-gh/real-gh")
        try FileManager.default.createDirectory(at: wrapper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(GuestTools.gh.replacingOccurrences(of: real, with: "real=\(point!)/trace-gh/real-gh\n").utf8).write(to: wrapper)
        try Data("#!/bin/sh\necho \"token=${GH_TOKEN:-none}\"\n".utf8).write(to: standIn)
        for url in [wrapper, standIn] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let calls: [(String, String)] = [
            ("topo github token", token + "\n"),
            ("printf 'protocol=https\\nhost=github.com\\n\\n' | git-credential-topo get", "username=samdu\npassword=\(token)\n"),
            ("gh api user", "token=\(token)\n"),
        ]
        let traces: [(String, [String: String])] = [
            ("SHELLOPTS=xtrace", ["SHELLOPTS": "xtrace"]),
            ("SHELLOPTS=xtrace BASH_XTRACEFD=1", ["SHELLOPTS": "xtrace", "BASH_XTRACEFD": "1"]),
            ("BASH_ENV with set -x", ["BASH_ENV": traced]),
            // The one in which only the writer's own guard keeps its trace out of the request:
            // `topo` has turned its tracing off, the writer's BASH_ENV turns it on again, and
            // after its `exec > "$1"` the trace would go into the FIFO.
            ("BASH_ENV with set -x, BASH_XTRACEFD=1", ["BASH_ENV": traced, "BASH_XTRACEFD": "1"]),
        ]
        for (name, trace) in traces {
            // The control: the guest's bash traces under this environment, so a clean call below
            // is the scripts turning it off and not a trace that never started.
            var probe = Guest.environment
            probe.merge(trace) { _, new in new }
            let armed = try await Guest.shared.run("/bin/bash", ["-c", "probe=1; :"], environment: probe)
            XCTAssertTrue((armed.output + armed.errors).contains("+ probe=1"), "\(name) traced nothing: " + armed.output + armed.errors)
            let plain = try await Guest.shared.run("/bin/sh", ["-c", "probe=1; :"], environment: probe)
            XCTAssertEqual(plain.output + plain.errors, "", "\(name): the guest's sh traces, so a call's trace is not only the scripts'")
            for (call, answer) in calls {
                var env = Guest.environment
                env.merge(environment) { _, new in new }
                env.merge(trace) { _, new in new }
                env["PATH"] = "\(point!)/trace-gh/wrapper:\(point!)/.topo/bin:" + (env["PATH"] ?? "")
                let exit = try await Guest.shared.run("/bin/sh", ["-c", call], environment: env)
                XCTAssertEqual(exit.output, answer, "\(name), \(call): " + exit.errors + " service: " + lines.text)
                XCTAssertEqual(exit.errors, "", "\(name), \(call) traced")
                XCTAssertFalse(exit.errors.contains(token), "\(name), \(call) traced GitHub's token: " + exit.errors)
                XCTAssertFalse(exit.errors.contains(service), "\(name), \(call) traced the service's token: " + exit.errors)
            }
        }
        _ = try await Guest.shared.run("/bin/rm", ["-f", traced])
    }

    func testTheGhWrapperWithNoGhSaysHowToInstallIt() async throws {
        let present = try await Guest.shared.run("/bin/sh", ["-c", "[ -e /usr/bin/gh ]"])
        try XCTSkipIf(present.status == 0, "this rootfs has gh")
        let exit = try await shell("gh api user", try await startedGitHub(token: "gho_x"))
        XCTAssertEqual(exit.status, 127)
        XCTAssertTrue(exit.errors.contains("apk add github-cli"), exit.errors)
    }

    /// `apple-doc` needs `jq`, the one thing the guest adds for it; without it the command says
    /// what to install and runs nothing, as the `gh` wrapper does.
    func testAppleDocWithNoJqSaysHowToInstallIt() async throws {
        let present = try await Guest.shared.run("/bin/sh", ["-c", "command -v jq"])
        try XCTSkipIf(present.status == 0, "this rootfs has jq")
        let exit = try await Guest.shared.run("/bin/sh", ["-c", "\(point!)/\(GuestTools.appleDocPath) backgroundtasks"])
        XCTAssertEqual(exit.status, 127)
        XCTAssertTrue(exit.errors.contains("apk add jq"), exit.errors)
        let usage = try await Guest.shared.run("/bin/sh", ["-c", "\(point!)/\(GuestTools.appleDocPath)"])
        XCTAssertEqual(usage.status, 2, usage.errors)
    }
}
