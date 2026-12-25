// The hub's `topo activity`. It is in this folder and not the hub's own so that the phone's suite
// holds it: the hub's app has no tests.
#if canImport(TopoTools) && (os(iOS) || os(macOS))
import Foundation
import TopoCore
import TopoTools

/// `topo activity` on the hub (`docs/widgets.md`, *From the hub*). A start, a preview, the
/// listing and the taps are calls to the phone, which alone can do them; a preview's pictures come
/// back as `HubPreviews` places them. An update and an end are posts (`ActivityPost`):
/// judged here by the phone's own reader, saved for the phone, and applied when iOS next wakes Topo
/// there, so they need no phone awake and raise no alert.
struct HubActivityTool: Tool {
    let hub: DeviceID
    let database: any RecordDatabase
    /// Runs a call on the phone: `["activity", …]`.
    let phone: @Sendable ([String]) async -> ToolReply
    var now: @Sendable () -> Date = { Date() }
    /// How long a post waits here for the phone's own answer.
    var wait: TimeInterval = 10
    var interval: TimeInterval = 0.5
    /// How long iCloud is given to answer each request of the save.
    var bound: TimeInterval = 8

    let name = "activity"
    let summary = "a Live Activity on the phone's lock screen and in its Dynamic Island, moved from this Mac while the phone is locked"
    var usage: String {
        """
        topo activity                            every activity running on the phone, with its id (asks the phone)
        topo activity start SLOT JSON            start one and print its id: only while Topo is on the phone's screen
        topo activity preview SLOT JSON [--appearance light|dark]
                                                 the phone draws what start would send, one PNG a surface, into previews/
                                                 here: each picture's path and caption, and start's notes; nothing starts,
                                                 and Topo need not be on the phone's screen
        topo activity update ID JSON             new content: what the document carries replaces, the rest stands
        topo activity end ID [--dismiss now|default|DATE] [JSON]
                                                 end one, with a last document if given
        topo activity taps [SLOT]                the last taps on an activity's buttons (asks the phone)
        topo activity example                    a tracker, a countdown and a button: the quickest way to the shape

        An update and an end are saved to iCloud, and the phone applies them when iOS wakes Topo, locked or not.
        The answer is the phone's when it comes within \(Int(wait)) s, and otherwise says it is saved. iOS
        promises no wake and allows a few an hour. At each the phone reads the newest post; steps posted
        close together may not all be seen, so post a change and not every tick; and with no wake before the
        activity is over, the last is never shown. A Topo swiped away takes them only when it is next opened.
        For news the person must have, send topo notify too.
        An update over one the phone has not taken yet joins it; nothing follows an end it has
        not taken yet. An end is posted whatever its document: one that cannot be drawn is left out, with a note.
        A button is tapped on the phone and runs there, on the phone's own topo: a turn it sends is a message like
        any other, and a run names what topo --device iphone help lists.
        An activity started with a "poll" needs no update from you: while this Mac runs the mind it fetches the
        source every \(Int(ActivityWatcher.interval.components.seconds)) s and posts what changes, and its end, by the same rules. The source must answer this Mac.
        For the document itself: topo --device iphone help activity.
        """
    }

    func run(_ arguments: [String]) async -> ToolReply {
        switch (arguments.first, arguments.count) {
        case (nil, _), ("start", 3), ("preview", 3), ("preview", 5), ("taps", 1...2):
            return await phone(["activity"] + arguments)
        case ("example", 1):
            return .ok(ActivityExamples.text(now: now()) + "\n")
        case ("update", 3):
            switch judge(arguments[2]) {
            case .nothing(let status, let why, let notes):
                return ToolReply(status: status, text: "topo: the document \(why); nothing was posted\n" + Self.lines(notes))
            case .document(let json, let notes): return await post(.update(json: json), for: arguments[1], notes: notes)
            }
        case ("end", 2...5):
            var rest = Array(arguments.dropFirst(2))
            var dismiss: String?
            if let flag = rest.firstIndex(of: "--dismiss") {
                guard flag + 1 < rest.count else { return Self.badDismiss }
                let word = rest[flag + 1]
                if !["now", "default"].contains(word) {
                    guard let date = ToolDates.read(word)?.date, date > now() else { return Self.badDismiss }
                    // Written with its offset: the phone may be in another zone.
                    dismiss = ToolDates.write(date)
                } else {
                    dismiss = word
                }
                rest.removeSubrange(flag...(flag + 1))
            }
            guard rest.count <= 1 else { return .usage("topo: end takes an id, --dismiss and at most one document\n") }
            guard let text = rest.first else { return await post(.end(dismiss: dismiss, json: nil), for: arguments[1], notes: []) }
            switch judge(text) {
            case .nothing(_, let why, let notes):
                // The end is what was asked for, and one not posted leaves the activity up. An empty
                // document is no fault in an end, as the phone's tool has it.
                let left = why == Self.empty ? [] : ["without its last document, which \(why)"]
                return await post(.end(dismiss: dismiss, json: nil), for: arguments[1], notes: left + notes)
            case .document(let json, let notes): return await post(.end(dismiss: dismiss, json: json), for: arguments[1], notes: notes)
            }
        default:
            return .usage("topo: activity takes nothing, start, preview, update, end, taps or example\n\n\(usage)\n")
        }
    }

