import Foundation
import TopoCore

/// `topo devices`, which the phone and the hub both serve: the devices on the Apple ID, each with
/// the build of Topo it runs. This device is first and its build is the running app's own, so it
/// is answered with iCloud away; another's is what its record said when it was last seen.
public struct DevicesTool: Tool {
    private let this: DeviceID
    private let facts: [String: String]
    private let devices: @Sendable () async throws -> [Device]

    public init(this: DeviceID, facts: [String: String] = BuildFacts.current, devices: @escaping @Sendable () async throws -> [Device]) {
        self.this = this
        self.facts = facts
        self.devices = devices
    }

    public let name = "devices"
    public let summary = "the person's devices and the build of Topo each runs, this one first"
    public let usage = """
    topo devices                        each device's kind, name, id and build of Topo (its number and the commit it
                                        was cut from), this device first, then last seen first

    Another device's build is the one it ran when it was last seen.

    """

    public func run(_ arguments: [String]) async -> ToolReply {
        guard arguments.isEmpty else { return .usage(usage) }
        let build = Self.build(facts[BuildFacts.buildVariable], commit: facts[BuildFacts.commitVariable])
        let all: [Device]
        do { all = try await devices() } catch {
            return .failed("this device\t\(this.rawValue)\t\(build)\n"
                + "topo: the other devices could not be read from iCloud: \(error)\n")
        }
        let mine = all.first { $0.id == this }
        let own = [mine?.kind.rawValue, mine?.name, this.rawValue, build, "this device"].compactMap(\.self)
        let others = all.filter { $0.id != this }.sorted { $0.seenAt > $1.seenAt }.map {
            [$0.kind.rawValue, $0.name, $0.id.rawValue, Self.build($0.build, commit: $0.commit),
             "seen \(ISO8601DateFormatter().string(from: $0.seenAt))"]
        }
        return .ok(([own] + others).map { $0.joined(separator: "\t") }.joined(separator: "\n") + "\n")
    }

    /// `build 524925 (4b1c2d3e5)`; the commit short, as a `Build` issue's title has it.
    static func build(_ build: String?, commit: String?) -> String {
        guard let build else { return "build unknown" }
        guard let commit else { return "build \(build) (no commit recorded)" }
        // A tree with changes no commit holds says so after the hash (`scripts/hub-dev-build.sh`).
        let parts = commit.split(separator: "-", maxSplits: 1)
        return "build \(build) (\(([String(parts[0].prefix(9))] + parts.dropFirst().map(String.init)).joined(separator: "-")))"
    }
}
