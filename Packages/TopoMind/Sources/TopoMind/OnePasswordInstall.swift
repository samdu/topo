import CryptoKit
import Foundation

/// 1Password's `op` for this Mac (`docs/hub.md`, *1Password on the hub*): 1Password's own macOS
/// build, the zip its install instructions fetch, pinned here by the zip's size and SHA-256 and by
/// the `op` inside it, which is checked again before every run. It is fetched the first time a
/// run needs it, into the hub's folder (`MindHome.root/op-cli/<version>/op`), which is on no path
/// the mind runs with. Nothing is taken from Homebrew or any other `op` on the Mac.
public struct OnePasswordPin: Sendable, Equatable {
    public var version: String
    /// The zip, at 1Password's own address.
    public var url: URL
    public var size: Int
    public var sha256: String
    /// The `op` inside it.
    public var binarySize: Int
    public var binarySHA256: String

    public init(version: String, url: URL, size: Int, sha256: String, binarySize: Int, binarySHA256: String) {
        self.version = version
        self.url = url
        self.size = size
        self.sha256 = sha256
        self.binarySize = binarySize
        self.binarySHA256 = binarySHA256
    }

    /// The same release as the phone's `op-cli` entry in `models.json` (a test holds the two
    /// together), hashed from 1Password's zips on 2026-12-05. Both builds are signed by AgileBits'
    /// Developer ID (2BUA8C4S2C) and notarised.
    public static let arm64 = OnePasswordPin(
        version: "2.41.1",
        url: URL(string: "https://cache.agilebits.com/dist/1P/op2/pkg/v2.41.1/op_darwin_arm64_v2.41.1.zip")!,
        size: 14_971_856, sha256: "2289771b68b521ee3dc1d63a013a6a1c5691e0c53e4c4fe79af8042b6ad3c7f5",
        binarySize: 44_996_768, binarySHA256: "0573e90e4acc018a481d15cc8ad1496a0896ae4f6a34d30bbff9c957d269fced")
    public static let x86_64 = OnePasswordPin(
        version: "2.41.1",
        url: URL(string: "https://cache.agilebits.com/dist/1P/op2/pkg/v2.41.1/op_darwin_amd64_v2.41.1.zip")!,
        size: 16_327_612, sha256: "e77fc9a8ebb23c176fed7c56ea6e4a7184d2b89957e9a5d9a2feb724e7e0574b",
        binarySize: 47_456_192, binarySHA256: "46bc48ce04f75ea6402608058630bd76a6f45c1ae008638f3a9f34f50e6d563a")

    /// This Mac's.
    public static var current: OnePasswordPin {
        #if arch(arm64)
        arm64
        #else
        x86_64
        #endif
    }
}

