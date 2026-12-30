#if os(iOS)
import Foundation
import Observation
import TopoCore

/// The person's next turn, at the end of the transcript: what is written in the row, whether the
/// keyboard has it, and the nonce of the turn those words are on their way under.
///
/// It is a type of its own rather than the chat screen's own state because what the row holds
/// outlives the screen. Words said and not yet in the log survive the app being killed, in the
/// harness's line, and the chat that comes back is a fresh screen with fresh state: the row it
/// draws is resumed from that line (`resume(from:)`) so it is the row the turn was sent from,
/// with the words still in it and the way back from them still offered. That is also why the
/// rules about those words live here and not in a view — the row draws the words being sent,
/// until they land or are taken back, so `edit(_:in:)` refuses a landed turn's words while a turn
/// is on its way.
@MainActor
@Observable
final class NextTurn {
    /// What is written in the row: typed, heard by the microphone, or a landed turn's words taken
    /// back to be changed.
    var text = ""
    /// The keyboard is up, so the row has it. The control on the glass raises it and the keyboard
    /// going down by itself lowers it, so it is written from both ends.
    var typing = false
    /// The chat is on the screen, and not behind the Things: nothing brings its keyboard up while it is not.
    var isShown = true
    /// The nonce of the turn the row's words were said under, while they are on their way. Nil
    /// when nothing in the row has been said.
    private(set) var sent: String?

    /// The row is holding a turn on its way: said, and not in the log. A turn whose reply failed
    /// is in the log like any other, so this ends with the words landing and not with the reply.
    func sending(in harness: Harness) -> Bool {
        guard let sent else { return false }
        return !harness.said(sent)
    }

