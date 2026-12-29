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

    /// Which connection there is now, its token and how many clears came before it: what was read is
    /// held under it, and is not used under another. Nil when there is none to use.
    private var connection: @Sendable () -> String?
    /// `topo secret` (`SecretTool.run`).
    private var secret: @Sendable (_ arguments: [String]) async -> ToolReply
    /// How long a refusal stands, and a value its address refused, before `op` is asked again: a
    /// page may ask without end, and 1Password allows an account so many reads a day.
    private let again: TimeInterval
    private struct Held { var connection: String; var value: String; var at = Date() }
    private var values: [String: Held] = [:]
    private struct Asked: Hashable { var connection: String?; var arguments: [String] }
    private var asking: [Asked: Task<ToolReply, Never>] = [:]
    private var refused: [Asked: (words: String, at: Date)] = [:]

    init(again: TimeInterval = 30, connection: @escaping @Sendable () -> String? = { nil },
         secret: @escaping @Sendable ([String]) async -> ToolReply = { _ in .failed(SecretTool.notConnected) }) {
        (self.again, self.connection, self.secret) = (again, connection, secret)
    }

    func use(connection: @escaping @Sendable () -> String?, secret: @escaping @Sendable ([String]) async -> ToolReply) {
        (self.connection, self.secret) = (connection, secret)
    }

    /// The field `reference` names. One read before 1Password was disconnected, or under another
    /// login's connection, is not answered.
    func value(of reference: String) async throws -> String {
        let connection = self.connection()
        if let held = values[reference], held.connection == connection { return held.value }
        values[reference] = nil
        let value = try await answer(["get", reference], connection).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ThingRefusal(words: "what 1Password has at \(reference) is not one line of text, as a key is")
        }
        guard let connection, connection == self.connection() else { throw ThingRefusal(words: "1Password was disconnected") }
        values[reference] = Held(connection: connection, value: value)
        return value
    }

    /// What `reference`'s vault, item and field are called, with none of the item's values. It
    /// throws for an item the connection does not reach, so the person is not asked about one.
    func names(of reference: String) async throws -> Named {
        let parts = reference.dropFirst(5).split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { throw ThingRefusal(words: "\(reference) is no reference to a field") }
        let said = try await answer(["show", parts[1], parts[0]], connection())
        // `item`, its id, its title, its category and its vault (`SecretTool.Item.lines`).
        let line = said.split(whereSeparator: \.isNewline).first.map { String($0).components(separatedBy: " | ") } ?? []
        guard line.count >= 4, line[0] == "item", line[1] == parts[1] else { throw ThingRefusal(words: "1Password answered something unreadable") }
        let field = parts[2].replacingOccurrences(of: "/", with: " › ")
        // A name with the separator in it cannot be told from its neighbours, so all of it is shown.
        guard line.count <= 5 else { return Named(vault: parts[0], item: line[2...].joined(separator: " | "), field: field) }
        return Named(vault: line[line.count - 1], item: line.count == 5 ? line[2] : parts[1], field: field)
    }

    /// One `topo secret`, once for all that ask it together.
    private func answer(_ arguments: [String], _ connection: String?) async throws -> String {
        let asked = Asked(connection: connection, arguments: arguments)
        if let refusal = refused[asked], refusal.at.timeIntervalSinceNow > -again { throw ThingRefusal(words: refusal.words) }
        refused[asked] = nil
        let task = asking[asked] ?? Task { [secret] in await secret(arguments) }
        asking[asked] = task
        let reply = await task.value
        if asking[asked] == task { asking[asked] = nil }
        guard reply.status == ToolReply.ok else {
            let words = "1Password did not give the key: " + String(ToolLines.flat(reply.text).prefix(300))
            refused[asked] = (words, Date())
            throw ThingRefusal(words: words)
        }
        return reply.text
    }

    /// Has it read again the next time, for one the address refused: it may have been changed. One
    /// just read is as 1Password has it.
    func forget(_ reference: String) {
        if let held = values[reference], held.at.timeIntervalSinceNow <= -again { values[reference] = nil }
    }

    /// Everything read, to be hidden where the app keeps text (`GuestResident.secrets`).
    var held: [String] { values.values.map(\.value) }
}
#endif
