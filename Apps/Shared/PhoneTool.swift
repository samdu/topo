// The phone's and the hub's: the watch and the television compile this folder too and link no tool service.
#if canImport(TopoTools)
import Foundation
import os
import TopoCore
import TopoTools

/// What a phone tool's store throws when it cannot do what it was asked: the sentence the call
/// answers with.
struct ToolFailure: Error, Equatable {
    let text: String
    var status: Int32 = ToolReply.failed
    init(_ text: String, status: Int32 = ToolReply.failed) {
        self.text = text
        self.status = status
    }
}

/// A call that is not one the tool takes, said with the tool's usage after it.
struct Misuse: Error {
    let text: String
    init(_ text: String) { self.text = text }
}

/// The run every phone tool shares: the arguments read into a call first, so a call the tool does
/// not take is answered without asking anything; then the permission (asked on this call if it
/// never has been, `PermissionBroker`); then the store. A failure of the store is the tool's own
/// sentence, and anything else it throws is said as it is.
enum PhoneTool {
    static func run<Call>(_ authorizer: any Authorizer, broker: PermissionBroker, usage: String,
                          parse: () throws -> Call, perform: (Call) async throws -> ToolReply) async -> ToolReply {
        await run({ _ in authorizer }, broker: broker, usage: usage, parse: parse, perform: perform)
    }

    /// The same run for a tool whose calls do not all need its permission: `authorizer` answers
    /// the one the parsed call needs, or nil for a call that needs none, which then neither reads
    /// the permission nor asks for it.
    static func run<Call>(_ authorizer: (Call) -> (any Authorizer)?, broker: PermissionBroker, usage: String,
                          parse: () throws -> Call, perform: (Call) async throws -> ToolReply) async -> ToolReply {
        let call: Call
        do {
            call = try parse()
        } catch {
            return reply(to: error, usage: usage)
        }
        if let authorizer = authorizer(call), let refusal = await broker.admit(authorizer) { return refusal }
        // Cancelled is the service's bound passed while the prompt was up: the caller has been
        // told the call timed out, so it does nothing now, whatever the person chose. The choice
        // stands for the next call.
        guard !Task.isCancelled else { return late }
        do {
            return try await perform(call)
        } catch {
            return reply(to: error, usage: usage)
        }
    }

    /// What a cancelled call answers. Nobody reads it: the service answered status 4 at its bound.
    static let late = ToolReply(status: ToolReply.timedOut, text: "topo: cancelled at the bound; nothing was done\n")

    private static func reply(to error: any Error, usage: String) -> ToolReply {
        switch error {
        case let refusal as Arguments.Refusal: .usage("topo: \(refusal)\n\n\(usage)\n")
        case let misuse as Misuse: .usage("topo: \(misuse.text)\n\n\(usage)\n")
        case let failure as ToolFailure: ToolReply(status: failure.status, text: "topo: \(failure.text)\n")
        case is CancellationError: late
        default: .failed("topo: \(error.localizedDescription)\n")
        }
    }

    /// A date option, or a usage error naming it.
    static func date(_ text: String?, _ option: String) throws -> ToolDates.Reading? {
        guard let text else { return nil }
        guard let reading = ToolDates.read(text) else {
            throw ToolFailure("\(option) \(text) is not a date; write it as 2026-09-27, 2026-09-27T14:30 or 2026-09-27T14:30:00-07:00", status: ToolReply.usage)
        }
        return reading
    }

    /// One record a line, fields apart by ` | `, nothing where a field is empty. A field's own
    /// line breaks become spaces (`flat`), so a title of two lines is still one record's line.
    static func line(_ fields: [String?]) -> String { ToolLines.line(fields) }

    /// `text` on one line: each run of line breaks a space.
    static func flat(_ text: String) -> String { ToolLines.flat(text) }

    /// What `work` answers if it answers within `bound`, and nil at the bound otherwise (`Bounded.within`).
    static func within<T: Sendable>(_ bound: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await Bounded.within(bound, work)
    }

    static func lines(_ lines: [String], none: String) -> String { ToolLines.lines(lines, none: none) }
}

#endif