    /// Puts what is written on the line and holds it in the row until it lands, and answers the
    /// nonce it went under. Nothing at all for a row holding nothing but space.
    @discardableResult
    func send(via harness: Harness) -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let nonce = harness.willSend(text)
        sent = nonce
        return nonce
    }

    /// The same for words the microphone heard: they stand in the row as the turn on its way
    /// rather than vanishing between the release and the log, so the bubble being written in is
    /// the bubble that lands.
    @discardableResult
    func send(heard: String, via harness: Harness) -> String? {
        guard !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        text = heard
        return send(via: harness)
    }

    /// What the microphone has heard so far, written into the row — unless the row is holding a
    /// turn on its way, whose words are the row's until it lands: a caption over them, or the
    /// nothing a silent release leaves, would be a row drawing something other than the turn it
    /// holds. Answers whether it was written.
    @discardableResult
    func caption(_ words: String) -> Bool {
        guard sent == nil else { return false }
        text = words
        return true
    }

    /// A spoken release that sends nothing — nothing heard, or a debug run keeping what was —
    /// takes its caption out of the row, and leaves a turn on its way as it is.
    func endCaption() {
        if sent == nil { text = "" }
    }

    /// The turn the row is holding has reached the log, so the row is done with it — answered, or
    /// answered by nothing, which are the same thing to the row: the words are said either way
    /// and a second send would be a second turn. Answers whether it was holding one.
    @discardableResult
    func clearIfLanded(in harness: Harness) -> Bool {
        guard let sent, harness.said(sent) else { return false }
        text = ""
        self.sent = nil
        return true
    }

    /// What the row takes back up when the chat appears: the oldest words on the line whose turn
    /// the read did not find in the log, under the nonce they were first said with, so an app
    /// killed with words on the line comes back to the row they were sent from rather than to an
    /// empty one — which is where the way back from a turn that never landed is offered, and
    /// where it is most needed.
    ///
    /// The oldest still owed, and not the head of the line: the head can be a turn that reached
    /// the log and lost its acknowledgement, which the retry settles without saying anything
    /// more, while a turn said behind it — the chat lets a second press append while one is in
    /// flight — is still owed and is what the row has to draw. Words already in the log belong to
    /// the transcript and not to the row, whichever entry they are.
    ///
    /// Nothing when nothing on the line is still owed, and nothing when the row already holds
    /// something, which is a screen that has not been away.
    @discardableResult
    func resume(from harness: Harness) -> Bool {
        guard sent == nil, text.isEmpty else { return false }
        guard let owed = harness.owed.first(where: { !harness.said($0.nonce) }) else { return false }
        text = owed.text
        sent = owed.nonce
        return true
    }

    /// The turns on their way that the row is not holding, oldest first, split by where they
    /// stand against the one it is: those said before it, drawn above the row, and those said
    /// after it, drawn below. Each is words on the line whose turn is not in the log, so each is
    /// drawn as a turn on its way until the log has it — the row holds one turn, and the
    /// microphone can put another on the line while it does, or a relaunch can find more than one
    /// owed. With nothing on its way in the row, every one is before it.
    func queued(in harness: Harness) -> (before: [QueuedTurn], after: [QueuedTurn]) {
        let replies = harness.replies
        let unlanded = harness.unlanded.enumerated().map { place, turn in
            QueuedTurn(text: turn.text, nonce: turn.nonce, margin: harness.margin(turn.nonce),
                       withdrawable: harness.canCancel(turn.nonce),
                       reply: replies[turn.nonce].map { UnsavedReply.turn($0, place: place) })
        }
        guard let sent, let held = unlanded.firstIndex(where: { $0.nonce == sent }) else {
            return (unlanded, [])
        }
        return (Array(unlanded[..<held]), Array(unlanded[unlanded.index(after: held)...]))
    }

    /// The guest's reply to the turn the row holds, while that turn is not in the log: drawn
    /// under the row.
    func answer(in harness: Harness) -> Turn? {
        guard let sent, !harness.said(sent), let reply = harness.replies[sent] else { return nil }
        return UnsavedReply.turn(reply, place: Int(Int32.max))
    }

    /// The replies iCloud is behind on whose person's turn did land, oldest first: drawn after
    /// the log's turns.
    func behind(in harness: Harness) -> [Turn] {
        let replies = harness.replies
        guard !replies.isEmpty else { return [] }
        return harness.turns.filter { $0.role == .person && replies[$0.nonce] != nil }.enumerated().map { place, person in
            UnsavedReply.turn(replies[person.nonce] ?? "", place: -1 - place)
        }
    }

    /// Holding one of the person's own landed turns puts its words back in the row, to be changed
    /// and said again; the log is append-only, so this edits what is said next and never the turn
    /// that was said. Refused while the row is holding a turn on its way: those words are the
    /// words being sent, and a row that drew something else would send one turn and show another.
    /// Answers whether it took them.
    @discardableResult
    func edit(_ turn: Turn, in harness: Harness) -> Bool {
        guard !sending(in: harness) else { return false }
        // The words as said: a spoken turn's mark is not the person's, and what is sent from the
        // row is typed.
        text = SpokenMark.words(in: turn.text)
        typing = true
        return true
    }

    /// Whether there is a way back from the turn the row is holding, which is what decides whether
    /// holding the row offers one. `withdraw` asks the log itself before it acts.
    func canWithdraw(in harness: Harness) -> Bool {
        guard let sent else { return false }
        return harness.canWithdraw(sent)
    }

    /// What the slot beside the row's turn on its way holds (`Harness.margin`).
    func margin(in harness: Harness) -> TurnMargin {
        guard let sent else { return .sending }
        return harness.margin(sent)
    }

    /// The margin's cancel: the turn the row is holding comes off the line, its words with it, so
    /// it is never sent. Answers the nonce taken back, or nothing when the log refused it — the
    /// row is then left holding the turn, as it was.
    func cancel(via harness: Harness) async -> String? {
        guard let nonce = sent, harness.canCancel(nonce) else { return nil }
        // Only while the row still holds these words: one that moved on to others while the log
        // was read — a spoken turn sent over them — keeps them on the line.
        guard await harness.withdraw(nonce, unsent: true, while: { self.sent == nonce }) else { return nil }
        // Nothing waits between the words coming off the line and this, but the row is only
        // cleared of the words it was cancelling.
        if sent == nonce {
            sent = nil
            text = ""
        }
        return nonce
    }

    /// The way back from a turn that never reached the log: the words come off the line and stay
    /// in the row to be changed, so what is said again is one turn under one nonce. Answers the
    /// nonce taken back — a turn nothing is coming for — or nothing when the log refused it.
    func withdraw(via harness: Harness) async -> String? {
        guard let nonce = sent, harness.canWithdraw(nonce) else { return nil }
        guard await harness.withdraw(nonce, while: { self.sent == nonce }) else { return nil }
        if sent == nonce {
            sent = nil
            // The log was read first, and they may have gone to the Things meanwhile.
            typing = isShown
        }
        return nonce
    }
}

/// A reply the guest wrote that the log does not hold, as something the transcript can draw.
enum UnsavedReply {
    /// No turn of the log's, so no device's sequence can name it; `place` keeps two apart.
    static func turn(_ text: String, place: Int) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("unsaved"), sequence: Int64(place)), parents: [], role: .assistant,
             text: text, at: Date(), nonce: "unsaved")
    }
}
#endif
