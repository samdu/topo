#if os(iOS)
import Foundation
import TopoTools

/// The keys Things take from the person's 1Password, read by the app as a page first needs one and
/// held in memory alone. What is kept is that the person allowed it (`ThingKeys`, the reference in
/// the key's place).
actor ThingSecrets {
    static let shared = ThingSecrets()

    /// What a reference's ids are called, as 1Password has them, for the person to be asked by.
    struct Named: Equatable, Sendable {
        var vault: String
        var item: String
        var field: String
    }

    /// The connection's token, which what was read is held under: nil when there is none to use.
    private var token: @Sendable () -> String?
    /// `topo secret` (`SecretTool.run`).
    private var secret: @Sendable (_ arguments: [String]) async -> ToolReply
    private var values: [String: (token: String, value: String)] = [:]
    private struct Asked: Hashable { var token: String?; var arguments: [String] }
    private var asking: [Asked: Task<ToolReply, Never>] = [:]

    init(token: @escaping @Sendable () -> String? = { nil },
         secret: @escaping @Sendable ([String]) async -> ToolReply = { _ in .failed(SecretTool.notConnected) }) {
        (self.token, self.secret) = (token, secret)
    }

    func use(token: @escaping @Sendable () -> String?, secret: @escaping @Sendable ([String]) async -> ToolReply) {
        (self.token, self.secret) = (token, secret)
    }

    /// The field `reference` names. One read before 1Password was disconnected, or under another
    /// login's connection, is not answered.
    func value(of reference: String) async throws -> String {
        let token = self.token()
        if let held = values[reference], held.token == token { return held.value }
        values[reference] = nil
        let value = try await answer(["get", reference], token).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ThingRefusal(words: "what 1Password has at \(reference) is not one line of text, as a key is")
        }
        guard let token, token == self.token() else { throw ThingRefusal(words: "1Password was disconnected") }
        values[reference] = (token, value)
        return value
    }

    /// What `reference`'s vault, item and field are called, with none of the item's values. It
    /// throws for an item the connection does not reach, so the person is not asked about one.
    func names(of reference: String) async throws -> Named {
        let parts = reference.dropFirst(5).split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { throw ThingRefusal(words: "\(reference) is no reference to a field") }
        let said = try await answer(["show", parts[1], parts[0]], token())
        // `item`, its id, its title, its category and its vault (`SecretTool.Item.lines`).
        let line = said.split(whereSeparator: \.isNewline).first.map { String($0).components(separatedBy: " | ") } ?? []
        guard line.count >= 4, line[0] == "item", line[1] == parts[1] else { throw ThingRefusal(words: "1Password answered something unreadable") }
        let title = line[2..<(line.count - 2)].joined(separator: " | ")
        return Named(vault: line[line.count - 1], item: title.isEmpty ? parts[1] : title, field: parts[2].replacingOccurrences(of: "/", with: " › "))
    }

    /// One `topo secret`, once for all that ask it together.
    private func answer(_ arguments: [String], _ token: String?) async throws -> String {
        let asked = Asked(token: token, arguments: arguments)
        let task = asking[asked] ?? Task { [secret] in await secret(arguments) }
        asking[asked] = task
        let reply = await task.value
        if asking[asked] == task { asking[asked] = nil }
        guard reply.status == ToolReply.ok else {
            throw ThingRefusal(words: "1Password did not give the key: " + String(ToolLines.flat(reply.text).prefix(300)))
        }
        return reply.text
    }

    /// Has it read again the next time, for one the address refused: it may have been changed.
    func forget(_ reference: String) { values[reference] = nil }

    /// Everything read, to be hidden where the app keeps text (`GuestResident.secrets`).
    var held: [String] { values.values.map(\.value) }
}
#endif
