import Foundation
import TopoTools

@testable import Topo

/// A tool the test scripts: what it answers, how long it takes, and whether it checks for
/// cancellation before its effect. It counts every call and every effect.
final class CountingTool: Tool, @unchecked Sendable {
    let name: String
    let summary = "a tool the test counts"
    let usage = "anything"
    private let lock = NSLock()
    private var _calls: [[String]] = []
    private var _effects = 0
    var reply = ToolReply.ok("done\n")
    var delay: Duration?
    var calls: [[String]] { lock.withLock { _calls } }
    var effects: Int { lock.withLock { _effects } }

    init(_ name: String) { self.name = name }

    func run(_ arguments: [String]) async -> ToolReply {
        lock.withLock { _calls.append(arguments) }
        if let delay {
            try? await Task.sleep(for: delay)
            // What every phone tool does before its write (`HomeAccess.write`, `NotifyTool`).
            if Task.isCancelled { return PhoneTool.late }
        }
        lock.withLock { _effects += 1 }
        return reply
    }
}
