import Foundation

/// Claude Code fetched for a Mac that has none (`docs/hub.md`, *Claude Code on a Mac without
/// it*): Anthropic's own installer, downloaded whole and then run, which puts `claude` where the
/// mind already looks for it (`NativeBrain.Configuration.defaultClaude`) after checking the
/// binary against the release's manifest itself. Nothing is bundled and nothing is fetched while
/// an executable stands at that path, so a Mac with Claude Code keeps the one it has and its
/// own updater.
public struct ClaudeFetch: Sendable {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// The installer's script could not be downloaded.
        case download(String)
        /// What was downloaded is not the installer's script.
        case script(String)
        /// The installer exited with this code; the last line it wrote to stderr.
        case installer(Int32, String)
        /// The installer was not done within the bound, and was ended.
        case unfinished(Duration)
        /// An installer an earlier fetch started, in this hub or one before it, is still running.
        case another(Duration)
        /// The fetch's lock could not be opened or asked for.
        case lock(String)
        /// The installer said it was done and no executable stands at the path.
        case missing(String)

        public var description: String {
            switch self {
            case .download(let why): "the installer could not be downloaded: \(why)"
            case .script(let why): "what claude.ai sent is not the installer: \(why)"
            case .installer(let code, let said): "the installer exited \(code)" + (said.isEmpty ? "" : ": \(said)")
            case .unfinished(let bound): "the installer was not done within \(bound)"
            case .another(let patience): "an installer started earlier was still running after \(patience)"
            case .lock(let why): "the fetch's lock could not be taken: \(why)"
            case .missing(let path): "the installer finished and there is no claude at \(path)"
            }
        }
    }

    /// Anthropic's installer, as its setup page gives it.
    public static let script = URL(string: "https://claude.ai/install.sh")!
    /// The installer's channel: the release Anthropic calls stable, about a week behind the
    /// latest, since a mind nobody watches start should not be the first to meet a release.
    public static let channel = "stable"
    /// A download of some 200 MB and the install after it.
    public static let bound: Duration = .seconds(600)
    /// Where the script may be answered from: its own address, and the host that address sends
    /// a request on to (`downloads.claude.ai`, where the releases are).
    static let hosts: Set<String> = ["claude.ai", "downloads.claude.ai"]
    /// How long a fetch waits for an installer started earlier to end before it gives up.
    public static let patience: Duration = .seconds(30)
    /// The script is a few kilobytes; more than this is not it.
    static let largest = 1 << 20

    /// Whether a hub fetches at all: on the real store, for the path the installer fills. A run
    /// against nothing real, and a mind told another `claude` (`TOPO_HUB_CLAUDE`), fetch nothing.
    public static func applies(claude: URL, memory: Bool) -> Bool {
        !memory && claude.standardizedFileURL == NativeBrain.Configuration.defaultClaude.standardizedFileURL
    }

    /// Where the mind looks for `claude`.
    public var claude: URL
    /// The home the installer installs into: the person's.
    public var home: URL
    public var bound: Duration
    /// The one installer's lock (`run`): in the hub's folder (`MindHome.root`) of the home the
    /// installer installs into, so a fetch into a scratch home never takes the person's.
    public var lock: URL { home.appending(path: "Library/Application Support/Topo Hub/claude-fetch.lock") }
    public var patience: Duration = ClaudeFetch.patience
    /// The installer's script, whole.
    public var download: @Sendable () async throws -> Data
    /// The shell the script is run with, and its arguments before the script's path.
    public var shell: (executable: String, arguments: [String])
    /// Told the installer's process as it starts, for the suites.
    var started: @Sendable (MindProcess) -> Void = { _ in }

    public init(claude: URL = NativeBrain.Configuration.defaultClaude,
                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                bound: Duration = ClaudeFetch.bound,
                download: @escaping @Sendable () async throws -> Data = { try await ClaudeFetch.downloaded(from: ClaudeFetch.script) },
                shell: (executable: String, arguments: [String]) = ("/bin/bash", [])) {
        self.claude = claude
        self.home = home
        self.bound = bound
        self.download = download
        self.shell = shell
    }

    /// True while no executable stands where the mind looks for `claude`.
    public var isNeeded: Bool { !FileManager.default.isExecutableFile(atPath: claude.path) }

    /// Fetches Claude Code when there is none, and returns once an executable stands at the
    /// path. The script is run from a file written whole, never from a pipe, which would run
    /// whatever part of it arrived; the installer is ended, with everything it started, at the
    /// bound, when the task is cancelled, once its shell has exited, and by its watcher when this
    /// process dies under it (`MindProcess`'s lifeline).
    ///
    /// One installer runs at a time, whatever started the other: the fetch holds a lock
    /// (`flock`) on a file the installer inherits the descriptor of, so the lock stands until
    /// this fetch is done and every process the installer started has gone, a hub's death
    /// included. A fetch that finds it held waits `patience` for it and then fails; one that
    /// takes it asks again whether a `claude` stands, since the installer it waited for may
    /// have put one there.
    public func run() async throws {
        guard isNeeded else { return }
        let held = try await locked()
        defer { close(held) }
        guard isNeeded else { return }
        let script: Data
        do { script = try await download() } catch let failure as Failure { throw failure } catch {
            throw Failure.download(String(describing: error))
        }
        guard script.count <= Self.largest else { throw Failure.script("\(script.count) bytes") }
        guard script.starts(with: Array("#!/bin/bash".utf8)) else { throw Failure.script("no shell script") }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "topo-claude-fetch-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "install.sh")
        try script.write(to: file, options: .atomic)
        let process = try MindProcess(executable: shell.executable, arguments: shell.arguments + [file.path, Self.channel],
                                      environment: ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
                                      directory: home.path, lifeline: true, inheriting: [held])
        started(process)
        process.closeInput()
        // Set before the installer is ended at the bound, so its exit by that signal is not read
        // as its own.
        let ended = Flag()
        let status = await withTaskGroup(of: Int32?.self) { group in
            group.addTask { await process.exited() }
            group.addTask { [bound] in
                // Up at the bound, and at once when the fetch is cancelled: either way the
                // installer and what it started are ended here, which is what ends the other wait.
                if (try? await Task.sleep(for: bound)) != nil { ended.set() }
                guard !process.hasExited else { return nil }
                ended.set()
                _ = await process.terminate(grace: .seconds(1))
                return nil
            }
            var status: Int32?
            for await answer in group {
                status = status ?? answer
                group.cancelAll()
            }
            return status
        }
        // What the shell started and left behind is ended with it, in its group or not.
        _ = await process.terminate(grace: .seconds(1))
        try Task.checkCancellation()
        guard !ended.isSet, let status else { throw Failure.unfinished(bound) }
        // A wait status: the exit code, or 128 and the signal that ended it, as a shell says it.
        let code = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        guard code == 0 else {
            let said = process.stderrTail.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            throw Failure.installer(code, said)
        }
        guard !isNeeded else { throw Failure.missing(claude.path) }
    }

    /// The lock's descriptor, held: asked for without waiting, every 200 ms until `patience`.
    private func locked() async throws -> Int32 {
        do { try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true) } catch {
            throw Failure.lock(String(describing: error))
        }
        let descriptor = open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.lock("open: \(String(cString: strerror(errno)))") }
        let deadline = ContinuousClock.now + patience
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                close(descriptor)
                throw Failure.lock("flock: \(String(cString: strerror(code)))")
            }
            guard ContinuousClock.now < deadline else {
                close(descriptor)
                throw Failure.another(patience)
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch {
                close(descriptor)
                throw error
            }
        }
        return descriptor
    }

    /// Whether the script may be asked of, or answered from, `url`: https on one of Anthropic's
    /// two hosts.
    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host() else { return false }
        return hosts.contains(host)
    }

    /// Follows a redirect only to an address `allows` takes, so no hop of the chain is elsewhere.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            ClaudeFetch.allows(request.url) ? request : nil
        }
    }

    /// The script from Anthropic's address over https, whole, or a failure that says why.
    public static func downloaded(from url: URL) async throws -> Data {
        try await downloaded(from: url, configuration: .ephemeral)
    }

    static func downloaded(from url: URL, configuration: URLSessionConfiguration) async throws -> Data {
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        guard allows(url) else { throw Failure.download("\(url.host() ?? "no host") is not Anthropic's") }
        let (data, response) = try await URLSession(configuration: configuration).data(from: url, delegate: Redirects())
        guard let http = response as? HTTPURLResponse, allows(http.url) else {
            throw Failure.download("answered from \((response.url?.host()).map { "\($0), which is not Anthropic's" } ?? "nowhere")")
        }
        guard http.statusCode == 200 else { throw Failure.download("HTTP \(http.statusCode)") }
        return data
    }
}
