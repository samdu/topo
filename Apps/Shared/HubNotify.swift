// The hub's: the phone compiles this folder too, which is where its suite reads it.
#if canImport(TopoTools)
import Foundation
import TopoCore
import TopoTools

/// What the hub's `topo notify` sends (`AlertTool`): words alone, as a `RemoteAlert`, or a notice
/// with buttons, as a `Notice` iCloud draws in the notices' category. A notice's limits are the
/// push's (`docs/plans/notifications.md`, *How a notice travels*): what it cannot carry is refused,
/// never cut, so the person sees the whole of what was sent or the mind is told why not.
enum HubNotify {
    enum Send: Equatable {
        case alert(title: String, body: String)
        case notice(Notice)
    }

    /// The send the arguments make, or why they make none: a `Misuse` for a form the tool does
    /// not take, a `ToolFailure` for a notice that cannot travel.
    static func parse(_ arguments: [String], hub: DeviceID, at: Date,
                      makeID: () -> String = { Notice.prefix + UUID().uuidString.prefix(8).lowercased() }) throws -> Send {
        // Without a button the words are taken as they always were, whatever they look like.
        guard arguments.contains(where: { $0 == "--action" || $0.hasPrefix("--action=") }) else {
            guard (1...2).contains(arguments.count), !arguments[0].isEmpty else {
                throw Misuse("notify takes a title and a body, or the body alone")
            }
            return arguments.count == 2 ? .alert(title: arguments[0], body: arguments[1]) : .alert(title: "Topo", body: arguments[0])
        }
        let parsed: Arguments
        do {
            parsed = try Arguments(arguments, options: ["detail", "action"], flags: ["unlock"])
        } catch {
            throw Misuse("\(error)")
        }
        guard (1...2).contains(parsed.words.count), !parsed.words[0].isEmpty else {
            throw Misuse("notify takes a title and a body, or the body alone")
        }
        // The push's alert is the record's two fields, and an empty one is drawn as its format.
        let (title, body) = parsed.words.count == 2 ? (parsed.words[0], parsed.words[1]) : ("Topo", parsed.words[0])
        let actions = parsed.values["action"] ?? []
        let buttons = try actions.map { action in
            guard let button = NoticeButtons.button(action, unlock: parsed.flags.contains("unlock")) else {
                throw ToolFailure("--action \(action) is not ID:TITLE", status: ToolReply.usage)
            }
            return button
        }
        if let refusal = NoticeButtons.hubRefusal(buttons) { throw ToolFailure(refusal, status: ToolReply.usage) }
        let id = makeID()
        let lists = NoticeButtons(notice: id, buttons: buttons)
        let notice = Notice(notice: id, hub: hub, title: title, body: body, detail: parsed.options["detail"],
                            head: NoticeButtons.head(notice: id, hub: hub.rawValue), ids: lists.ids, titles: lists.titles, flags: lists.flags, at: at)
        if let refusal = notice.refusal { throw ToolFailure(refusal, status: ToolReply.usage) }
        return .notice(notice)
    }
}
#endif