/// Installs `op` at its pin, once: concurrent runs share one fetch, and a run that stops waiting
/// (its request cancelled) leaves the fetch going for the next.
public actor OnePasswordInstall {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case download(String)
        /// What was downloaded, or what is in it, is not what the pin says.
        case pin(String)
        case unzip(String)

        public var description: String {
            switch self {
            case .download(let why): "1Password's op could not be downloaded: \(why)"
            case .pin(let why): "1Password's op is not the build Topo pins: \(why)"
            case .unzip(let why): "1Password's op could not be taken out of its zip: \(why)"
            }
        }
    }

    public static let shared = OnePasswordInstall()

    /// Where 1Password's zips are answered from.
    static let host = "cache.agilebits.com"

    /// `MindHome.root/op-cli`: one folder a version, every other version's removed once this one
    /// is in.
    public let directory: URL
    public let pin: OnePasswordPin
    private let download: @Sendable (URL) async throws -> Data
    private var installing: Task<URL, Error>?

    public init(directory: URL = MindHome.root.appending(path: "op-cli", directoryHint: .isDirectory),
                pin: OnePasswordPin = .current,
                download: @escaping @Sendable (URL) async throws -> Data = { try await OnePasswordInstall.downloaded(from: $0) }) {
        self.directory = directory
        self.pin = pin
        self.download = download
    }

    /// Where `op` stands once installed.
    public nonisolated var binary: URL {
        directory.appending(path: pin.version, directoryHint: .isDirectory).appending(path: "op")
    }

    /// `op` at its pin: checked where it stands, or fetched and checked. A caller cancelled while
    /// a fetch runs stops waiting at once, and the fetch goes on.
    public func ensure() async throws -> URL {
        let binary = binary
        let pin = pin
        // A binary at its pin whose mode was changed is made executable again rather than handed
        // to a spawn that would refuse it; one that cannot be is fetched again.
        if try await Self.off({
            try Self.matches(binary, size: pin.binarySize, sha256: pin.binarySHA256) && chmod(binary.path, 0o755) == 0        }) { return binary }
        let task: Task<URL, Error>
        if let installing {
            task = installing
        } else {
            let (directory, download) = (directory, download)
            task = Task { try await Self.install(pin, into: directory, binary: binary, download: download) }
            installing = task
            Task { _ = await task.result; self.finished(task) }
        }
        return try await Self.waiting(for: task)
    }

    private func finished(_ task: Task<URL, Error>) {
        if installing == task { installing = nil }
    }

    /// The task's answer, or a `CancellationError` as soon as the caller is cancelled.
    private static func waiting(for task: Task<URL, Error>) async throws -> URL {
        let once = Once<Result<URL, Error>>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                once.set { continuation.resume(with: $0) }
                Task { once.resume(await task.result) }
            }
        } onCancel: {
            once.resume(.failure(CancellationError()))
        }
    }

    /// Blocking work off the actor and the cooperative pool.
    static func off<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
        }
    }

    private static func install(_ pin: OnePasswordPin, into directory: URL, binary: URL,
                                download: @Sendable (URL) async throws -> Data) async throws -> URL {
        let zip: Data
        do { zip = try await download(pin.url) } catch let failure as Failure { throw failure } catch {
            throw Failure.download(String(describing: error))
        }
        guard zip.count == pin.size else { throw Failure.pin("the zip is \(zip.count) bytes, the pin \(pin.size)") }
        let digest = SHA256.hash(data: zip).hex
        guard digest == pin.sha256 else { throw Failure.pin("the zip's SHA-256 is \(digest)") }
        return try await off {
            let files = FileManager.default
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let scratch = directory.appending(path: ".install-\(UUID().uuidString)", directoryHint: .isDirectory)
            try files.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: scratch) }
            let file = scratch.appending(path: "op.zip")
            try zip.write(to: file)
            // Only `op`, as the phone's install takes it.
            let unzip = Process()
            unzip.executableURL = URL(filePath: "/usr/bin/unzip")
            unzip.arguments = ["-o", "-q", file.path, "op", "-d", scratch.path]
            unzip.environment = ["PATH": "/usr/bin:/bin"]
            let said = Pipe()
            unzip.standardError = said
            unzip.standardOutput = FileHandle.nullDevice
            unzip.standardInput = FileHandle.nullDevice
            try unzip.run()
            let words = said.fileHandleForReading.readDataToEndOfFile()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else {
                throw Failure.unzip("status \(unzip.terminationStatus): \(String(decoding: words, as: UTF8.self))")
            }
            let extracted = scratch.appending(path: "op")
            guard try matches(extracted, size: pin.binarySize, sha256: pin.binarySHA256) else {
                throw Failure.pin("the op in the zip is not the one pinned")
            }
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extracted.path)
            let folder = binary.deletingLastPathComponent()
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            // One rename on one volume: a run sees the old file or the whole new one.
            guard rename(extracted.path, binary.path) == 0 else {
                throw Failure.unzip("op could not be put in place: \(String(cString: strerror(errno)))")
            }
            for other in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            where other.lastPathComponent != pin.version && !other.lastPathComponent.hasPrefix(".install-") {
                try? files.removeItem(at: other)
            }
            return binary
        }
    }

    /// Whether `file` is there with this size and SHA-256, read in pieces.
    static func matches(_ file: URL, size: Int, sha256: String) throws -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.intValue == size else { return false }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var read = 0
        while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty {
            hash.update(data: piece)
            read += piece.count
        }
        return read == size && hash.finalize().hex == sha256
    }

    /// Follows a redirect only to 1Password's own host over https.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            OnePasswordInstall.allows(request.url) ? request : nil
        }
    }

    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https" else { return false }
        return url.host() == host
    }

    /// The zip from 1Password's address over https, whole.
    public static func downloaded(from url: URL) async throws -> Data {
        guard allows(url) else { throw Failure.download("\(url.host() ?? "no host") is not 1Password's") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        let (data, response) = try await URLSession(configuration: configuration).data(from: url, delegate: Redirects())
        guard let http = response as? HTTPURLResponse, allows(http.url) else {
            throw Failure.download("answered from \((response.url?.host()) ?? "nowhere"), which is not 1Password's")
        }
        guard http.statusCode == 200 else { throw Failure.download("HTTP \(http.statusCode)") }
        return data
    }
}

/// A resume made once, whichever of two comes first.
final class Once<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var resume: ((Value) -> Void)?
    private var early: Value?
    private var done = false

    func set(_ resume: @escaping (Value) -> Void) {
        let now = lock.withLock { () -> Value? in
            if done { return early }
            self.resume = resume
            return nil
        }
        if let now { resume(now) }
    }

    func resume(_ value: Value) {
        let target = lock.withLock { () -> ((Value) -> Void)? in
            guard !done else { return nil }
            done = true
            defer { self.resume = nil }
            if resume == nil { early = value }
            return resume
        }
        target?(value)
    }
}

extension SHA256.Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
