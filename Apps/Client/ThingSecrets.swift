#if os(iOS)
import Foundation
import TopoTools

/// The keys Things take from the person's 1Password, read by the app as a page first needs one and
/// held in memory alone. What is kept is that the person allowed it (`ThingKeys`, the reference in
/// the key's place).
actor ThingSecrets {
    static let shared = ThingSecrets()

    /// The connection's token, which what was read is held under: nil when there is none to use.
    private var token: @Sendable () -> String?
    private var read: @Sendable (_ reference: String) async -> ToolReply
    private var values: [String: (token: String, value: String)] = [:]
    private var reading: [String: Task<ToolReply, Never>] = [:]

    init(token: @escaping @Sendable () -> String? = { nil },
         read: @escaping @Sendable (String) async -> ToolReply = { _ in .failed(SecretTool.notConnected) }) {
        (self.token, self.read) = (token, read)
    }

    func use(token: @escaping @Sendable () -> String?, read: @escaping @Sendable (String) async -> ToolReply) {
        (self.token, self.read) = (token, read)
    }

    /// The field `reference` names. One read before 1Password was disconnected, or under another
    /// login's connection, is not answered.
    func value(of reference: String) async throws -> String {
        let token = self.token()
        if let held = values[reference], held.token == token { return held.value }
        values[reference] = nil
        let task = reading[reference] ?? Task { [read] in await read(reference) }
        reading[reference] = task
        let reply = await task.value
        if reading[reference] == task { reading[reference] = nil }
        guard reply.status == ToolReply.ok else {
            throw ThingRefusal(words: "1Password did not give the key: " + String(ToolLines.flat(reply.text).prefix(300)))
        }
        let value = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ThingRefusal(words: "what 1Password has at \(reference) is not one line of text, as a key is")
        }
        guard let token, token == self.token() else { throw ThingRefusal(words: "1Password was disconnected") }
        values[reference] = (token, value)
        return value
    }

    /// Has it read again the next time, for one the address refused: it may have been changed.
    func forget(_ reference: String) { values[reference] = nil }

    /// Everything read, to be hidden where the app keeps text (`GuestResident.secrets`).
    var held: [String] { values.values.map(\.value) }
}
#endif