    private static let badDismiss = ToolReply.usage("topo: --dismiss takes now, default or an ISO 8601 date and time still ahead\n")

    /// Nothing here can tell a phone asleep from one that will never read the post.
    static let unanswered = """
    saved; the phone has not said it took it. It does when iOS next wakes Topo, or when Topo is opened, and never if \
    the activity is already gone, the id is another's, or the phone's Topo is too old to read it. topo activity asks the \
    phone now, with an alert there if it is asleep

    """

    private enum Judged {
        case document(String, notes: [String])
        /// Nothing in it can be posted: the status an update answers with, and why.
        case nothing(Int32, why: String, notes: [String])
    }

    private static let empty = "carries nothing an activity takes"

    /// The document as the phone's reader takes it, less every top-level field it refused: a post is laid
    /// over one still waiting, where a refused field would put out a good one.
    private func judge(_ text: String) -> Judged {
        let reading = ActivityDocument.read(text, now: now(), update: true)
        if case .unreadable(let why) = reading.state {
            return .nothing(ToolReply.usage, why: why, notes: reading.notes)
        }
        let document = reading.document
        var notes = reading.notes
        var root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        if document.poll != nil { notes.append("poll is set at the start and stands; it was ignored") }
        let kept: [String: Bool] = ["tracker": document.tracker != nil, "tint": document.tint != nil, "until": document.until != nil,
                                    "relevance": document.relevance != nil, "families": document.familiesGiven]
        root = root.filter { kept[$0.key] ?? false }
        guard !root.isEmpty, let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return .nothing(ToolReply.refused, why: Self.empty, notes: notes)
        }
        // The attributes are the phone's to count: what is over the budget without them is over it.
        let bare = TopoActivityAttributes(slot: "", poll: nil, started: now())
        let fitted = ActivityPayload.fit(ActivityState(document, tracker: document.tracker), with: bare)
        guard fitted.state != nil else {
            return .nothing(ToolReply.refused, why: fitted.note ?? "is over the payload budget", notes: notes)
        }
        return .document(String(decoding: data, as: UTF8.self), notes: notes)
    }

    private func post(_ ask: ActivityPost.Ask, for id: String, notes: [String]) async -> ToolReply {
        // An id as ActivityKit writes one, kept to what a record's name holds; its form is the system's.
        guard (1...64).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return .usage("topo: \(id) is not an activity's id; topo activity lists them, and start prints one\n")
        }
        let posted: ActivityPost
        do {
            posted = try await ActivityPosts.post(ask, for: id, from: hub, in: database.answering(within: bound), now: now())
        } catch ActivityPosts.Failure.ending {
            return .failed("topo: \(id) has an end saved that the phone has not said it took; nothing follows it\n")
        } catch {
            return .failed("topo: iCloud did not confirm the post, which may or may not be saved; ask again\n")
        }
        if let zone = database as? any ZoneDatabase {
            let moment = now()
            Task { await ActivityPosts.sweep(in: zone, now: moment) }
        }
        let answer = await ActivityPosts.answer(to: posted, within: wait, interval: interval, in: database)
        Perf.mark("hub.activity.posted applied=\(answer != nil) \(answer?.evidence ?? "")")
        guard let answer else {
            let text = Self.unanswered + Self.lines(notes)
            return notes.isEmpty ? .ok(text) : .refused(text)
        }
        let status = Int32(answer.status ?? Int64(ToolReply.failed))
        return ToolReply(status: status == ToolReply.ok && !notes.isEmpty ? ToolReply.refused : status,
                         text: (answer.text ?? "") + Self.lines(notes))
    }

    private static func lines(_ notes: [String]) -> String { notes.map { "note: \($0)\n" }.joined() }
}
#endif
