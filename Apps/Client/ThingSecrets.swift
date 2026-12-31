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
    /// page may ask without end, and 1Password allows an account so many reads a day. Each one after
    /// that stands twice as long, to `most`.
    private let again: TimeInterval
    private static let most: TimeInterval = 600
    /// How long what an item is called is taken from here.
    private static let namesStand: TimeInterval = 3600
    private let now: @Sendable () -> Date
    private struct Held { var connection: String; var value: String; var at: Date; var wait: TimeInterval; var stale = false }
    private var values: [String: Held] = [:]
    private struct Asked: Hashable { var connection: String?; var arguments: [String] }
    private var named: [Asked: (names: Named, at: Date)] = [:]
    private var refused: [Asked: (words: String, until: Date, wait: TimeInterval)] = [:]
    /// Who waits on each run of `op` there is.
    private var waiting: [Asked: [UUID: CheckedContinuation<Void, Never>]] = [:]

    init(again: TimeInterval = 30, now: @escaping @Sendable () -> Date = { Date() }, connection: @escaping @Sendable () -> String? = { nil },
         secret: @escaping @Sendable ([String]) async -> ToolReply = { _ in .failed(SecretTool.notConnected) }) {
        (self.again, self.now, self.connection, self.secret) = (again, now, connection, secret)
    }

    func use(connection: @escaping @Sendable () -> String?, secret: @escaping @Sendable ([String]) async -> ToolReply) {
        (self.connection, self.secret) = (connection, secret)
    }

    /// The field `reference` names. One read before 1Password was disconnected, or under another
    /// login's connection, is not answered.
    func value(of reference: String) async throws -> String {
        let connection = self.connection(), asked = Asked(connection: connection, arguments: ["get", reference])
        if let held = values[reference], held.connection == connection, !held.stale { return held.value }
        try await once(asked) { await self.read(reference, asked) }
        guard let held = values[reference], held.connection == connection, connection == self.connection() else { throw ThingRefusal(words: "1Password was disconnected") }
        return held.value
    }

    private func read(_ reference: String, _ asked: Asked) async {
        guard let value = await answer(asked)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            return refuse(asked, "what 1Password has at \(reference) is not one line of text, as a key is")
        }
        guard let connection = asked.connection, connection == self.connection() else { return }
        // The same one again is the one its address refused.
        let last = values[reference].flatMap { $0.connection == connection && $0.value == value ? $0 : nil }
        values[reference] = Held(connection: connection, value: value, at: now(), wait: last.map { min($0.wait * 2, Self.most) } ?? again)
        refused[asked] = nil
    }

    /// What `reference`'s vault, item and field are called, with none of the item's values. It
    /// throws for an item the connection does not reach, so the person is not asked about one.
    func names(of reference: String) async throws -> Named {
        let parts = reference.dropFirst(5).split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { throw ThingRefusal(words: "\(reference) is no reference to a field") }
        let asked = Asked(connection: connection(), arguments: ["show", parts[1], parts[0]])
        if named[asked].map({ now().timeIntervalSince($0.at) >= Self.namesStand }) ?? true {
            named[asked] = nil
            try await once(asked) { await self.look(parts, asked) }
        }
        guard var names = named[asked]?.names, asked.connection == connection() else { throw ThingRefusal(words: "1Password was disconnected") }
        names.field = parts[2].replacingOccurrences(of: "/", with: " › ")
        return names
    }

    private func look(_ parts: [String], _ asked: Asked) async {
        guard let said = await answer(asked), asked.connection != nil, asked.connection == connection() else { return }
        // `item`, its id, its title, its category and its vault (`SecretTool.Item.lines`).
        let line = said.split(whereSeparator: \.isNewline).first.map { String($0).components(separatedBy: " | ") } ?? []
        guard line.count >= 4, line[0] == "item", line[1] == parts[1] else { return refuse(asked, "1Password answered something unreadable") }
        // A name with the separator in it cannot be told from its neighbours, so all of it is shown.
        named[asked] = (line.count > 5 ? Named(vault: parts[0], item: line[2...].joined(separator: " | "), field: "")
            : Named(vault: line[line.count - 1], item: line.count == 5 ? line[2] : parts[1], field: ""), now())
        refused[asked] = nil
    }

    /// Runs `work` for the first that asks, for all that ask while it runs, and throws the refusal
    /// there is after it. One called off leaves at once, and the run goes on: what it finds is there
    /// for the next, so a page that waits less long than `op` takes still comes to be answered.
    private func once(_ asked: Asked, _ work: @escaping @Sendable () async -> Void) async throws {
        if waiting[asked] == nil {
            if let refusal = refused[asked], refusal.until > now() { throw ThingRefusal(words: refusal.words) }
            waiting[asked] = [:]
            Task {
                await work()
                waiting.removeValue(forKey: asked)?.values.forEach { $0.resume() }
            }
        }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { one in
                if Task.isCancelled || waiting[asked] == nil { one.resume() } else { waiting[asked]?[id] = one }
            }
        } onCancel: {
            Task { await self.leave(asked, id) }
        }
        try Task.checkCancellation()
        if let refusal = refused[asked] { throw ThingRefusal(words: refusal.words) }
    }

    private func leave(_ asked: Asked, _ id: UUID) { waiting[asked]?.removeValue(forKey: id)?.resume() }

    /// One `topo secret`, or nil with its refusal kept.
    private func answer(_ asked: Asked) async -> String? {
        let reply = await secret(asked.arguments)
        guard reply.status != ToolReply.ok else { return reply.text }
        refuse(asked, "1Password did not give the key: " + String(ToolLines.flat(reply.text).prefix(300)))
        return nil
    }

    private func refuse(_ asked: Asked, _ words: String) {
        let wait = refused[asked].map { min($0.wait * 2, Self.most) } ?? again
        refused[asked] = (words, now().addingTimeInterval(wait), wait)
    }

    /// Has it read again the next time, for one the address refused: it may have been changed. One
    /// just read is as 1Password has it.
    func forget(_ reference: String) {
        if let held = values[reference], now().timeIntervalSince(held.at) >= held.wait { values[reference]?.stale = true }
    }

    /// Everything read, to be hidden where the app keeps text (`GuestResident.secrets`).
    var held: [String] { values.values.map(\.value) }
}
#endif
