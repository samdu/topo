#if os(iOS)
import Foundation
import Observation
import TopoAuth
import TopoCore
import TopoTurn
import TopoUserland

/// The phone harness as the UI sees it: the transcript, the model setting, and one turn at a time.
/// The log is the shared CloudKit log, on the person's own Apple ID. What answers is the brain the
/// harness is made with: in the app, Claude Code in the guest (`standard`, over `GuestBridge`).
@MainActor
@Observable
final class Harness {
    static let modelKey = SharedModel.key

    private(set) var turns: [Turn] = []
    /// A read of the log has returned, with turns or with none: what the transcript draws is the
    /// log's rather than the empty page before the first read. A read that threw is not one, so a
    /// launch with no connection keeps this false until a read gets through.
    private(set) var hasRead = false
    /// The log as the last read that got through returned it, for the answering loop to judge a
    /// pass by; nil while there is no log yet, after a read that failed, and whenever `hasRead`
    /// is taken down.
    private var lastRead: Transcript?
    /// The last read was of the log's end alone (`TurnTail`): the history before it is still
    /// being read from iCloud, and every listing of the zone waits behind that.
    private var arriving = false
    /// The memory's pass begun while the history was arriving, until it ends.
    private var memoryPass: Task<Void, Never>?
    private(set) var notice: String?
    private(set) var busy = false
    /// The last failure, in words: what the chat's notice says.
    var error: String? { failure?.words }
    /// The last failure and what it came from, so a read that gets through takes down a read's
    /// failure and no other, whatever the words.
    private(set) var failure: Failure? {
        didSet { Self.noteFailure(from: oldValue, to: failure, since: &failureSince) }
    }
    @ObservationIgnored private var failureSince: ContinuousClock.Instant?

    /// When the chat's failure line was put up and taken down, in the `cloud` category, by what
    /// it came from: what iCloud answered is the line `RecordingDatabase` wrote before it. Never
    /// the line's words, which can carry what an error said.
    static func noteFailure(from old: Failure?, to new: Failure?, since: inout ContinuousClock.Instant?) {
        guard old?.source != new?.source || (old == nil) != (new == nil) else { return }
        let now = ContinuousClock.now
        let held = since.map { " after \(Int(($0.duration(to: now)) / .seconds(1))) s" } ?? ""
        switch (old, new) {
        case (nil, let new?): RecordingDatabase.log.notice("failure up: \(new.source)")
        case (let old?, nil): RecordingDatabase.log.notice("failure down: \(old.source)\(held)")
        case (let old?, let new?): RecordingDatabase.log.notice("failure now \(new.source), was \(old.source)\(held)")
        case (nil, nil): return
        }
        since = new == nil ? nil : now
    }

    struct Failure: Equatable {
        /// `sync` is iCloud behind a turn the guest already has: nothing failed for the person.
        /// `pass` is the answering pass's own, which the next pass that completes takes down.
        enum Source { case read, sync, pass, other }
        var words: String
        var source: Source = .other
    }
    /// Where the turn in flight is, in words, so a slow step is seen to be a step. Nil when idle.
    private(set) var status: String?
    /// A turn this device sent is open: from the moment its attempt begins, before iCloud or the
    /// guest has answered anything, until its reply is shown, it failed, or its words went into
    /// the log for another device to answer. It is what Topo on the glass is at work for when the
    /// guest has nothing to show yet. A failure closes it as the failure is put up, before
    /// whatever reads follow; a line stopped on a failure is not an open turn.
    private(set) var turnOpen = false
    /// A turn is on its way: words on the line the log does not have, or a turn this device is
    /// running (`turnOpen`). Words the log has, with no run of this device's open on them, are
    /// not — a reply shown, though they stay on the line through the reads and the memory's pass
    /// after it, a turn handed to the lease's holder, or one whose reply failed — which is
    /// Daphne's turn landed. What a press released now waits behind, so its release bleeps
    /// `queue` (`Speaker.sounded(release:)`).
    var turnOnItsWay: Bool { turnOpen || pending.contains { !said($0.nonce) } }
    /// The reply the guest is writing now, as far as it has got, drawn under the transcript
    /// before it is whole and before it is in the log: the words of every message of the turn
    /// so far, so what was said before a tool call stays while the tool runs and after. It is
    /// not a turn: it goes when the reply lands in the transcript and when the turn fails. The
    /// guest's own reply, or, while a hub answers a limb's turn of this device's and streams its
    /// reply (`streamed`), the hub's: one row, drawn the same way.
    var writing: String? { guestWriting ?? streamedWriting }
    /// What the guest has written of the turn it is answering (`writing`).
    private(set) var guestWriting: String?
    /// What a hub's mind has written of the reply to a limb's turn of this device's, as streamed
    /// over the nudge (`followHub`): the words of the first reply streamed whose turn the log
    /// holds no reply to yet. Provisional: the log's reply replaces it in the same moment it is
    /// shown, and it gives way once the log has gone on from the turn in any other way.
    private(set) var streamedWriting: String?
    /// The nonce of the person's turn whose stream `streamedWriting` draws: what the reply being
    /// written is laid out with, since the next turn's stream may already have begun.
    private(set) var streamedNonce: String?
    /// The replies hubs are streaming for this device's limb turns, oldest first, by the person's
    /// turn (`Streamed`); the first one with words whose turn the log holds no reply to and has not
    /// gone on from is what `streamedWriting` draws (`rowStream`).
    @ObservationIgnored private var streamed: [Streamed] = []
    /// Streams that gave way to this device's own answering and were read as they came: off the
    /// row already, their readers are told they ended once the next read of the log has offered
    /// whatever reply landed for them (`dropStreamed(endingAfterRead:)`).
    @ObservationIgnored private var streamsEnding: [Streamed] = []
    /// The guest's finished replies to words said on this device whose turns the log does not
    /// hold yet, by the person's nonce: iCloud is behind, and each is drawn under its words until
    /// the turn lands (`replies`).
    private(set) var unsaved: [String: String] = [:]
    /// The words the guest is on now that it was given ahead of their turn, by their nonce.
    private var hearing: String?
    /// The words given ahead whose guest turn has ended, and whether it ended in a reply.
    private var heardEnded: [String: Bool] = [:]
    /// Words given ahead that another device turned out to be the one to answer: what this
    /// device's guest wrote for them is not drawn, since the log's reply will be another's.
    private var answeredElsewhere: Set<String> = []
    /// The line being given to the guest ahead of its turns, entry after entry, in order.
    private var hearingLine: Task<Void, Never>?
    /// Moved when the lease says another device answers: a giving of the line begun before it
    /// gives nothing more.
    private var giving = 0
    /// The lease last answered that another device holds it: nothing on the line is given ahead
    /// until a turn here is this device's to answer again.
    private var handedBack = false
    /// The nonces in `unsaved` whose turns are saved and whose replies this device owes the log.
    private var owedAhead: Set<String> = []
    /// What `writing` is built from, a message at a time (`follow`).
    @ObservationIgnored private var words = ReplyWords()
    /// The spoken turn the guest is answering now, by its nonce, when it is one (`markSpoken`):
    /// whose reply the speaker may begin reading as it is written.
    private(set) var writingSpoken: String?
    /// What the reader was last handed of `writingSpoken`'s reply: everything it is handed after
    /// extends this, so a message's last sentence settled at its tool call is never taken back.
    @ObservationIgnored private var handed: String?
    /// The person's turn the guest was cut off answering, which is not asked again unless the
    /// person asks (`askAgain`). Nil when there is none.
    private(set) var unfinished: Turn?
    /// The unfinished turn's words as said, without a spoken turn's mark (`SpokenMark`), as the
    /// chat's Unfinished button and the diagnostics row show them.
    var unfinishedWords: String? { unfinished.map { SpokenMark.words(in: $0.text) } }
    /// The person's turns in the log whose reply failed on this device (a turn's or a pass's
    /// attempt), until the guest begins answering one, a reply to it is in the log, or the login
    /// ends. With `unfinished`, what `repliesStopped` draws as failed.
    private var replyFailed: Set<TurnRef> = []
    /// Told what the guest is doing while it answers: Topo on the glass follows it.
    var onGuest: (@MainActor (GuestActivity) -> Void)? {
        get { relay.handler }
        set { relay.handler = newValue }
    }
    private let relay: GuestRelay
    /// The tokens of context the last reply this phone asked for was written over, cached or not
    /// (`Reply.context`); nil until one has been answered here, and again after
    /// a sign-out, since the context was the last login's. A reply another primary wrote, or one found already in the log,
    /// says nothing of its context and leaves this as it was.
    private(set) var context: Int?
    /// Counts sign-outs, so a compaction that ends after one says nothing to the
    /// login after it.
    private var logins = 0
    /// A sign-out is waiting on the guest to forget: nothing is asked of the guest
    /// meanwhile, since what it would be asked under is a login on its way out.
    private(set) var leaving = 0
    /// The window of the model that answered last, as Claude Code reports it with a result; nil
    /// until one has, and after a sign-out.
    private(set) var window: Int?
    /// A compaction asked for here is waiting for the guest's turn to end, or running.
    private(set) var compacting = false
    /// What the last compaction asked for here came to (`Compaction.Outcome.words`).
    private(set) var lastCompaction: String?
    /// Told about every reply the log has brought, however it arrived: one this device wrote, or
    /// one another primary wrote that a pass read. One decision point for reading a reply aloud,
    /// rather than a view's observer, because behind the lock nothing is drawn and whether a
    /// SwiftUI body is evaluated is the framework's to decide.
    ///
    /// It answers whether it is done with that reply. A reply it could not take — the speaker
    /// refused it, a call still holding the session — is not recorded, so the next pass offers it
    /// again; every other reply, read aloud or not this screen's to read, is recorded and offered
    /// once.
    /// Told the reply to a spoken turn as the guest writes it: the reply so far, which each
    /// telling extends and none replaces, and the turn's nonce, then nil for the text once
    /// nothing more of it is coming — the reply landed (after
    /// `onReply` was offered it), or the turn failed.
    var onWriting: (@MainActor (String?, String) -> Void)?
    var onReply: (@MainActor (Turn) -> Bool)? {
        didSet {
            guard onReply != nil else { return }
            // A reply can land between the screen's first read of the log and the handler being
            // installed — the relaunch that sends what was owed takes a whole turn in that gap —
            // and it is still the one to read aloud, so what arrived unheard is offered now. Of
            // more than one owed reply only the newest is: a person coming back is owed the
            // answer to the last thing they said, not a backlog read at them, and each reply
            // spoken cuts off the one before it anyway. The older ones are done with here.
            for turn in owedAloud.dropLast() {
                spokenTurn(answeredBy: turn).map(answeredAloud)
                offered.insert(turn.ref)
            }
            turns.forEach(seen)
        }
    }
    /// Told every reply the log has brought, each time a read or a landing brings it, whatever
    /// the screen: the app's default widget follows the newest (`DefaultSurface`).
    var onLanded: (@MainActor (Turn) -> Void)?
    /// Told the nonce of a turn that ended in a failure rather than a reply, as it ends: no reply
    /// is coming for it, and the screen's error line is not a place to work out whose. Told too
    /// of a turn the guest finished while iCloud had not taken it, its reply read as it was
    /// written: nothing more is coming to wait for. Not called for a turn another primary is
    /// answering, whose reply is still on its way, unless the hub answering it streamed its reply
    /// and then said its answer ended without one (`ReplyFrame.cut`): a reply that comes later
    /// lands in the log as any does.
    var onTurnFailed: (@MainActor (String) -> Void)?
    /// Told the nonce of a turn that failed for the person — the attempt threw, or saving their
    /// words did — before what was drawn of its reply is dropped (`onWriting` with nil) and
    /// before `onTurnFailed`, so whoever reads the reply aloud knows the end it is hearing is a
    /// failure's; and told it once more, earlier, when the guest's turn ends with an error
    /// result while its reply is being read, before that reading is told the words have stopped
    /// (a guest that exited or went silent is not that end: its transcript may hold the reply).
    /// Not told of a turn another device answered (displaced, or not this device's to answer)
    /// or one the guest finished with iCloud behind, which end the same wait and are no failure;
    /// told of a limb's turn whose hub streamed its reply and then said its answer ended without
    /// one (`ReplyFrame.cut`), before the stream's reader is told the words stopped.
    var onTurnFailure: (@MainActor (String) -> Void)?
    /// What a hub's mind is doing on a turn this phone handed it, as its stream says
    /// (`ReplyFrame`): begun, thinking, a tool's name and file, a result gone back, and gone. For
    /// Topo on the glass alone; nothing of the guest's listens.
    var onHub: (@MainActor (GuestActivity) -> Void)?
    /// The tool calls and thoughts a hub's mind makes on a turn this phone handed it, for the
    /// transcript's work row (`TurnWork`), by the person's nonce of the turn the stream is for:
    /// the reply begun, each call's name and summary, each outcome and size, each thought's id,
    /// and the stream's end. The calls in full and the thoughts' text stay on the hub until asked
    /// for (`askHubStep`).
    var onHubWork: (@MainActor (_ nonce: String, _ work: HubWork) -> Void)?
    /// What a hub's stream says of its mind's work on a turn (`onHubWork`).
    enum HubWork: Equatable, Sendable {
        case began
        /// A call begun `at` characters into the reply's words (`WorkStep.at`).
        case call(id: String, name: String, summary: String, at: Int = 0)
        case result(id: String, ok: Bool, size: Int)
        /// A thought whole, by its id, and where in the reply's words so far it came (as a
        /// call's `at`); its text stays on the hub until asked for.
        case thought(id: String, at: Int = 0)
        case ended
    }
    /// What a hub answered when asked for one call in full (`askHubStep`).
    enum HubStepAnswer: Equatable, Sendable {
        case step(StepContent)
        /// The hub answered `no`: it keeps no such call (let go, its mind stopped or slept since,
        /// another lease, its streaming turned off, a hub built before the steps). For good.
        case gone
        /// No answer from the hub: not reached, busy, an answer it could not read, or no lease
        /// or way to ask. The line may ask again.
        case unreached
    }
    /// Asks the hub holding `lease` for one call in full of the reply it streamed for the turn
    /// under `mark` (`HubNudge.step`; the app sets it). Nil: no hub is asked.
    var askStep: (@Sendable (_ lease: Lease, _ mark: String, _ id: String) async -> HubStepAnswer)?
    /// The replies to spoken turns that no handler has taken, oldest first: what a relaunch finds
    /// owed, and what the install above reads the newest of.
    private var owedAloud: [Turn] {
        turns.filter { $0.role == .assistant && !offered.contains($0.ref) && spokenTurn(answeredBy: $0) != nil }
    }
    /// The refs a handler has taken, so a reply both paths see is offered once. Nothing is
    /// recorded while no handler stands, nor for a reply a handler could not take, which is what
    /// leaves those replies to be offered again.
    private var offered: Set<TurnRef> = []
    /// Turns said and not yet settled, oldest first: the head is the one in flight or the one
    /// that stopped the line, the rest wait behind it.
    var waiting: [String] { pending.map(\.text) }
    let device: DeviceID
    /// Whether this device is signed in to Claude, and so can run the mind; the app sets it before
    /// the first turn. One that cannot sends every turn to the log for another to answer.
    var runsMind: @Sendable () -> Bool = { true }

    private let database: RecordingDatabase
    private let log: TurnLog
    private let ensureZone: @Sendable () async throws -> Void
    /// Where the unsettled turns and the model setting are kept.
    private let defaults: UserDefaults
    private let shared: SharedModel
    /// What answers: the runner asks it, and the harness asks it what is unresolved.
    let brain: any Brain
    /// How the lease this harness makes waits between heartbeats.
    private let leaseSleep: @Sendable (TimeInterval) async throws -> Void
    /// How the answering loop waits between passes.
    private let pause: @Sendable (Duration) async throws -> Void
    /// The loops running (`answering(every:)`): two for a moment, when a login begins or ends over
    /// the chat and the next chat's loop starts before the last one's has ended.
    private var loops = 0
    private var answeringLoop: Bool { loops > 0 }
    /// The chat on screen, by number: one that ends clears what it put here only while it is
    /// still the newest (`beginChat`).
    private(set) var chat = 0
    /// How long a sign-out waits for the log to take what was said (`becomeClient`).
    var handOverBound: Duration = .seconds(5)
    /// The memory's mirror, where the loop is what drives it. Called at the top of every
    /// answering pass, before the log is read, so a revision written on another device reaches
    /// the folder within the interval with no push and no turn; and again after a reply is in
    /// the log, whoever's turn it answered — one this device typed or one a limb wrote — since
    /// that is where anything a turn leaves in the memory goes out from. Nil on a screen that is
    /// not answering.
    var onPass: (@MainActor () async -> Void)?
    /// Whether the app is in front, as the scene says (`TopoApp`): false until it has, since a
    /// Shortcut can send with no scene.
    var inFront = false { didSet { if !inFront { keepsLease = false } } }
    /// This device held the lease since the app last came to the front, so one that lapses is
    /// taken back (`keepLease`). One that lapsed while the app was away is not: nobody runs the
    /// mind then, and the next turn starts it in `ClaimOrder`'s order.
    private var keepsLease = false
    /// Set by `wake()`: the loop skips or ends its pause and runs the next pass now.
    private var woken = false
    /// The loop's pause in progress, which `wake()` cancels.
    private var sleeping: Task<Void, any Error>?
    /// `wake()` callers waiting for their pass to finish.
    private var wakers: [CheckedContinuation<Void, Never>] = []
    private var runner: TurnRunner?
    private var lease: PrimaryLease?
    private var writer: TurnWriter?
    /// A line for something that went right but not the usual way: the words went to another
    /// device's primary and the reply is on its way. Cleared by the next send.
    private(set) var info: String?
    private var inFlight: Task<Bool, Never>?
    /// The person's choice of model being said for the turn in flight, begun with it when this
    /// device last found another answering (`sayModel`).
    private var choiceSaid: Task<Void, Never>?
    /// The files limbs' turns name being sent for them (`sendAttachment`), each cancelled as its
    /// attempt ends and all of them by a sign-out.
    private var carrying: Set<Task<Void, Never>> = []
    /// How long a limb's turn waits for its file (`attachmentPatience`; a suite's is shorter).
    var attachmentBound: TimeInterval = Harness.attachmentPatience
    /// The answering passes running now, which a sign-out cancels as it cancels the turn in flight.
    private var passes: Set<Task<Void, Never>> = []
    /// Tells the hub that holds the lease that the log moved, and answers true once the hub's pass
    /// after it has ended (`HubNudge`, over the LAN; the app sets it, and it says no without trying
    /// while this phone has no local network access to ask with). Each piece of the reply the hub
    /// streams for the turn is handed to `frames` as it arrives, in order. Nil: no nudge, and the
    /// hub finds the turn by its poll or push as it always can.
    var nudge: (@Sendable (_ lease: Lease, _ mark: String, _ frames: @escaping @Sendable (ReplyFrame) async -> Void) async -> Bool)?
    /// The nudges waiting for their hub's answer, which a sign-out cancels.
    private var nudges: [UUID: Task<Void, Never>] = [:]
    /// Tells the hub that holds `lease` that the turn under `mark` is being saved now
    /// (`HubNudge.Coming`, on the nudge's channel), so the hub's pass gets ready while the save is
    /// out; the app sets it. It returns at once, having awaited nothing: nil when nothing can be
    /// sent without asking anything first (local network access not allowed), and otherwise a
    /// heads-up whose connection is made in a task of its own, with the key kept for the lease's
    /// epoch and no record read. It carries the lease and the turn's mark, never a word. Nil: no
    /// heads-up, and the nudge after the save is the hub's first word of the turn.
    var headsUp: (@MainActor (_ lease: Lease, _ mark: String) -> (any HubHeadsUp)?)?
    /// The bytes of the file a turn's words name (`AttachmentLine`), read from where this device
    /// keeps it (the guest's home, `ShareInbox.fileData`); the app sets it on the phone the guest
    /// lives on. A limb's turn that names one carries it to the device that answers
    /// (`sendAttachment`). Called off the main actor. Nil: no file is carried.
    var attachmentData: (@Sendable (AttachmentLine) async -> Data?)?
    /// The heads-up sent for words on the line, by their nonce, until the turn's save says what
    /// becomes of it (`nudgeHub`): its connection carries the nudge, or it is closed.
    private var comings: [String: any HubHeadsUp] = [:]
    /// The hub's lease this device last wrote a limb's turn under (`nudgeHub`), which a heads-up
    /// goes to. Cleared by a sign-out, and any turn that does not find a hub holding it.
    private(set) var hubLease: Lease?
    /// The timer of a turn left for a Mac to start the mind for (`answerIfNobodyDoes`).
    private var handOff: Task<Void, Never>?
    /// A limb's turns this device wrote for a hub to answer, by ref, with each turn's mark, until a
    /// read finds their reply: the reply's arrival is a mark of its own (`turn.limb.reply.shown`).
    private var limbTurns: [TurnRef: String] = [:]
    /// When each limb's turn still without its reply was handed to a hub.
    private var limbAsked: [TurnRef: Date] = [:]
    /// How long a hub is taken to be at work on a turn whose reply has not come.
    static let hubWorkBound: TimeInterval = 15 * 60
    /// Whether a hub is at work on a turn this phone sent: a limb's turn has no reply yet and was
    /// handed over within `hubWorkBound`. It does not ask the socket: a turn told by the heads-up
    /// or the nudge, or whose connection has gone, is the hub's to answer all the same, and its
    /// mind may ask this phone for a tool until it has.
    var hubAtWork: Bool {
        let now = Date()
        return limbAsked.values.contains { now.timeIntervalSince($0) < Self.hubWorkBound }
    }
    /// Called when a turn is handed to a hub, by either way of telling it: what watches for the
    /// hub's calls while `hubAtWork` starts here.
    var onHubTurn: (() -> Void)?
    /// Counts sign-outs. A pass or a loop begun under an earlier count belongs to a
    /// login that has gone: it shows nothing and writes nothing, and the loop ends.
    private var login = 0
    /// The life of the login every claim of the lease is made under: the app's own
    /// (`LoginLife.shared`), or a suite's.
    private let life: LoginLife
    /// Counts what makes a read of the log in flight say nothing of the log now: a sign-out
    /// and the mind moved here (`adopt`). A read begun under an earlier count lands on nothing.
    private var reads = 0

    /// The entry on the line an attempt is running on, set by `drain` before the attempt's task
    /// is made and cleared when it settles or at a sign-out. Nil while no attempt is
    /// running, which is also what a sign-out's writes of the line as a limb's (`becomeClient`) leave it: they
    /// are no drain's, so nothing on the line can be taken back while they run.
    private var attempting: String?
    /// How many attempts `drain` has begun: a withdrawal that reads the log refuses if one began
    /// while it read, since that read may predate the attempt's write.
    private var attemptsBegun = 0
    /// The entries whose last attempt failed for the person: it threw, or iCloud was behind and
    /// the guest's turn on the words ended with no reply. They stay marked through the attempts
    /// after, which fail the same way or end in the guest taking the words again (its turn on
    /// them beginning) or the turn settling; a withdrawal and a sign-out clear them.
    private var failedNonces: Set<String> = []
    /// Words the guest has begun on ahead of their turn, heard this launch or read off the
    /// ledger (`GuestBridge.givenAhead`): a cancel is not offered
    /// for them, since what the guest has received cannot be called back (`Brain.claim` is the
    /// word on it; this is the margin's view).
    private var givenAhead: Set<String> = []
    /// The ledger could not be read at the last look, so what the guest has is not known.
    private var givenAheadUnread = false
    /// Words taken off the line while the guest may still be writing for them: nothing more it
    /// writes for them is drawn or read.
    private var takenBack: Set<String> = []
    /// The words the guest holds as cut off ahead of their turn (`GuestBridge.cutOffAhead`, read
    /// with the guest's replies): it is not given them again unless the person asks, so nothing
    /// is coming for them. Read off the ledger, so a relaunch knows it too.
    private var cutOffAhead: Set<String> = []

    /// What the person said that is not settled yet, oldest first, each under the nonce it was
    /// first attempted with and written to disk before any attempt. So a relaunch after a lost
    /// acknowledgement sends the same words under the same nonce and gets the turn already
    /// written, and a turn said behind a long one survives the app being killed during it.
    private struct Outgoing: Codable, Equatable {
        var text: String
        var nonce: String
        /// Marked spoken (`markSpoken`) while on the line, set straight after the words are put on
        /// it and before anything sends; absent in an outbox written before the mark existed.
        var spoken: Bool?
        /// The Thing open as it was said; absent for none.
        var open: OpenThing?

        /// The words as they go to the log and to the guest ahead of their turn: the text, with
        /// the spoken mark ahead of it when it was said and its reply will be read aloud
        /// (`SpokenMark`), which is how every device that answers it knows. The row, the line's
        /// readers and the outbox keep the text alone. A typed turn's text that begins with the
        /// mark's form goes escaped (`SpokenMark.typed`).
        var logged: String { spoken == true ? SpokenMark.marked(text, open: open) : SpokenMark.typed(text, open: open) }
    }
    /// The Thing the person has open (`ThingsDesk`), which what they say in the chat is told with.
    var openThing: @MainActor () -> OpenThing? = { nil }
    private static let outboxKey = "topo.harness.outbox"
    /// Where this device stood with the lease when it last asked (`TurnRunner.Standing`), kept
    /// across launches: a phone that was the one answering hears a turn the moment it is said,
    /// before this launch has asked the lease anything.
    private static let standingKey = "topo.harness.standing"
    private var standing: TurnRunner.Standing {
        get { defaults.string(forKey: Self.standingKey).flatMap(TurnRunner.Standing.init(rawValue:)) ?? .unknown }
        set { defaults.set(newValue.rawValue, forKey: Self.standingKey) }
    }
    /// True when this launch could not reach iCloud to make its runner: the lease cannot be
    /// asked, so the guest is given what is said directly until a runner is made.
    private var unreached = false
    /// How long iCloud is given to answer, before a turn said by a launch with no runner yet is
    /// given to the guest regardless: the lease's own patience with a request.
    private let patience: Duration
    private static let spokenKey = "topo.harness.spoken"
    /// The most spoken turns kept waiting for a reply at once. A turn whose reply never comes
    /// would otherwise sit here for good; the oldest go first, and each is only a nonce.
    private static let spokenLimit = 20
    /// The nonces of turns said into the microphone whose replies have not been read aloud yet,
    /// oldest first. On disk, so a relaunch still knows that the reply to what was said before
    /// the app went away is an answer to something spoken: the words survive the relaunch in the
    /// outbox, and what makes them a spoken turn has to survive with them. Cleared per turn as
    /// its reply is read, and by a sign-out.
    private var spokenNonces: [String] = [] {
        didSet {
            if spokenNonces.isEmpty { defaults.removeObject(forKey: Self.spokenKey) }
            else { defaults.set(spokenNonces, forKey: Self.spokenKey) }
        }
    }
    private var pending: [Outgoing] = [] {
        didSet {
            if pending.isEmpty { defaults.removeObject(forKey: Self.outboxKey) }
            else { defaults.set(try? JSONEncoder().encode(pending), forKey: Self.outboxKey) }
        }
    }
    private var outgoing: Outgoing? { pending.first }

    /// The words on the line and the nonces they carry, oldest first. It is what the row at the
    /// end of the transcript takes back up when the chat appears: the line survives the app being
    /// killed, so the screen that comes back can draw the row the turn was sent from rather than
    /// an empty one. The whole line and not its head, because the head can be a turn that landed
    /// and lost its acknowledgement, with what was said behind it still owed.
    var owed: [(text: String, nonce: String)] {
        pending.map { ($0.text, $0.nonce) }
    }

    /// The words on the line whose turn this device has not seen in the log, oldest first: each
    /// is a turn on its way, drawn as one until the log has it, however long the line has been
    /// stopped. The head can be missing from here while it is still on the line, when it landed
    /// and lost its acknowledgement.
    var unlanded: [(text: String, nonce: String)] {
        owed.filter { !said($0.nonce) }
    }

    /// How many of the answering loop's intervals of time the stopped line waits, from a failed
    /// attempt, before the loop sends it again, by how many of the loop's attempts in a row have
    /// failed: one interval after the first, then two, four and eight, and twelve — a minute at
    /// the chat's five seconds — from then on, until an attempt gets the line moving. Time and
    /// not passes, because a push's `wake()` runs a pass early and must not bring an attempt
    /// forward with it.
    static let retryBackoff = [1, 2, 4, 8, 12]
    /// The loop's attempts in a row that left the line stopped. Cleared when the line empties.
    private var failedRetries = 0
    /// The loop sends the stopped line again no sooner than this, in seconds on `now`. Nil when
    /// nothing has failed.
    private var retryNotBefore: TimeInterval?
    /// Elapsed time, for the backoff: `PrimaryLease.continuousUptime` in the app, which counts
    /// through sleep and is unmoved by a change to the phone's clock, so the wait is the time that
    /// passed and not what the clock says; a clock the test moves in the suites.
    private let now: @Sendable () -> TimeInterval

    /// `brain` is what answers, chosen here and nowhere else: never per turn, and never on a
    /// failure. `relay` is where the brain tells what the guest is doing, when it is the guest.
    init(database: any RecordDatabase, device: DeviceID = DeviceIdentity.current,
         ensureZone: @escaping @Sendable () async throws -> Void = { try await TopoCloudKit.ensureZone() },
         defaults: UserDefaults = .standard,
         brain: any Brain, relay: GuestRelay = GuestRelay(),
         leaseSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         now: @escaping @Sendable () -> TimeInterval = PrimaryLease.continuousUptime,
         patience: Duration = .seconds(LeaseTiming.standard.patience),
         readPatience: Duration = TurnTail.standardPatience, life: LoginLife = LoginLife()) {
        self.patience = patience
        self.life = life
        self.database = RecordingDatabase(database)
        self.device = device
        self.ensureZone = ensureZone
        self.defaults = defaults
        shared = SharedModel(defaults: defaults, database: self.database.answering(within: LeaseTiming.standard.patience))
        self.brain = brain
        self.relay = relay
        self.leaseSleep = leaseSleep
        self.pause = pause
        self.now = now
        // Past what a fresh session is told, room for the turns being answered.
        log = TurnLog(database: self.database, tail: TurnTail(patience: readPatience, limit: GuestBridge.contextLimit + 5, untilWhole: true) {
            await brain.firstUntold(upTo: $0)
        })
        relay.writing = { [weak self] in self?.follow($0) }
        relay.heard = { [weak self] in self?.follow($0) }
        spokenNonces = defaults.stringArray(forKey: Self.spokenKey) ?? []
        if let data = defaults.data(forKey: Self.outboxKey),
           let saved = try? JSONDecoder().decode([Outgoing].self, from: data) {
            // An outbox written before the mark has no `spoken`; its spoken turns are the ones
            // whose nonces were kept as spoken.
            pending = saved.map { entry in
                var entry = entry
                if entry.spoken == nil, spokenNonces.contains(entry.nonce) { entry.spoken = true }
                return entry
            }
        }
    }

    /// The app's harness: the shared CloudKit log and Claude Code in the guest as the brain, on
    /// Claude Code's own login — the only one the app
    /// composes. Until the userland is on the phone and the resident process is up, a turn is not
    /// answered: the person's words stand in the log, the chat says why, and the answering loop
    /// answers them once the guest is ready.
    /// `database` and `ensureZone` are the app's store (`AppRecords`) and the suites' seam.
    static func standard(database: @autoclosure () -> any RecordDatabase = TopoCloudKit.database(),
                         ensureZone: @escaping @Sendable () async throws -> Void = { try await TopoCloudKit.ensureZone() },
                         carrier: SessionCarrier? = nil) -> Harness {
        let (bridge, relay) = guestBrain(ResidentConversation(), ledger: GuestResident.ledgerFile, carrier: carrier)
        #if DEBUG
        // A stand-in log has no zone to make, and a run over one makes none in iCloud.
        if let debug = DebugRun.log() { return Harness(database: debug, ensureZone: {}, brain: bridge, relay: relay, life: .shared) }
        #endif
        return Harness(database: database(), ensureZone: ensureZone, brain: bridge, relay: relay, life: .shared)
    }

    /// The guest as the brain, and the relay its activity reaches `onGuest` through.
    static func guestBrain(_ conversation: any GuestConversation, ledger: URL, carrier: SessionCarrier? = nil) -> (GuestBridge, GuestRelay) {
        let relay = GuestRelay()
        let bridge = GuestBridge(conversation: conversation, ledger: ledger, carrier: carrier,
                                 observe: { activity in await relay.tell(activity) },
                                 heard: { heard in await relay.tell(heard) })
        return (bridge, relay)
    }

    /// The guest, when it is what answers.
    var guest: GuestBridge? { brain as? GuestBridge }

    /// What the look calls the models (`Look.Mind`), handed over by the chat as the look changes.
    var mind = Look.Mind()

    /// What `model` is called: the look's name for it, or its family's where the look has none.
    func name(of model: ClaudeModel) -> String { mind.name(model.rawValue) ?? model.displayName }

    /// The conversation's model, one for every device (`SharedModel`). Set by the person's choice
    /// here, which is said to the other devices at once; another device's is taken as the log is
    /// read (`refresh`) and as a pass answers (`chosen(said:since:)`).
    var model: ClaudeModel {
        get { shared.model }
        set {
            shared.choose(newValue)
            useModel()
            sayModel()
        }
    }

    /// Tells the brain the model, which for the guest replaces the resident process at its next
    /// idle moment, never in the middle of a turn. What the brain is told is the model as it is
    /// when the telling runs, not as it was set: two choices made in a moment set it twice, and
    /// the last of them is what must stand.
    private func useModel() {
        let brain = brain
        Task { [weak self] in
            guard let self else { return }
            await brain.use(model: self.model)
        }
    }

    /// The choice in the zone as a read begun at `since` found it, taken as this device's unless
    /// one made here is still to be said, which is then said again.
    private func takeModel(_ record: Record?, since: Int) {
        if shared.take(record, since: since) { useModel() }
        if shared.needsSaying { sayModel() }
    }

    /// The model a pass answers with: what the zone says as the pass read it, or the choice made
    /// here that is newer.
    private func chosen(said: ClaudeModel?, since: Int) -> ClaudeModel {
        let model = if let said, since == shared.changes, !shared.isUnsaid { said } else { self.model }
        Perf.mark("turn.pass.model \(model.rawValue)")
        return model
    }

    /// When the mind's context is compacted by itself. A change reaches the brain at once, as
    /// the model's does, and replaces the resident process at its next idle moment.
    var compaction: Compaction.Setting {
        get { Compaction.Setting(kept: defaults.integer(forKey: Compaction.key)) }
        set {
            defaults.set(newValue.kept, forKey: Compaction.key)
            let brain = brain
            Task { [weak self] in
                guard let self else { return }
                await brain.use(compaction: self.compaction)
            }
        }
    }

    /// Whether the resident sends its turns on a message thread, and under which variable. A
    /// change reaches the brain at once, as the threshold's does, and replaces the resident
    /// process at its next idle moment.
    var threads: MessageThreads.Setting {
        get { MessageThreads.Setting(defaults: defaults) }
        set {
            newValue.keep(in: defaults)
            let brain = brain
            Task { [weak self] in
                guard let self else { return }
                await brain.use(threads: self.threads)
            }
        }
    }

    /// The tokens of context the mind is compacted at, once a reply has said the window.
    var threshold: Int? { window.map { Compaction.threshold(window: $0, setting: compaction) } }

    /// Asks the guest to compact its conversation now, and keeps what that came to. False, with
    /// nothing asked, while one asked for here is still waiting or running, with no guest, or
    /// while a sign-out is ending the guest.
    /// One asked for during a turn waits for that turn's end (`GuestBridge.compact`).
    @discardableResult
    func compact() -> Bool {
        guard let guest, !compacting, leaving == 0 else { return false }
        compacting = true
        let login = logins
        Task { [weak self] in
            let outcome = await guest.compact()
            guard let self, self.logins == login else { return }
            self.compacting = false
            self.lastCompaction = outcome.words
            // What the boundary counts as left is the conversation's and leaves out Claude Code's
            // fixed prefix, so it is not the context of the next reply: that is not known until
            // one is answered.
            if case .done = outcome { self.context = nil }
        }
        return true
    }

    /// Sign-out: the turn in flight and the answering pass in flight are cancelled and write
    /// nothing more, the answering loop ends, the runner and screen are cleared, and the next
    /// sign-in starts at the first question. Returns once the brain has forgotten the login's
    /// conversation, so what the guest kept of it is gone before the login is. The log itself
    /// stays where it is, in the person's own iCloud; the copy of the zone this device keeps to
    /// read it quickly (`ZoneMirror`) is removed.
    func forget() async {
        stopAnswering()
        let held = lease
        runner = nil
        lease = nil
        writer = nil
        info = nil
        turns = []
        hasRead = false
        arriving = false
        lastRead = nil
        notice = nil
        failure = nil
        status = nil
        turnOpen = false
        dropWriting()
        forgetHeard()
        busy = false
        context = nil
        window = nil
        compacting = false
        lastCompaction = nil
        logins += 1
        unfinished = nil
        pending = []
        failedNonces = []; givenAhead = []; givenAheadUnread = false; takenBack = []
        spokenNonces = []
        failedRetries = 0
        retryNotBefore = nil
        UserDefaults.standard.removeObject(forKey: "firstRunAnswered")
        // An answer an earlier build kept under its own key is the last login's too.
        UserDefaults.standard.removeObject(forKey: "firstRunAnswer")
        // What the guest kept of the last login's conversation goes with it.
        leaving += 1
        await held?.abandon()
        await brain.forget()
        leaving -= 1
        await log.forget()
        #if canImport(CloudKit)
        await CloudKitRecordDatabase.forgetMirrors()
        #endif
    }

    /// What a sign-out the app died in left with the guest, at the next launch on a device that
    /// stays a client of the person's others: the chat is up, and its loop, its transcript and what
    /// waits to be sent are not the login's.
    func forgetGuest() async {
        forgetHeard()
        await brain.forget()
    }

    /// A login that ended with no sign-out of the harness's own: this device renews
    /// its lease no longer, so it lapses within one duration and another device can answer. Dropping
    /// the lease alone leaves its heartbeats running, and every other device defers to a lease that
    /// is renewed.
    ///
    /// The passes under way and a turn's wait for a Mac go with it. Nothing claims after it: a
    /// send, a pass and the loop each hold the epoch they began under, which the login's end has
    /// moved, and one already past that check claims by a mark this abandon passes (`mark`).
    func letLeaseGo() async {
        handOff?.cancel()
        handOff = nil
        passes.forEach { $0.cancel() }
        await lease?.abandon()
    }

    /// Ends everything under way for this login: the turn in flight, every answering pass and
    /// the loop's pause, each cancelled, and the count moved so none of them shows or writes
    /// anything once it wakes. The runner checks its task before each reply it appends.
    private func stopAnswering() {
        nudges.values.forEach { $0.cancel() }
        nudges = [:]
        closeComings()
        hubLease = nil
        dropStreamed()
        limbTurns = [:]
        limbAsked = [:]
        login += 1
        reads += 1
        inFlight?.cancel()
        inFlight = nil
        handOff?.cancel()
        handOff = nil
        carrying.forEach { $0.cancel() }
        carrying = []
        attempting = nil
        keepsLease = false
        passes.forEach { $0.cancel() }
        passes = []
        sleeping?.cancel()
    }

    /// A sign-out on a device that stays a client of the person's others. The turn and the
    /// answering pass in flight are cancelled and the loop ends, as at a sign-out; what is waiting to be sent goes
    /// into the log as a limb's turns, in order, so nothing said is lost to it, and
    /// whichever device runs the mind answers it there. A turn that will not go, or has not gone
    /// within `handOverBound`, stays on disk, and the chat this device goes on with sends it. Then the harness is dropped as `forget` drops it, but the transcript stays on
    /// screen, and the brain forgets the conversation: a client holds no login, so it keeps none of
    /// the guest's session either.
    func becomeClient() async {
        // Until it returns, nothing takes the mind here (`runHere`): the login is still in place.
        leaving += 1
        defer { leaving -= 1 }
        stopAnswering()
        let held = lease
        // The guest is told to forget below, and what it says of its ending is not followed.
        dropWriting()
        forgetHeard()
        // The line goes to the log as a limb's below, which waits on iCloud: none of it reaches
        // this device's guest meanwhile.
        // Nor does anything else begin while it does: there is no runner to hear through, and the
        // line is this function's until it returns.
        runner = nil
        lease = nil
        busy = true
        await held?.abandon()
        for entry in pending { await brain.stopHearing(nonce: entry.nonce) }
        status = nil
        turnOpen = false
        let ending = login
        _ = await Bounded.within(handOverBound) { [self] in await handOver(under: ending); return true }
        // What is still at the log past the bound finds the count moved, and touches nothing here.
        login += 1
        // One made meanwhile, by a take that was on its way when this began.
        await lease?.abandon()
        runner = nil
        lease = nil
        writer = nil
        info = nil
        // What was known of the guest's context and its last compaction was the login's.
        window = nil
        compacting = false
        lastCompaction = nil
        logins += 1
        await brain.forget()
        // What the guest ended meanwhile, before it was told to forget, is not kept either.
        dropWriting()
        forgetHeard()
        busy = false
    }

    /// Writes the line to the log as a limb's turns, in order, while `login` stands. Words whose
    /// write has not answered stay on the line, and go again under the same nonce.
    private func handOver(under login: Int) async {
        var writer = self.writer
        do {
            while self.login == login, let next = pending.first {
                let to: TurnWriter
                if let writer { to = writer } else { to = try await log.writer(for: device) }
                writer = to
                let transcript = try await log.read()
                guard self.login == login else { return }
                let person = try await to.append(.person, next.logged, continuing: transcript, nonce: next.nonce)
                guard self.login == login else { return }
                show(person)
                if pending.first == next { pending.removeFirst() }
            }
        } catch {
            guard self.login == login else { return }
            failure = Failure(words: "Not everything said has reached the log yet: \(Self.describe(error))")
        }
    }

    /// A chat has come on screen: its number, by which it knows whether another has come since.
    func beginChat() -> Int {
        chat += 1
        return chat
    }

    /// A sign-out: what the guest was given ahead of its turns went with the login.
    private func forgetHeard() {
        defaults.removeObject(forKey: Self.standingKey)
        unreached = false
        giving += 1
        hearingLine = nil
        handedBack = false
        unsaved = [:]
        owedAhead = []
        hearing = nil
        heardEnded = [:]
        answeredElsewhere = []
        failedNonces = []; givenAhead = []; givenAheadUnread = false; takenBack = []
        cutOffAhead = []
        replyFailed = []
    }

    /// The guest's replies to words said here that the log does not hold a reply to, by the
    /// person's nonce: the finished ones, and the one being written for words given ahead. The
    /// chat draws each under its words while iCloud is behind.
    var replies: [String: String] {
        // What the log is owed, less a reply another device was found to answer.
        var all = stillOwed.filter { !answeredElsewhere.contains($0.key) }
        if let hearing, let guestWriting, !guestWriting.isEmpty, !said(hearing) { all[hearing] = guestWriting }
        return all
    }

    /// The replies in `unsaved` the log is still to have. A reply this device owes the log
    /// (`owedAhead`, from the guest's ledger) is owed until the log holds it, under its own nonce,
    /// whatever else answers the turn meanwhile and whatever a hand-back said of it; any other is
    /// owed until the log has gone on from its turn, since it will not be written then, and not at
    /// all once another device was found to answer it. The guest's ledger keeps a reply that is
    /// not owed until a later input's reply lands, so `unsaved` alone says nothing of what the
    /// log is owed.
    private var stillOwed: [String: String] {
        unsaved.filter {
            owedAhead.contains($0.key) ? !replied($0.key) : !movedPast($0.key) && !answeredElsewhere.contains($0.key)
        }
    }

    /// True while the reply being written is for words whose turn is not in the log: it is drawn
    /// under those words (`replies`) and not at the end of the log's turns.
    var writingAhead: Bool { hearing.map { !said($0) } ?? false }

    /// Reads from the guest which replies it holds for words given ahead: what a relaunch finds,
    /// and what a landing or a withdrawal took away.
    private func readUnsaved() async {
        guard let guest else { return }
        let login = self.login
        let held = await guest.unsaved(), owed = await guest.owedAhead(), cut = await guest.cutOffAhead()
        let given = await guest.givenAhead()
        guard self.login == login else { return }
        unsaved = held
        owedAhead = owed
        cutOffAhead = cut
        // What the ledger says the guest has, which a relaunch finds and a live `.began` adds to.
        // A ledger that could not be read says nothing, and no cancel is offered on it.
        givenAhead.formUnion(given ?? [])
        givenAheadUnread = given == nil
        let line = Set(pending.map(\.nonce))
        heardEnded = heardEnded.filter { held[$0.key] != nil || line.contains($0.key) }
    }

    /// Reads the log into the screen, and answers whether it read it: a log that is not there
    /// yet is read as empty and is an answer like any other, where a read that failed is not one.
    /// Only `withdraw` asks; everything else refreshes for the screen's sake.
    @discardableResult
    func refresh() async -> Bool {
        let reads = self.reads
        await readUnsaved()
        do {
            // The choice of model comes in the request that completes the read.
            let changes = shared.changes
            let read = try await log.probed(try await log.feed(), also: [ModelChoice.recordID])
            let transcript = read.transcript
            guard self.reads == reads else { return false }
            takeModel(read.fetched[ModelChoice.recordID], since: changes)
            let dropped = turns.filter { transcript[$0.ref] == nil }.count
            if dropped > 0 { Perf.mark("chat.refresh.dropped \(dropped)") }
            turns = transcript.ordered
            markLimbReplies(in: transcript)
            // A reply a hub streamed goes in the same moment the log's turns are drawn, and its
            // reader is told only once the landed reply has been offered (`seen`), so what was
            // read as it streamed is not read again.
            let landed = takeLanded()
            turns.forEach(seen)
            endStreamed(landed + takeEnding())
            notice = TranscriptStore.notice(for: transcript)
            hasRead = true
            lastRead = transcript
            arriving = transcript.before.contains { $0.value > 0 }
            clearReadFailure()
            return true
        } catch {
            guard self.reads == reads else { return false }
            lastRead = nil
            guard !TopoCloudKit.meansNoLogYet(error) else {
                turns = []
                hasRead = true
                arriving = false
                clearReadFailure()
                return true
            }
            // The notice says what went wrong in the log's own words, which fit the two lines
            // the navigation bar holds (`ChatNotices.lines`); a prefix naming the read does not.
            failure = Failure(words: TranscriptStore.message(for: error), source: .read)
            return false
        }
    }

    /// A read got through, so a line saying the last one did not is no longer true, unless the
    /// line stopped on a failure: those words are still owed and their last attempt failed, so
    /// a read that gets through leaves the read's line up over them. Any other failure stands
    /// until what it was about is tried again.
    private func clearReadFailure() {
        if failure?.source == .read, !hasWaiting { failure = nil }
        // Nothing is left for iCloud to catch up on.
        if failure?.source == .sync, pending.isEmpty, stillOwed.isEmpty { failure = nil }
    }

    /// One turn: the words go in the log, the reply comes back into it. Words said while a turn
    /// is in flight wait their turn and go next, in order, the same words twice being two turns;
    /// nothing said is dropped. A turn that never reached the log stops the line: it stays at the
    /// head and goes first next time, and what was said behind it waits.
    func send(_ text: String) async {
        willSend(text)
        await drain()
    }

    /// Puts the words on the line without sending yet, and returns the nonce the turn will carry,
    /// which is how a caller recognises the turn once it is in the log. `retry()` sends.
    @discardableResult
    func willSend(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let outgoing = Outgoing(text: text, nonce: UUID().uuidString, open: openThing())
        guard !text.isEmpty else { return outgoing.nonce }
        let first = pending.isEmpty && !busy
        pending.append(outgoing)
        Perf.mark("turn.line \(Self.turnMark(outgoing.nonce))")
        tellHubComing(outgoing.nonce, first: first)
        return outgoing.nonce
    }

    /// Puts the words on the line under a nonce minted elsewhere — a widget's cue, recorded in the
    /// app group under it before the app ever saw it — unless that nonce is already on the line
    /// or already in the log, so a cue drained twice is one turn. Answers whether the nonce is on
    /// the line or in the log now, which is when its record may go. Only a harness that has read
    /// the log (`hasRead`) knows what the log holds. `whole` words go on the line as they are,
    /// their ends untrimmed: a share's, which are what the person and another app handed over.
    @discardableResult
    func willSend(_ text: String, nonce: String, whole: Bool = false) -> Bool {
        if holds(nonce) { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let first = pending.isEmpty && !busy
        pending.append(Outgoing(text: whole ? text : trimmed, nonce: nonce))
        Perf.mark("turn.line \(Self.turnMark(nonce))")
        tellHubComing(nonce, first: first)
        return true
    }

    /// Tells the hub that answered this device's last limb's turn that the words just put on the
    /// line are being saved (`headsUp`), so its pass is ready when the save lands. Only for words
    /// put on an empty line with nothing being sent, whose save begins now, and only when this
    /// device last found that hub answering and expects to again: a runner made, iCloud reached,
    /// the hub's lease in hand. At most once for a nonce; nothing here waits on it, and a turn
    /// whose heads-up failed goes exactly as one with none.
    private func tellHubComing(_ nonce: String, first: Bool) {
        guard let headsUp, standing == .elsewhere, comings[nonce] == nil else { return }
        let mark = Self.turnMark(nonce)
        let why: String? = !first ? "behind" : hubLease == nil ? "noLease" : runner == nil || unreached ? "unreached" : nil
        if let why {
            Perf.mark("turn.coming.skipped \(mark) \(why)")
            return
        }
        guard let lease = hubLease, let coming = headsUp(lease, String(mark.dropFirst("turn=".count))) else { return }
        comings[nonce] = coming
    }

    /// Every heads-up is closed: the hubs' waits for their turns end now.
    private func closeComings() {
        comings.values.forEach { $0.cancel() }
        comings = [:]
    }

    /// What names a turn in its marks: `turn=` and the first eight letters or digits of its nonce,
    /// which is random, so the marks carry nothing of what was said.
    nonisolated static func turnMark(_ nonce: String) -> String {
        "turn=" + String(nonce.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8)).lowercased()
    }

    /// Whether a turn under `nonce` is on the line or in the log.
    func holds(_ nonce: String) -> Bool {
        said(nonce) || pending.contains { $0.nonce == nonce }
    }

    /// That turn was said into the microphone and its reply is one to read aloud, which is what
    /// makes it spoken; the mark outlives the screen, so the reply to what was said before a
    /// relaunch is still an answer to something spoken.
    /// The words still on the line are marked too (`Outgoing.spoken`), so the log's turn carries
    /// the spoken mark and every mind that answers it is told; the caller marks before it sends.
    func markSpoken(_ nonce: String) {
        if let entry = pending.firstIndex(where: { $0.nonce == nonce }) { pending[entry].spoken = true }
        guard !spokenNonces.contains(nonce) else { return }
        spokenNonces.append(nonce)
        if spokenNonces.count > Self.spokenLimit {
            spokenNonces.removeFirst(spokenNonces.count - Self.spokenLimit)
        }
    }

    /// The spoken turn `reply` answers, or nil when it answers none. Spoken-ness is the harness's
    /// because it outlives the screen: the reply to what was said before a relaunch lands on a
    /// fresh view with no memory of the press.
    func spokenTurn(answeredBy reply: Turn) -> String? {
        ReadAloud.spokenTurn(answeredBy: reply, in: turns, spoken: Set(spokenNonces))
    }

    /// That turn's reply has been read aloud; it is owed no other.
    func answeredAloud(_ nonce: String) {
        spokenNonces.removeAll { $0 == nonce }
    }


    /// Whether the person's turn said under `nonce` is in the log, as this device knows it. It
    /// is what the row at the end of the transcript watches: the words are said once it is true,
    /// whatever became of the reply, and a second send would be a second turn.
    func said(_ nonce: String) -> Bool {
        turns.contains { $0.role == .person && $0.nonce == nonce }
    }

    /// Whether the log has gone on from the turn said under `nonce`, as this device knows it: a
    /// reply to it, or anything else that continues it. A reply this device's guest made of
    /// those words ahead of their turn, and never bound to it, will not be written.
    func movedPast(_ nonce: String) -> Bool {
        guard let person = turns.first(where: { $0.role == .person && $0.nonce == nonce }) else { return false }
        return turns.contains { $0.parents.contains(person.ref) }
    }

    /// Whether the turn said under `nonce` has a reply in the log, as this device knows it.
    func answered(_ nonce: String) -> Bool {
        guard let person = turns.first(where: { $0.role == .person && $0.nonce == nonce }) else { return false }
        return turns.contains { $0.role == .assistant && $0.parents.contains(person.ref) }
    }

    /// Whether the log holds the reply to the turn said under `nonce` alone, as this device
    /// knows it: the one written under that turn's own reply nonce, which a reply to a fork the
    /// turn is one head of is not.
    func replied(_ nonce: String) -> Bool {
        guard let person = turns.first(where: { $0.role == .person && $0.nonce == nonce }) else { return false }
        let reply = TurnRunner.replyNonce(for: [person.ref])
        return turns.contains { $0.role == .assistant && $0.nonce == reply }
    }

    /// Whether the words said under `nonce` can be taken back: they are still owed on this
    /// device, no attempt is running on them — an attempt is a write that may be landing as this
    /// is asked — and no turn of theirs is known to be in the log. Words queued behind an attempt
    /// on another entry can be: `drain` attempts the head alone, so nothing is writing them. While
    /// the line is busy with no attempt of a drain's (a sign-out writing it as a limb's), nothing
    /// can. It is what decides whether a turn on its way offers a way back; `withdraw` asks the
    /// log itself before it acts on the answer.
    func canWithdraw(_ nonce: String) -> Bool {
        (!busy || attempting != nil) && attempting != nonce && !said(nonce) && pending.contains { $0.nonce == nonce }
    }

    /// Whether the line stopped on the words said under `nonce` with something failed for the
    /// person: they are its head, no attempt is running, and the last one failed (it threw, or
    /// iCloud was behind and the guest's turn on them ended with no reply). What the chat draws
    /// red, with a resend in the margin. iCloud behind a turn the guest is answering, or has
    /// answered, is not this.
    func stoppedOnFailure(_ nonce: String) -> Bool {
        !busy && (failedNonces.contains(nonce) || cutOffAhead.contains(nonce)) && pending.first?.nonce == nonce && !said(nonce)
    }

    /// Whether the words said under `nonce` can be cancelled, so they are never sent: they can
    /// be taken back, and the guest has not begun on them ahead of their turn.
    func canCancel(_ nonce: String) -> Bool {
        canWithdraw(nonce) && !givenAheadUnread && !givenAhead.contains(nonce)
    }

    /// What the margin beside a turn on its way holds: a resend when the line stopped on it with
    /// something failed, a cancel when it can be cancelled, and the spinner otherwise.
    func margin(_ nonce: String) -> TurnMargin {
        if stoppedOnFailure(nonce) { return .resend }
        return canCancel(nonce) ? .cancel : .sending
    }

    /// Takes the words said under `nonce` off the line, so they can be changed and said again as
    /// one turn rather than two, and answers whether it did.
    ///
    /// What is in the log is said: a second send would be a second turn, so the log is read
    /// first and the withdrawal is refused if the turn is there — which is also how a write
    /// whose acknowledgement was lost is found, since the screen then shows the turn it did not
    /// know had landed. A read that failed is not an answer either, and refuses too: the words
    /// stay owed and the retry that is already the line's way forward sends them under this same
    /// nonce.
    ///
    /// An attempt that began while the log was read refuses it too, whichever entry it is on: the
    /// read may predate that attempt's write. So does `still` answering false once the read is
    /// back — the caller's own view of the words, such as the row still holding them, which may
    /// have moved on to other words while the log was read. Between the last check and the
    /// removal nothing awaits, so no attempt can begin on the words, and nothing can move the
    /// caller, in between.
    ///
    /// `unsent` is a cancel's: the words are to be never sent, so the brain is asked first
    /// (`Brain.claim`) and the withdrawal refused when it has been given them; a claim the
    /// withdrawal then refuses is handed back. An edit takes words back whatever the guest has
    /// of them, since they are said again changed.
    @discardableResult
    func withdraw(_ nonce: String, unsent: Bool = false, while still: @MainActor () -> Bool = { true }) async -> Bool {
        guard canWithdraw(nonce), !unsent || canCancel(nonce), still() else { return false }
        let begun = attemptsBegun
        if unsent {
            guard await brain.claim(nonce: nonce) else { return false }
        }
        guard await refresh(), attemptsBegun == begun, canWithdraw(nonce), !unsent || canCancel(nonce), still() else {
            if unsent { await brain.unclaim(nonce: nonce) }
            return false
        }
        pending.removeAll { $0.nonce == nonce }
        comings.removeValue(forKey: nonce)?.cancel()
        takenBack.insert(nonce)
        failedNonces.remove(nonce)
        cutOffAhead.remove(nonce)
        // What the guest is writing for words nobody will send is not drawn or read on.
        if hearing == nonce { dropWriting() }
        spokenNonces.removeAll { $0 == nonce }
        // The guest may have the words already, and an answer to them: neither is the log's now.
        unsaved[nonce] = nil
        heardEnded[nonce] = nil
        // Told without the withdrawal waiting on it, so the caller acts on the answer with nothing
        // between the removal and it: a row that took other words meanwhile would lose them.
        let brain = self.brain
        Task { await brain.withdrawn(nonce: nonce) }
        return true
    }

    /// Sends the line from its head, after a turn that stopped it or a launch that found it.
    func retry() async {
        await drain()
    }

    /// True when a turn is waiting to go and none is in flight: the line stopped on a failure.
    var hasWaiting: Bool { !busy && !pending.isEmpty }

    private func drain() async {
        hearLine()
        guard !busy else { return }
        busy = true
        failure = nil
        info = nil
        let epoch = life.epoch
        while let next = pending.first {
            // Marked before the attempt's task is made, with no await between, so a withdrawal
            // never finds the words unmarked while their attempt may be writing them.
            attempting = next.nonce
            attemptsBegun += 1
            let task = Task { await run(next, under: epoch) }
            inFlight = task
            let settled = await task.value
            // A sign-out cleared everything, this turn included; the line went with it.
            guard inFlight == task else { return }
            inFlight = nil
            attempting = nil
            guard settled else { break }
            failedNonces.remove(next.nonce)
            if pending.first == next { pending.removeFirst() }
        }
        attempting = nil
        busy = false
        status = nil
        if pending.isEmpty {
            failedRetries = 0
            retryNotBefore = nil
        }
    }

    /// Whether work begun under `epoch` goes on: that login stands, or this device has none, when
    /// what is said on it goes in the log for another device and the runner claims nothing.
    private func goesOn(_ epoch: LoginLife.Epoch) -> Bool { epoch.isCurrent || !runsMind() }

    /// What a claim of the lease is made since (`TurnRunner.leaseMark`), for work begun under
    /// `epoch`; throws `CancellationError` once that login has ended.
    private func mark(of runner: TurnRunner, under epoch: LoginLife.Epoch) async throws -> Int {
        let mark = await runner.leaseMark
        guard goesOn(epoch) else { throw CancellationError() }
        return mark
    }

    /// Keeps the mind on this device while the app stays in front: a lease of its own that lapsed,
    /// its renewals late or failed, is taken back while no other device has claimed since. It asks
    /// iCloud nothing while the lease is held. A send takes it back before its turn asks for it
    /// (`sending`); the loop leaves a lease that lapses under a turn to that turn, whose reply's
    /// batch takes it back, and is refused over a take-back not yet answered.
    private func keepLease(under epoch: LoginLife.Epoch, sending: Bool = false) async {
        guard inFront, runsMind(), let runner, let mark = try? await mark(of: runner, under: epoch) else { return }
        let holds = await runner.holdsLease
        guard inFront, epoch.isCurrent else { return }
        if holds { keepsLease = true }
        guard !holds, keepsLease, sending || (!busy && passes.isEmpty) else { return }
        do {
            if try await runner.resumeLease(since: mark) { Perf.mark("lease.resume") } else { keepsLease = false }
        } catch {
            // iCloud is away: the next pass asks again.
            Perf.mark("lease.resume.failed")
        }
    }

    /// Gives the guest every entry on the line it does not have yet, oldest first, ahead of the
    /// lease and the save: the device the person is typing on is the one that answers, so what
    /// was said is answered while iCloud is slow or away, a second message behind the first. Each
    /// call follows the one before, so the order is the line's. Nothing is given before the log
    /// has been read, since the read is what a fresh guest is told of the conversation.
    private func hearLine() {
        guard runner != nil || unreached, !pending.isEmpty else { return }
        let line = pending, login = self.login
        guard !handedBack else { return }
        let before = hearingLine, giving = self.giving
        hearingLine = Task { [weak self] in
            await before?.value
            for listed in line {
                // The entry as the line holds it now, found by its nonce, so a mark set since the
                // line was read (`markSpoken`) is given with it.
                guard !Task.isCancelled, let self, self.login == login, self.giving == giving,
                      let entry = self.pending.first(where: { $0.nonce == listed.nonce }),
                      !self.said(entry.nonce) else { continue }
                if let runner = self.runner {
                    await runner.hear(entry.logged, model: self.model, nonce: entry.nonce, known: self.known)
                } else if self.unreached {
                    _ = await self.brain.hear(entry.logged, nonce: entry.nonce, context: self.known, model: self.model)
                }
            }
        }
    }

    /// Stops every word of the line still on its way to the guest ahead of its turn. What the
    /// guest already has it keeps.
    private func stopGivingAhead() async {
        giving += 1
        for entry in pending { await brain.stopHearing(nonce: entry.nonce) }
    }

    /// Keeps where the runner stands with the lease for the next launch, unless a sign-out
    /// has cleared it meanwhile: what a turn or a pass found, and a hub's claim the
    /// lease's own heartbeat found (`TurnRunner.currentStanding()`).
    private func keepStanding(of runner: TurnRunner, under login: Int) {
        Task { [weak self] in
            let standing = await runner.currentStanding()
            guard let self, self.login == login else { return }
            self.standing = standing
        }
    }

    /// The memory's pass (`onPass`), waited for: what another device wrote is in the folder before
    /// the turn is asked. It lists the zone, so while the history is still arriving it is begun
    /// and left to finish, one at a time, or no turn would be answered until everything is in.
    private func passMemory() async {
        guard arriving else { await onPass?(); return }
        guard memoryPass == nil, let onPass else { return }
        memoryPass = Task { [weak self] in
            await onPass()
            self?.memoryPass = nil
        }
    }

    /// The log as this device last read it, for a guest to be told of; nil before any read, and
    /// while only the log's end has been read: a guest told that ahead of its turn would count
    /// none of the history before it as seen.
    private var known: [Turn]? { hasRead && !arriving ? turns : nil }

    /// Makes the runner, which is the first thing a launch asks of iCloud. A launch that was the
    /// one answering gives the guest the words first; any other gives iCloud the lease's own
    /// patience, and the guest the words once that runs out or iCloud fails, since the lease
    /// cannot then be asked who holds it. Throws `unsaved` when the guest has the words and
    /// there is still no runner to save them.
    private func reach(for attempt: Outgoing) async throws -> TurnRunner {
        if let runner { return runner }
        let login = self.login
        // iCloud's patience, cut short when it fails outright.
        let waiting = Task { [patience] in try? await Task.sleep(for: patience) }
        // A launch that was the one answering kept that from before it could know whether the
        // lease moved: it looks at the lease (`PrimaryLease.look()`, bounded), and the guest
        // hears as soon as the look names nobody else answering, or fails.
        let first = ClaimOrder(known ?? []).wait(for: device, sentBy: device) == 0
        let looking = standing == .mine ? Task { [lease = leaseOfThisDevice()] in
            let clear: Bool
            // With a Mac that may start, nobody answering is no reason to: the runner decides.
            do { clear = try await lease.look() == nil && first } catch { clear = !(error is CancellationError) }
            if clear, !Task.isCancelled { waiting.cancel() }
        } : nil
        defer { looking?.cancel() }
        let hearing = Task { [weak self] () -> Bool in
            await waiting.value
            guard let self, self.runner == nil, self.login == login, self.runsMind() else { return false }
            self.unreached = true
            return await self.brain.hear(attempt.logged, nonce: attempt.nonce, context: self.known, model: self.model)
        }
        do {
            try await ensureZone()
            let made = try await makeRunner()
            // A sign-out meanwhile: the runner is not this login's to keep.
            guard self.login == login else { throw CancellationError() }
            runner = made
            unreached = false
            // The wait ends finding a runner, unless the guest has the words already, which the
            // runner then finds.
            waiting.cancel()
            return made
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // iCloud failed inside its patience: the guest hears now rather than when it runs out.
            waiting.cancel()
            if await hearing.value { throw TurnRunnerError.unsaved(underlying: error) }
            throw error
        }
    }

    /// The answering loop's own attempt at a line that stopped on a failure. Nothing else sends a
    /// stopped line — a send, the button under the transcript, a launch — so without this a turn
    /// that failed on a bad minute waits for the person or the next launch, however soon iCloud
    /// comes back. It sends the line from its head under the nonces it already carries, which is
    /// the same retry the button makes, and backs off by `retryBackoff` intervals of time while it
    /// keeps failing. The loop calls it only after a read that got through: a pass that could not
    /// read the log is no attempt at sending, and does not count as a failed one.
    private func retryStoppedLine(every interval: Duration) async {
        guard hasWaiting else { return }
        if let retryNotBefore, now() < retryNotBefore { return }
        let login = self.login
        await drain()
        // A sign-out during the attempt emptied the line, and the counts went with it.
        guard self.login == login, hasWaiting else { return }
        let waits = Self.retryBackoff[min(failedRetries, Self.retryBackoff.count - 1)]
        let seconds = Double(interval.components.seconds) + Double(interval.components.attoseconds) / 1e18
        retryNotBefore = now() + seconds * Double(waits)
        failedRetries += 1
    }

    /// True when the turn is settled: answered, or at least in the log with only the reply owed.
    /// False leaves it as the unsent turn.
    @discardableResult
    private func run(_ attempt: Outgoing, under epoch: LoginLife.Epoch) async -> Bool {
        let generation = inFlight, login = self.login
        let text = attempt.logged
        turnOpen = true
        // Every way out closes the turn, unless a sign-out already has and the
        // flag is the next login's.
        defer { if inFlight == generation { turnOpen = false } }
        // Each attempt is marked by its turn, begun and ended (`answered`, `unsaved` while the
        // guest is still answering, else `ended`), so a reading of the marks pairs a turn's start
        // and its end by the turn and not by what happens to be beside them.
        let turnMark = Self.turnMark(attempt.nonce)
        Perf.mark("turn.attempt \(turnMark)")
        var ended = "ended"
        defer { Perf.mark("turn.attempt.end \(turnMark) \(ended)") }
        // A heads-up the turn's save did not take up (`nudgeHub`) is closed as the attempt ends:
        // the turn was answered here, failed, or went to another holder.
        defer { comings.removeValue(forKey: attempt.nonce)?.cancel() }
        do {
            Perf.mark("turn.send")
            if runner == nil { status = "Reaching iCloud…" }
            let runner: TurnRunner
            do {
                runner = try await reach(for: attempt)
            } catch is CancellationError {
                // A sign-out: nothing of the line is given to the guest for it.
                throw CancellationError()
            } catch {
                // What is said behind this turn is given to the guest behind it all the same.
                hearLine()
                throw error
            }
            Perf.mark("turn.runner.made")
            // A line longer than this turn is given to the guest behind it.
            hearLine()
            defer { keepStanding(of: runner, under: login) }
            #if DEBUG
            await DebugRun.delayReply()
            #endif
            await keepLease(under: epoch, sending: true)
            // A device that last found another answering most likely writes this turn as a limb's
            // for it: the person's choice of model is said beside the lease and the read rather
            // than after them (`sayModel`).
            choiceSaid = standing == .elsewhere ? sayModel() : nil
            // A login that ended leaves the words on the line, for the next one.
            let mark = try await self.mark(of: runner, under: epoch)
            let result = try await runner.run(text, model: model, nonce: attempt.nonce, known: known, since: mark) { [weak self] step in
                await self?.show(step, generation: generation)
            }
            // A sign-out during the turn cleared the screen; this result is not for it.
            guard inFlight == generation, !Task.isCancelled else { return false }
            handedBack = false
            // This device answered: no hub is told of the next words.
            hubLease = nil
            // The reply is offered before any stream it replaces hears it ended, so what was read
            // of a hub's stream of the same reply is not read again.
            show(result.person)
            show(result.assistant)
            dropStreamed(endingAfterRead: true)
            Perf.mark("turn.reply.shown \(turnMark)")
            ended = "answered"
            if result.reply.context > 0 { context = result.reply.context }
            status = nil
            turnOpen = false
            await refreshUnfinished()
            // The reply is in the log, as it is at the end of a pass, and anything the turn
            // left in the memory goes out from the same place whoever's turn it was.
            await passMemory()
            Perf.mark("turn.pass.done")
            return true
        } catch is CancellationError {
            return false
        } catch TurnRunnerError.unsaved(let underlying) {
            // iCloud is behind and the guest has the words all the same: nothing failed for the
            // person. The row keeps the words, the reply is drawn as it is written and stays once
            // it is whole, and the line goes again, as any stopped line does, to save both.
            guard inFlight == generation else { return false }
            // The guest is still answering: the turn is not over, and its marks say so.
            ended = "unsaved"
            // The lease could not be asked, so this device answers: the line behind is given too,
            // and what the guest makes of these words is drawn again.
            if handedBack {
                handedBack = false
                hearLine()
            }
            answeredElsewhere.remove(attempt.nonce)
            failure = Failure(words: Self.behind(underlying), source: .sync)
            // The guest has already ended its turn on the words with no reply: nothing is coming
            // for them until the line goes again, which is a failure the person sees.
            if let replied = heardEnded[attempt.nonce] {
                if replied { failedNonces.remove(attempt.nonce) } else { failedNonces.insert(attempt.nonce) }
            }
            if let replied = heardEnded[attempt.nonce] { settleHeard(attempt.nonce, replied: replied) }
            status = nil
            return false
        } catch TurnRunnerError.movedPast(let person) {
            // The turn is in the log and another device went on from it: nothing is asked or
            // written for it here, and what this device's guest made of the words is not a reply.
            guard inFlight == generation else { return false }
            turnOpen = false
            unsaved[attempt.nonce] = nil
            heardEnded[attempt.nonce] = nil
            // Whatever the guest goes on to write of those words is not drawn, and its end is
            // not told a second time.
            answeredElsewhere.insert(attempt.nonce)
            if hearing == attempt.nonce { dropWriting() }
            show(person)
            onTurnFailed?(attempt.nonce)
            await refresh()
            status = nil
            return true
        } catch TurnRunnerError.replyFailed(let person, let underlying) {
            // The person's turn is in the log, which the runner's save of it said: the screen
            // knows so now, and not only once a read gets through, since the read after a reply's
            // failure is often one that fails too, and the row would draw a settled turn as on its
            // way, its spinner turning on nothing.
            if inFlight == generation { show(person) }
            if await keptUnsaved(attempt.nonce, underlying) {
                // The person's turn is in the log and the guest's reply is whole; only its save
                // failed, and the next pass writes it. It stays on screen meanwhile.
                guard inFlight == generation else { return false }
                // The person has the reply: the turn was answered, whenever the log takes it.
                Perf.mark("turn.reply.shown \(turnMark)")
                ended = "answered"
                turnOpen = false
                handedBack = false
                failure = Failure(words: Self.behind(underlying), source: .sync)
                settleHeard(attempt.nonce, replied: true)
                await refresh()
                status = nil
                return true
            }
            // The person's turn is in the log; only the reply is owed, and nothing is going to
            // bring it, so whatever is waiting on that turn hears so now.
            guard inFlight == generation else { return false }
            turnOpen = false
            // Displaced, another device has just taken the lease, and the line stays off this guest.
            if case TurnRunnerError.displaced = underlying {
                handedBack = true
                await stopGivingAhead()
                guard inFlight == generation else { return false }
            } else {
                handedBack = false
            }
            // The failure is told before what was drawn of the reply goes, so a reading of it ends
            // as a failure's; a displaced turn is another device's to answer, and no failure.
            if !handedBack {
                onTurnFailure?(attempt.nonce)
                replyFailed.insert(person.ref)
            }
            // What was drawn of the reply is not in the log, and the log is what the screen shows.
            dropWriting()
            failure = Failure(words: Self.describe(underlying))
            onTurnFailed?(attempt.nonce)
            await refresh()
            await refreshUnfinished()
            status = nil
            return true
        } catch TurnRunnerError.notPrimary(let outcome) {
            guard inFlight == generation else { return false }
            // Whatever this device's guest makes of words it was given ahead is not the reply:
            // the device that holds the lease writes that.
            answeredElsewhere.insert(attempt.nonce)
            if hearing == attempt.nonce { dropWriting() }
            // Nor is anything on the line given to this device's guest from here: what is still
            // on its way stops. What the guest already has it keeps: should this device come to
            // answer the turn after all, that input is its answer.
            handedBack = true
            await stopGivingAhead()
            guard inFlight == generation else { return false }
            // Not this device's turn to answer: the words go in the log as a limb's, and whichever
            // device is primary answers them there. Settled once they are in the log.
            do {
                status = "Saving what you said…"
                // The person's choice of model is what the other device answers this turn with:
                // said before the turn is saved, while the log is read, so it is there to be read
                // when that device answers. A choice that cannot be said leaves the turn to the one
                // the zone holds; the turn goes either way.
                // Its fetch and its save are each bounded by the lease's patience, so a stall holds
                // the turn for no more than the two; a choice that ran out is a choice unsaid.
                let saying = choiceSaid ?? sayModel()
                choiceSaid = nil
                // The file the words name goes before them, so the device that answers finds it
                // when it reads the turn (`sendAttachment`); the turn goes either way.
                let sending = sendAttachment(of: text)
                if let sending { carrying.insert(sending) }
                // However this attempt ends — saved, failed, signed out — its file is no longer
                // wanted once it has: one still being read or sent is cancelled.
                defer {
                    if let sending {
                        sending.cancel()
                        carrying.remove(sending)
                    }
                }
                // The read the runner made beside the lease, moments ago, is the one the turn
                // continues; with none kept, the log is read now.
                let kept = await self.runner?.takeRead()
                let transcript: Transcript
                if let kept { transcript = kept } else { transcript = try await log.read() }
                await saying.value
                if let sending {
                    guard inFlight == generation else { return false }
                    status = "Sending what you attached…"
                    // Bounded from the send's own start, the read included (`sendAttachment`).
                    await sending.value
                }
                // A sign-out during the read: the outbox went with it, and so do these words.
                guard inFlight == generation, !Task.isCancelled, let writer else { return false }
                // Read for this append, so the writer does not ask the log again for its next
                // record; one written there since is the save's to find, and it writes nothing.
                let person = try await writer.append(.person, text, continuing: transcript, nonce: attempt.nonce, justRead: true)
                Perf.mark("turn.limb.saved \(turnMark)")
                show(person)
                nudgeHub(outcome, for: person)
                if case .vacant = outcome { answerIfNobodyDoes() }
                info = runsMind() ? Self.limbInfo(outcome) : Self.clientInfo(outcome)
                status = nil
                return true
            } catch {
                guard inFlight == generation else { return false }
                turnOpen = false
                failure = Failure(words: Self.describe(error))
                failedNonces.insert(attempt.nonce)
                onTurnFailure?(attempt.nonce)
                onTurnFailed?(attempt.nonce)
            }
        } catch {
            guard inFlight == generation else { return false }
            turnOpen = false
            failure = Failure(words: Self.describe(error))
            failedNonces.insert(attempt.nonce)
            onTurnFailure?(attempt.nonce)
            onTurnFailed?(attempt.nonce)
            await refresh()
        }
        status = nil
        return false
    }

    /// A choice of model made here that the zone has not been given (`SharedModel.say`), given it,
    /// or a later one found there taken: one fetch by ID and a save, each bounded by the lease's
    /// patience, and nothing at all when there is none. A turn another device answers waits for it.
    @discardableResult
    private func sayModel() -> Task<Void, Never> {
        Task { [weak self, shared, device] in
            if await shared.say(by: device) { self?.useModel() }
        }
    }

    /// The file `text` names (`AttachmentLine`) saved in the zone for the device that answers the
    /// turn (`TurnAttachment`, `attachment/<nonce>`, create-only), or nil when the words name none
    /// or nothing here can read it. Read and save together end at `attachmentPatience` from
    /// the send's start, and the turn waits no longer, since a file is up to 20 MB; the save is
    /// asked within what is left of it, and one already sent to iCloud at the bound may still land; a file that cannot be read or sent in
    /// that time is marked and left out, and the answering device says it never arrived. The
    /// file's name is in no mark.
    private func sendAttachment(of text: String) -> Task<Void, Never>? {
        guard let read = attachmentData, let line = AttachmentLine.find(in: text) else { return nil }
        let database = self.database, device = self.device
        let bound = attachmentBound
        let deadline = ContinuousClock.now + .seconds(bound)
        return Task.detached(priority: .userInitiated) {
            // Read and save together end at the bound, counted from here: past it the turn goes
            // without the file, and the file is not sent after the turn.
            let ended = await Bounded.within(.seconds(bound)) { () -> Bool? in
                guard let data = await read(line) else { Perf.mark("turn.attachment.unread"); return true }
                // A sign-out, the attempt's end or the bound while the file was read
                // sends nothing.
                guard !Task.isCancelled else { return true }
                do {
                    // The save is given what is left of the bound, not a bound of its own.
                    let left = deadline - ContinuousClock.now
                    let seconds = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
                    guard seconds > 0 else { return true }
                    try await TurnAttachment.save(line, data: data, by: device, to: database.answering(within: seconds))
                    Perf.mark("turn.attachment.sent")
                } catch {
                    Perf.mark("turn.attachment.unsent")
                }
                return true
            }
            if ended == nil, !Task.isCancelled { Perf.mark("turn.attachment.late") }
        }
    }

    /// How long a limb's turn waits for its file to reach iCloud: 20 MB at a slow
    /// connection's 2 Mbit/s, with time over.
    static let attachmentPatience: TimeInterval = 120

    /// One tool call in full, by its id, of the reply a hub streamed for this phone's turn under
    /// `nonce`, asked of the hub that holds the lease as this phone last found it (`hubLease`):
    /// the hub keeps it in its memory, and this asks once per call opened. `.unreached` with no
    /// hub lease or no way to ask; only the hub's `no` is `.gone`.
    func askHubStep(nonce: String, id: String) async -> HubStepAnswer {
        // No lease found, or no way to ask, is no answer from the Mac: the line may ask again.
        guard let lease = hubLease, let askStep else { return .unreached }
        let wire = String(Self.turnMark(nonce).dropFirst("turn=".count))
        guard !wire.isEmpty else { return .unreached }
        return await askStep(lease, wire, id)
    }

    /// A limb's turn is in the log for a hub to answer: the hub is told so over the LAN, and once
    /// its pass has ended the log is read now rather than at the loop's next pass. Only a hub's
    /// lease that names an endpoint is nudged, and nothing waits on it: what it carries is the
    /// lease and the turn's mark, and a nudge that never arrives leaves the hub's poll and push and
    /// this device's loop to bring the same reply.
    ///
    /// A heads-up sent for the turn to that same lease (`tellHubComing`) carries the nudge on its
    /// connection, already open, naming the saved turn's ref; one the hub did not take, or whose
    /// connection went, leaves the nudge to go as ever.
    private func nudgeHub(_ outcome: LeaseOutcome, for person: Turn) {
        var coming = comings.removeValue(forKey: person.nonce)
        defer { coming?.cancel() }
        let lease: Lease
        switch outcome {
        case .held(let held): lease = held
        case .unreachable(let held): lease = held
        // Nobody runs the mind: the Mac that last did is told a turn waits for it to start,
        // though another device ran it since.
        case .vacant(let last):
            guard let mac = last.flatMap({ HolderProbe.isHub($0.holder) ? $0 : nil }) ?? LastHub.read(defaults) else {
                hubLease = nil
                return
            }
            lease = mac
        case .primary, .contended:
            hubLease = nil
            return
        }
        LastHub.keep(lease, defaults)
        guard lease.answers, lease.endpoint != nil else {
            hubLease = nil
            return
        }
        hubLease = lease
        guard let nudge else { return }
        let mark = Self.turnMark(person.nonce)
        let wire = String(mark.dropFirst("turn=".count))
        guard !wire.isEmpty else { return }
        // Taken up only by the lease it was sent to; any other is closed as this returns.
        let ahead = coming.flatMap { $0.lease.holder == lease.holder && $0.lease.epoch == lease.epoch ? $0 : nil }
        if ahead != nil { coming = nil }
        limbTurns[person.ref] = mark
        limbAsked[person.ref] = Date()
        onHubTurn?()
        let login = self.login, id = UUID(), ref = person.ref, nonce = person.nonce
        streamed.append(Streamed(nonce: person.nonce, ref: ref, mark: mark, login: login))
        Perf.mark("turn.nudge.begin \(mark)")
        nudges[id] = Task { [weak self] in
            let frames: @Sendable (ReplyFrame) async -> Void = { [weak self] frame in
                await self?.followHub(frame, for: ref, under: login)
            }
            let read: Bool
            if let ahead, let answered = await ahead.saved(ref, frames: frames) {
                read = answered
            } else {
                read = await nudge(lease, wire, frames)
            }
            guard let self else { return }
            self.nudges[id] = nil
            // The work row hears the hub's work on the turn is over however the nudge ended,
            // cancelled included, so its calls can be opened; a sign-out has emptied it already.
            self.onHubWork?(nonce, .ended)
            guard self.login == login, !Task.isCancelled else { return }
            Perf.mark("turn.nudge.end \(mark) \(read ? "read" : "no")")
            // The hub's pass on the turn is over, whatever it came to.
            self.onHub?(.gone(answering: [ref]))
            // A nudge that streamed nothing leaves nothing to draw; one that streamed words keeps
            // them until the log has the turn's reply or goes on from it some other way.
            self.streamed.removeAll { $0.ref == ref && $0.answering == nil }
            guard read else { return }
            // The hub said its pass is over: its mind asks this phone for nothing more on the turn.
            self.limbAsked[ref] = nil
            // The hub's pass has ended: its reply, if it wrote one, is in the log now. The zone's
            // change feed can be a moment behind the hub's save, so a streamed reply not found
            // yet is read for again, a second apart, three times at most.
            for attempt in 0..<4 {
                if attempt > 0 {
                    try? await Task.sleep(for: .seconds(1))
                    guard self.login == login, !Task.isCancelled,
                          self.streamed.contains(where: { $0.ref == ref && $0.answering != nil }) else { return }
                }
                if self.answeringLoop { await self.wake() } else { await self.refresh() }
                guard self.login == login, !Task.isCancelled else { return }
            }
        }
    }

    /// A reply a hub's mind is writing for a limb's turn of this device's (`ref`), as its nudge
    /// streams it (`ReplyFrame`). What it has written is kept as the guest's writing is
    /// (`ReplyWords`) and drawn in the same row; a spoken turn's is read as it comes through the
    /// same reader (`onWriting`), each telling extending the last. Provisional: the log's reply
    /// replaces it (`takeLanded`), and nothing is kept of it once the log has gone on from the turn.
    private struct Streamed {
        let nonce: String
        let ref: TurnRef
        /// `turn=` and the nonce's eight letters or digits, for the marks.
        let mark: String
        let login: Int
        /// The person turns the reply answers, from its `.turn` frame; nil until one names `ref`.
        var answering: [TurnRef]?
        var words = ReplyWords()
        /// A tool call began after the last words, so their last sentence is settled.
        var settled = false
        /// What the reader was last handed of it.
        var handed: String?
        /// Whether the turn was spoken, and so its reply read aloud, as the reply began.
        var spoken = false
        var drawnOnce = false
        var text: String { words.text }
    }

    /// A piece of the reply a hub is streaming for the limb's turn `ref`. Nothing under another
    /// login, for a turn this device holds no stream for, before a `.turn` that names `ref`, or
    /// once this device answers again itself (`handedBack` false, or the stream dropped).
    private func followHub(_ frame: ReplyFrame, for ref: TurnRef, under login: Int) {
        guard self.login == login, handedBack, let i = streamed.firstIndex(where: { $0.ref == ref }) else { return }
        // The log has the turn's reply or has gone on from it: the stream is late, and draws nothing.
        guard !turns.contains(where: { $0.parents.contains(ref) }) else { return }
        var entry = streamed[i]
        switch frame {
        case .turn(let refs):
            guard refs.contains(ref) else {
                entry.answering = nil
                streamed[i] = entry
                return
            }
            entry.answering = refs
            entry.words = ReplyWords()
            entry.settled = false
            entry.handed = nil
            entry.spoken = spokenNonces.contains(entry.nonce)
            onHub?(.began(pid: nil, answering: refs))
            onHubWork?(entry.nonce, .began)
        case .message:
            guard entry.answering != nil else { return }
            entry.words.begin()
            entry.settled = false
        case .text(let more):
            guard entry.answering != nil else { return }
            if entry.text.isEmpty { Perf.mark("turn.stream.first \(entry.mark)") }
            entry.words.append(more)
            entry.settled = false
        case .tool:
            guard entry.answering != nil else { return }
            entry.settled = !entry.text.isEmpty
        case .thinking(let thoughtID):
            guard entry.answering != nil else { return }
            onHub?(.update(.event(.thinking)))
            if let thoughtID { onHubWork?(entry.nonce, .thought(id: thoughtID, at: entry.text.count)) }
        case .using(let name, let path, let callID, let summary):
            guard entry.answering != nil else { return }
            onHub?(.update(.event(.toolUse(name: name, path: path))))
            if let callID { onHubWork?(entry.nonce, .call(id: callID, name: name, summary: summary ?? "", at: entry.text.count)) }
        case .used(let callID, let ok, let size):
            guard entry.answering != nil else { return }
            onHub?(.update(.event(.toolResult(isError: ok == false, text: ""))))
            if let callID { onHubWork?(entry.nonce, .result(id: callID, ok: ok ?? true, size: size ?? 0)) }
        case .cut:
            // The hub's mind was cut off on the reply, and none is to come from it: the row goes,
            // and so does the spoken wait, as for a turn that failed here.
            guard entry.answering != nil else { return }
            streamed.remove(at: i)
            Perf.mark("turn.stream.cut \(entry.mark)")
            onHub?(.gone(answering: entry.answering ?? []))
            onHubWork?(entry.nonce, .ended)
            onTurnFailure?(entry.nonce)
            if entry.handed != nil { onWriting?(nil, entry.nonce) }
            onTurnFailed?(entry.nonce)
            drawStreamed()
            return
        }
        streamed[i] = entry
        drawStreamed()
    }

    /// The stream the row draws: the first with words whose turn the log holds no reply to and
    /// has not gone on from, so a stream left behind by its turn hides none after it.
    private var rowStream: Int? {
        let continued = Set(turns.flatMap(\.parents))
        return streamed.firstIndex { $0.answering != nil && !$0.text.isEmpty && !continued.contains($0.ref) }
    }

    /// The row's stream (`rowStream`) is drawn, and its reader is handed what extends what it
    /// was last handed. A stream drawn behind another is drawn and read once the one before it
    /// gives way; one reply streamed down two limb turns' nudges (one reply continuing both) is
    /// drawn and read from the first alone, and both give way together, since the log's reply
    /// continues both turns.
    private func drawStreamed() {
        guard let i = rowStream else {
            streamedWriting = nil
            streamedNonce = nil
            return
        }
        var entry = streamed[i]
        if !entry.drawnOnce {
            entry.drawnOnce = true
            Perf.mark("turn.stream.drawn \(entry.mark)")
        }
        streamedWriting = entry.text
        streamedNonce = entry.nonce
        if entry.spoken, guestWriting == nil {
            let text = entry.settled ? entry.text + "\n" : entry.text
            if text != entry.handed, text.hasPrefix(entry.handed ?? "") {
                entry.handed = text
                onWriting?(text, entry.nonce)
            }
        }
        streamed[i] = entry
    }

    /// The streams whose turn the log now has a reply to or has gone on from, taken off the row
    /// at once: the caller tells their readers (`endStreamed`) after the reply has been offered.
    private func takeLanded() -> [Streamed] {
        guard !streamed.isEmpty else { return [] }
        let continued = Set(turns.flatMap(\.parents))
        let gone = streamed.filter { continued.contains($0.ref) }
        guard !gone.isEmpty else { return [] }
        streamed.removeAll { continued.contains($0.ref) }
        // The row now draws the next stream's words, if one has any; its reader is handed them
        // only once the landed reply has been offered and its own reader told (`endStreamed`).
        streamedWriting = rowStream.map { streamed[$0].text }
        streamedNonce = rowStream.map { streamed[$0].nonce }
        return gone
    }

    /// The readers of streams that have gone hear that nothing more is coming: after the log's
    /// reply was offered, which reads only what was not read as it streamed. Then the next
    /// stream, if any, is drawn and read.
    private func endStreamed(_ gone: [Streamed]) {
        guard !gone.isEmpty else { return }
        for entry in gone where entry.handed != nil { onWriting?(nil, entry.nonce) }
        drawStreamed()
    }

    /// Every stream goes. With `endingAfterRead` (this device answering itself, the guest
    /// beginning, the mind moved here) the hub may have saved the reply a reader was reading as it
    /// streamed, so the readers hear they ended only after the next read of the log has offered
    /// it (`streamsEnding`), and what was read is not read again; without (a sign-out)
    /// nothing is offered after, and they hear it at once, with every stream still waiting to.
    private func dropStreamed(endingAfterRead: Bool = false) {
        let gone = streamed
        streamed = []
        streamedWriting = nil
        streamedNonce = nil
        if endingAfterRead {
            streamsEnding += gone.filter { $0.handed != nil }
        } else {
            endStreamed(gone + takeEnding())
        }
    }

    /// The streams waiting to be told they ended (`streamsEnding`) that `matching` takes, taken.
    private func takeEnding(_ matching: (Streamed) -> Bool = { _ in true }) -> [Streamed] {
        let taken = streamsEnding.filter(matching)
        streamsEnding.removeAll(where: matching)
        return taken
    }

    /// A read that brought the reply to a limb's turn this device wrote marks it, once.
    private func markLimbReplies(in transcript: Transcript) {
        guard !limbTurns.isEmpty else { return }
        for turn in transcript.turns.values where turn.role == .assistant {
            for parent in turn.parents {
                limbAsked[parent] = nil
                if let mark = limbTurns.removeValue(forKey: parent) { Perf.mark("turn.limb.reply.shown \(mark)") }
            }
        }
    }

    /// A step of the turn in flight, as words on the screen. The person's turn shows the moment
    /// it is in the log, before the model has answered.
    private func show(_ step: TurnRunner.Progress, generation: Task<Bool, Never>?) {
        guard inFlight == generation else { return }
        switch step {
        case .heard: status = "Asking \(model.displayName)…"
        case .takingLease: status = "Checking this device is primary…"
        case .saving: status = "Saving what you said…"
        case .asking(let person):
            show(person)
            status = "Asking \(name(of: model))…"
        case .savingReply: status = "Saving the reply…"
        }
    }

    /// Why what was said is not saved yet, in words that fit the notice's two lines: iCloud being
    /// behind, or the log's own refusal (`TurnLogError`), which is not iCloud's.
    static func behind(_ error: any Error) -> String {
        error is TurnLogError
            ? "Part of this chat is missing; what was said here is kept."
            : "iCloud is behind; what was said here is saved when it is back."
    }

    /// Whether the reply to the turn said under `nonce` is one the guest finished and holds for
    /// the log, its save having failed for a reason of the database's and not a displacement.
    private func keptUnsaved(_ nonce: String, _ underlying: any Error) async -> Bool {
        if case TurnRunnerError.displaced = underlying { return false }
        guard underlying is RecordDatabaseError, let guest else { return false }
        let held = await guest.unsaved()
        guard let reply = held[nonce] else { return false }
        unsaved[nonce] = reply
        owedAhead.insert(nonce)
        return true
    }

    /// The guest has finished with words whose turn or reply iCloud has not taken: nothing more
    /// of the reply is coming to read aloud, and nothing waits for it to land. A reply that was
    /// written was read as it was written, so its landing later is not read again.
    private func settleHeard(_ nonce: String, replied: Bool) {
        heardEnded[nonce] = nil
        if writingSpoken == nonce {
            // A line break settles the last sentence (`Speaker.settled`), so it is read too.
            if replied, let reply = unsaved[nonce] { hand(reply + "\n") }
            onWriting?(nil, nonce)
            writingSpoken = nil
            handed = nil
            // Read as it was written, so its landing is not read again.
            if replied { spokenNonces.removeAll { $0 == nonce } }
        }
        onTurnFailed?(nonce)
    }

    /// What became of words given to the guest ahead of their turn.
    private func follow(_ heard: GuestHeard) {
        switch heard {
        case .began(let nonce):
            hearing = nonce
            givenAhead.insert(nonce)
            // The guest has taken the words again: something is coming for them.
            failedNonces.remove(nonce)
            cutOffAhead.remove(nonce)
        case .ended(let nonce, let reply) where takenBack.contains(nonce):
            // Words taken back: whatever the guest came to for them is nobody's to draw or read.
            _ = reply
            if hearing == nonce {
                dropWriting()
                hearing = nil
            }
        case .ended(let nonce, let reply):
            let drawn = !answeredElsewhere.contains(nonce) && !answered(nonce)
            if let reply, drawn { unsaved[nonce] = reply }
            if reply == nil, pending.contains(where: { $0.nonce == nonce }) { cutOffAhead.insert(nonce) }
            if hearing == nonce {
                // The reply is whole and held by its nonce now, or there is none: either way
                // the row for what is being written is done with. The reader is told below.
                if reply != nil { guestWriting = nil } else { dropWriting() }
                hearing = nil
            }
            // A turn still being run hears of its end from the runner. One that is not — its
            // save failed while the guest wrote, or it waits behind the line's head — ends here.
            if busy, pending.first?.nonce == nonce {
                heardEnded[nonce] = reply != nil
            } else if drawn {
                // The line stopped on these words with iCloud behind, and the guest's turn on them
                // has now ended with no reply: nothing is coming for them until the line goes
                // again. Only the head, which is what stopped the line; words queued behind it are
                // still waiting their turn.
                if reply == nil, !busy, pending.first?.nonce == nonce, !said(nonce) { failedNonces.insert(nonce) }
                settleHeard(nonce, replied: reply != nil)
            }
        }
    }

    /// Keeps `writing` to what the guest has written of the turn it is answering: every
    /// message's words so far, the ones before a tool call included, as the reply will be
    /// written to the log (`ReplyWords`, which the bridge writes it from too).
    ///
    /// Whoever reads it aloud is handed that same text and nothing else, so a string that only
    /// ever grows: a new message adds nothing until it has words, and then the paragraph break
    /// comes with them. A tool call ends its message's words, so they are handed again as it
    /// begins (`.toolCallBegan`, the turn's own and before its input streams) with a line break
    /// after them, which settles their last sentence (`Speaker.settled`): what was
    /// written before a tool is read as the tool is called. Not at a text block's end: a message
    /// can carry more than one, run on with nothing between them (a server tool's search between
    /// two), and a break after the first would be a sentence the reply does not have.
    private func follow(_ activity: GuestActivity) {
        switch activity {
        case .update(.event(.writing)), .update(.event(.toolCallBegan)):
            if let hearing, answeredElsewhere.contains(hearing) || takenBack.contains(hearing) { return }
        default:
            break
        }
        switch activity {
        case .began(_, let answering, let heard):
            // Words given ahead that another device answers: nothing of the guest's turn on them
            // is drawn or read, and the row stays whatever it is.
            if let heard, answeredElsewhere.contains(heard) { return }
            // A reply is on its way for these: no longer stopped.
            replyFailed.subtract(answering)
            // The guest answers here: a reply a hub streamed gives way to it, and its reader hears
            // it ended after the next read, which offers a reply the hub saved meanwhile first.
            dropStreamed(endingAfterRead: true)
            guestWriting = nil
            handed = nil
            words = ReplyWords()
            if !answering.isEmpty { hearing = nil }
            writingSpoken = hearing.flatMap { spokenNonces.contains($0) ? $0 : nil }
                ?? turns.last { answering.contains($0.ref) && spokenNonces.contains($0.nonce) }?.nonce
            // The guest's own words of the same turn take over its reader at once.
            if let writingSpoken { endStreamed(takeEnding { $0.nonce == writingSpoken }) }
        case .update(.event(.writingBegan)):
            words.begin()
        case .update(.event(.writing(let more))):
            if guestWriting == nil { Perf.mark("turn.text.first") }
            words.append(more)
            let written = words.text
            guestWriting = written
            hand(written)
        case .update(.event(.toolCallBegan)):
            // The message's words are whole, so their last sentence is too. A message that wrote
            // none, or calls a second tool, hands nothing new.
            let written = words.text
            if !written.isEmpty { hand(written + "\n") }
        case .update(.ended(let end)):
            // A turn that ended with no reply leaves nothing to land; one that answered is
            // replaced by its turn when that is shown.
            if case .answered(let result) = end {
                if let window = result.window { self.window = window }
            } else {
                // A reply being read aloud when the guest's turn ends with an error result is a
                // failure's: told so before the reading hears the words have stopped, and again,
                // once, by the attempt. The result is the one end the bridge recovers nothing
                // from; a process that exited or went silent has its transcript read, and a
                // reply found there is the turn answered, not failed.
                if let writingSpoken, case .failed(.result) = end { onTurnFailure?(writingSpoken) }
                dropWriting()
            }
        case .update, .gone:
            break
        }
    }

    /// Hands the reader `text` of the spoken turn being written, when it extends what it was last
    /// handed and is not that: a whitespace message after a settle at a tool call leaves the
    /// words short of the line break the reader already has, and is nothing new to read.
    private func hand(_ text: String) {
        guard let writingSpoken, text != handed, text.hasPrefix(handed ?? "") else { return }
        handed = text
        onWriting?(text, writingSpoken)
    }

    /// What was drawn of a reply goes, and whoever was reading it aloud is told no more comes.
    private func dropWriting() {
        guestWriting = nil
        words = ReplyWords()
        if let writingSpoken { onWriting?(nil, writingSpoken) }
        writingSpoken = nil
        handed = nil
    }

    private func show(_ turn: Turn) {
        // The row gives way to the turn; the reader hears of the end after the reply was offered.
        if turn.role == .assistant { guestWriting = nil }
        defer { if turn.role == .assistant { dropWriting() } }
        guard !turns.contains(where: { $0.ref == turn.ref }) else { return }
        turns.append(turn)
        if turn.role == .assistant { replyFailed.subtract(turn.parents) }
        // A streamed reply whose turn this continues goes as the turn is drawn, its reader told
        // after the turn was offered (`settleStreamed`, deferred to after `seen`).
        let gone = turn.role == .assistant ? takeLanded() : []
        defer { endStreamed(gone) }
        // A reply in the log is drawn as the turn it is, and no longer as one iCloud is behind on.
        if turn.role == .assistant {
            for person in turns where person.role == .person && turn.parents.contains(person.ref) {
                unsaved[person.nonce] = nil
                heardEnded[person.nonce] = nil
            }
        }
        seen(turn)
    }

    /// A reply the handler has not been given. Offered once, whichever path brought it; with no
    /// handler installed it is left unoffered, for whichever one is installed next.
    private func seen(_ turn: Turn) {
        if turn.role == .assistant { onLanded?(turn) }
        guard turn.role == .assistant, let onReply, !offered.contains(turn.ref) else { return }
        if onReply(turn) { offered.insert(turn.ref) }
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case TurnRunnerError.displaced:
            "Another device took over mid-reply. Your words are in the log."
        case let error as GuestBridgeError:
            error.description
        default:
            TranscriptStore.message(for: error)
        }
    }

    /// Keeps the screen current and answers what waits in the log, until the calling task is
    /// cancelled. The log's own path for a limb's words: a watch, a pad or a second phone appends
    /// the person's turn, and this device, as primary, answers it here. A reply that failed
    /// earlier, on this device or any other, is answered on the next pass too, so nothing said
    /// stays unanswered while a primary is awake. A line that stopped on a failure is sent again
    /// from here too, backing off while it keeps failing (`retryBackoff`), so a turn that did not
    /// go on a bad minute goes when the minute is over, with nobody pressing anything.
    ///
    /// `wake()` cuts the pause short: the next pass runs now rather than at the end of the
    /// interval. It never runs a pass of its own, so passes never overlap.
    func answering(every interval: Duration) async {
        let login = self.login, epoch = life.epoch
        loops += 1
        // The wakes this loop's pass is serving.
        var served: [CheckedContinuation<Void, Never>] = []
        defer {
            loops -= 1
            served.forEach { $0.resume() }
            // A wake no pass has taken up is the other loop's to serve, while there is one.
            if loops == 0 {
                let left = wakers
                wakers = []
                left.forEach { $0.resume() }
            }
        }
        // The login's end ends the loop: whatever answers next is the next login's.
        while !Task.isCancelled, self.login == login, goesOn(epoch) {
            // A wake asked for before this pass began is served by it; one asked for during it
            // may have missed what this pass read, so it gets the next.
            woken = false
            served = wakers
            wakers = []
            await passMemory()
            let read = await refresh()
            // The log as this pass read it, which is what the runner is asked by; a stopped line
            // sent below moves the log past it, so a pass with one waiting goes by nothing, and
            // a pass with a turn in flight goes by nothing either.
            let justRead = read && !busy && !hasWaiting ? lastRead : nil
            // A line that stopped on a failure goes again from here, on the loop's own time, once
            // the log can be read at all.
            if read { await retryStoppedLine(every: interval) }
            guard self.login == login else { return }
            // The guest is warmed as the chat runs, so it is up by the time the words are; this
            // waits for nothing.
            if let guest, runsMind() { Task { await guest.warm() } }
            await keepLease(under: epoch)
            let hasWork = await passHasWork(by: justRead)
            // Asked again after that wait: a pass begun now would be the next login's.
            guard self.login == login, goesOn(epoch) else { return }
            var next = interval
            if hasWork {
                await answerPending()
                // A turn waiting on this device's place in the order is answered then, not at the
                // interval.
                if let claims = await runner?.claimsIn { next = min(interval, .seconds(max(claims, 0.05))) }
            } else {
                // The log read whole with nothing to answer, which is all a pass that ran would
                // have found: a pass's failure is no longer true.
                clearPassFailure()
                // A hub's claim a heartbeat found while nothing was said is kept for the next
                // launch, which would otherwise give the guest its first words ahead of the hub.
                if let runner { keepStanding(of: runner, under: login) }
                await refreshUnfinished()
            }
            served.forEach { $0.resume() }
            served = []
            // One that ended during its pass takes no pause: the one in progress may be the next
            // loop's, which is the one a wake cuts short.
            guard !Task.isCancelled, self.login == login, goesOn(epoch) else { return }
            if woken { continue }
            let pausing = Task { [pause, next] in try await pause(next) }
            sleeping = pausing
            let slept = await withTaskCancellationHandler { await pausing.result } onCancel: { pausing.cancel() }
            if sleeping == pausing { sleeping = nil }
            if case .failure = slept, !woken { return }
        }
    }

    /// Whether the runner has anything to do, by the log as this pass read it: a head the
    /// person's that the brain does not hold as cut off, a reply the brain owes, or words it said
    /// unasked that this device may write now (`TurnRunner.maySayUnasked`). The runner's
    /// first act is to read the log again, a round trip and a fetch by ID, so a pass whose own
    /// read was whole and showed none of them does not ask it, and a turn landing between that read
    /// and the next pass is answered then, or on a push's wake, as one landing just after the
    /// runner's read would be. With no read to go by, or before a runner is made, which is the
    /// first thing a launch asks of iCloud, the runner is asked.
    private func passHasWork(by read: Transcript?) async -> Bool {
        // Asked first, whatever the log shows: asking is what has the brain keep them on disk.
        let unasked = await brain.unasked() != nil
        guard let runner, let read, read.isComplete else { return true }
        if TurnRunner.awaitsReply(read, skipping: await brain.unresolved()) { return true }
        if await brain.owed() != nil { return true }
        guard unasked, TurnRunner.hasRoomForUnasked(read) else { return false }
        return await runner.maySayUnasked()
    }

    /// Asks the answering loop for a pass now, and returns once that pass has run: a silent push
    /// saying the log moved lands here. Returns at once when no loop is running, since nothing is
    /// answering to wake.
    func wake() async {
        guard answeringLoop else { return }
        woken = true
        sleeping?.cancel()
        await withCheckedContinuation { wakers.append($0) }
    }

    /// A turn was left for a Mac to start the mind for: once its place has passed, a pass here
    /// answers it if no Mac has (`TurnRunner.claimsIn`). It is cancelled as a pass is.
    private func answerIfNobodyDoes() {
        let epoch = life.epoch, pause = self.pause, runner = self.runner
        let waiting = Task { [weak self] in
            let place = await runner?.placeAfterMacs ?? ClaimOrder.step
            guard (try? await pause(.seconds(place + 0.1))) != nil else { return }
            guard let self, self.goesOn(epoch), !Task.isCancelled else { return }
            self.handOff = nil
            if self.answeringLoop { await self.wake() } else { await self.answerPending() }
        }
        handOff?.cancel()
        handOff = waiting
    }

    static let leavingPasses = 3

    /// The app is leaving the front while a turn waits for a Mac to start the mind: the wait would
    /// be suspended with the app, so this device answers now if no Mac has. Nil when nothing waits;
    /// otherwise the pass, which the way out holds the guest up for until it has the turn
    /// (`GuestLifecycle.handingOff`).
    func answerBeforeLeaving() -> Task<Void, Never>? {
        guard let handOff, let runner else { return nil }
        handOff.cancel()
        self.handOff = nil
        let epoch = life.epoch, pause = self.pause
        return Task {
            // The zone's feed can be a moment behind the save, and a pass then finds nothing.
            for _ in 0..<Self.leavingPasses {
                guard goesOn(epoch) else { return }
                await runner.hurry()
                await answerPending()
                guard turns.last?.role == .person, (try? await pause(.seconds(1))) != nil else { return }
            }
        }
    }

    /// One pass: if the log's newest turns are the person's with no reply, answer them as primary.
    /// The pass is a task of its own, so a sign-out can cancel it as it cancels a send; cancelling
    /// the caller cancels it too.
    func answerPending() async {
        guard !busy else { return }
        let login = self.login, epoch = life.epoch
        let pass = Task { await self.pass(under: login, epoch) }
        passes.insert(pass)
        await withTaskCancellationHandler { await pass.value } onCancel: { pass.cancel() }
        passes.remove(pass)
    }

    private func pass(under login: Int, _ epoch: LoginLife.Epoch) async {
        do {
            if runner == nil {
                try await ensureZone()
                guard self.login == login else { return }
                runner = try await makeRunner()
            }
            guard let runner, self.login == login else { return }
            defer { keepStanding(of: runner, under: login) }
            let changes = shared.changes, kept = model
            let answered = try await runner.answerPending(since: try await self.mark(of: runner, under: epoch), choosingFrom: { [weak self] said in
                await self?.chosen(said: said, since: changes) ?? kept
            })
            // A sign-out during the pass: what it found is for a screen that has gone.
            guard self.login == login else { return }
            clearPassFailure()
            if let reply = answered {
                // This device answered: the lease is its own, and the line is given ahead again.
                handedBack = false
                show(reply)
                dropStreamed(endingAfterRead: true)
                // What this pass's write was about is in the log; a line stopped on a failure is
                // not, and its failure stands until the drain.
                if !hasWaiting { failure = nil }
                await refresh()
                // The reply is in the log, so anything the turn left in the memory goes out now.
                await passMemory()
            }
            await refreshUnfinished()
        } catch TurnRunnerError.notPrimary {
            // Another device holds the lease and this one has yielded to it; that device answers.
            // The runner read the log and asked the lease to find that out, so iCloud answered
            // this pass, and a line saying the last one failed is no longer true.
            guard self.login == login else { return }
            clearPassFailure()
        } catch TurnRunnerError.displaced {
            // Another device took the lease as the reply was ready; it answers. The refusal is
            // iCloud's answer to this pass, so a line saying the last one failed is no longer true.
            guard self.login == login else { return }
            dropWriting()
            clearPassFailure()
        } catch is CancellationError {
            return
        } catch {
            guard self.login == login else { return }
            dropWriting()
            if case TurnRunnerError.answerFailed(let answering, let underlying) = error {
                // The turns the pass asked the brain to answer, as the runner read them: their
                // reply has stopped. The pass held the lease to ask, so this device answers them.
                // Save when the bridge refused for an owed reply: the next pass writes it, then
                // answers them; and save a pass that was stopped, which failed nothing.
                failure = Failure(words: Self.describe(underlying), source: .pass)
                if underlying as? GuestBridgeError != .failed(GuestBridge.owedFirst), !Task.isCancelled {
                    replyFailed.formUnion(answering.map(\.ref))
                }
            } else {
                failure = Failure(words: Self.describe(error), source: .pass)
            }
            await refreshUnfinished()
        }
    }

    /// The person's turns in the log whose reply has stopped: it failed here, or the guest was cut
    /// off answering (`unfinished`), and no reply is in the log or on its way, nor has the log gone
    /// on from the turn. Drawn as failed, with a way to ask again in the margin (`answerAgain`):
    /// nothing else brings their reply while iCloud or the model is out of reach.
    var repliesStopped: Set<TurnRef> {
        var refs = replyFailed
        if let unfinished { refs.insert(unfinished.ref) }
        return Set(refs.filter { ref in
            guard let person = turns.first(where: { $0.ref == ref && $0.role == .person }) else { return false }
            // A reply the guest holds or is writing is on its way: no turn it answers is red.
            return !movedPast(person.nonce) && unsaved[person.nonce] == nil && hearing != person.nonce
        })
    }

    /// The margin's way to ask again for a stopped reply: a turn the guest was cut off answering
    /// through `askAgain`, the one way such a turn is sent a second time; any other by the
    /// answering pass, now. No turn is written and no nonce made: the turn stays the log's.
    func answerAgain(_ ref: TurnRef) async {
        if unfinished?.ref == ref { await askAgain(); return }
        guard replyFailed.contains(ref) else { return }
        await runner?.personAsked()
        if answeringLoop { await wake() } else { await answerPending() }
    }

    /// A pass completed or found another device answers, or the loop's read showed it had nothing
    /// to do, so a line saying the last pass failed is no longer true. Any other failure stands,
    /// and so does a pass's while anything said here is still owed the log, words on the line
    /// or a reply (`stillOwed`): a pass that failed can have put its line up over a turn's, and
    /// the line is the person's sight of what is owed until the drain sends the words or the
    /// reply is in the log.
    private func clearPassFailure() {
        if failure?.source == .pass, pending.isEmpty, stillOwed.isEmpty { failure = nil }
    }

    /// Reads which of the log's turns the brain holds as cut off, for the control that asks again.
    private func refreshUnfinished() async {
        let refs = await brain.unresolved()
        unfinished = refs.isEmpty ? nil : turns.last { refs.contains($0.ref) }
    }

    /// The person chose to ask again the turn the guest was cut off answering: it is sent once
    /// more, now, by the answering pass. This is the only way such a turn is sent a second time.
    func askAgain() async {
        guard unfinished != nil, let guest else { return }
        await guest.askAgain()
        await runner?.personAsked()
        unfinished = nil
        failure = nil
        if answeringLoop { await wake() } else { await answerPending() }
    }

    /// Goes by a lease claimed for this device at the person's word (`runHere`),
    /// so the harness runs on that claim's epoch rather than making a second claim the displaced
    /// device never yielded to.
    func adopt(_ lease: PrimaryLease) {
        self.lease = lease
        // This device answers from here: nothing a hub streams is drawn, and a reader of one hears
        // it ended after the next read, which offers a reply the hub saved meanwhile first.
        nudges.values.forEach { $0.cancel() }
        nudges = [:]
        closeComings()
        hubLease = nil
        dropStreamed(endingAfterRead: true)
        // What was read before this device was last primary says nothing of the log now: another
        // device answered meanwhile. The transcript stays drawn; whether the log is empty is not
        // decided again until it has been read again.
        hasRead = false
        arriving = false
        lastRead = nil
        reads += 1
    }

    /// Takes the mind to this device, as the person asked ("Run Topo here"): whichever device runs
    /// it stops answering, and this one answers from here on. False, with `failure` saying why,
    /// when it could not be had.
    @discardableResult
    func runHere() async -> Bool {
        guard runsMind(), leaving == 0 else { return false }
        let login = self.login, epoch = life.epoch
        do {
            if runner == nil {
                try await ensureZone()
                let made = try await makeRunner()
                guard self.login == login, epoch.isCurrent, leaving == 0 else { return false }
                if runner == nil { runner = made }
            }
            guard let runner else { return false }
            // The mark before the login is asked of, as in `mark(of:under:)`.
            let mark = await runner.leaseMark
            guard self.login == login, epoch.isCurrent, leaving == 0 else { return false }
            // Asked for before the take, so no turn is given to the guest ahead of it.
            await guest?.expectMove()
            guard self.login == login, epoch.isCurrent, leaving == 0 else { return false }
            let outcome = try await runner.takeHere(since: mark)
            guard self.login == login, epoch.isCurrent, leaving == 0 else { return false }
            guard case .primary = outcome else {
                failure = Failure(words: "Another device took Topo just now. Try again in a moment.")
                return false
            }
            standing = .mine
            handedBack = false
            adopt(leaseOfThisDevice())
        } catch {
            guard self.login == login, epoch.isCurrent else { return false }
            failure = Failure(words: Self.describe(error))
            return false
        }
        if answeringLoop { await wake() }
        return true
    }

    /// Whether another device ran the mind when this one last asked, so moving it here is a thing
    /// to offer.
    var runsElsewhere: Bool { standing != .mine }

    private func makeRunner() async throws -> TurnRunner {
        let writer = try await log.writer(for: device)
        self.writer = writer
        return TurnRunner(log: log, writer: writer, lease: leaseOfThisDevice(), brain: brain, standing: standing,
                          runsMind: runsMind)
    }

    /// The one lease of this device's the harness holds, made the first time it is asked for: the
    /// look a launch makes before it has a runner and the runner it then makes share it.
    private func leaseOfThisDevice() -> PrimaryLease {
        if let lease { return lease }
        let lease = PrimaryLease(database: database, device: device, endpoint: nil, answers: true, probe: HolderProbe(for: device),
                                 sleep: leaseSleep)
        self.lease = lease
        return lease
    }

    /// What the diagnostics screen shows: everything a failed or silent turn could be blamed on.
    struct Diagnostics {
        var rows: [(String, String)]
    }

    /// Where the records live, in words, for the diagnostics screen; the app sets it from its
    /// route (`AppRecords`). Nil where there is only CloudKit.
    nonisolated(unsafe) static var recordsWhere: (@Sendable () async -> String)?

    func diagnostics() async -> Diagnostics {
        var rows: [(String, String)] = []
        rows.append(("Device", device.rawValue))
        rows.append(("Runs the mind", !runsMind() ? "no, not signed in to Claude" : standing == .mine ? "yes" : "not now"))
        rows.append(("Container", TopoCloudKit.containerIdentifier))
        rows.append(("iCloud account", await TopoCloudKit.accountStatus()))
        if let recordsWhere = Self.recordsWhere { rows.append(("Records", await recordsWhere())) }
        rows.append(("Turn in flight", busy ? (status ?? "yes") : "none"))
        rows.append(("Waiting to send", pending.isEmpty ? "none" : pending.map(\.text).joined(separator: " | ")))
        rows.append(("Last error shown", error ?? "none"))
        if let lease {
            let primary = await lease.isPrimary()
            if let held = await lease.held {
                rows.append(("Lease", "\(held.holder.rawValue) epoch \(held.epoch), expires \(Self.clock(held.expiresAt))"))
            } else {
                rows.append(("Lease", "not held by this device"))
            }
            rows.append(("This device primary", primary ? "yes" : "no"))
        } else {
            rows.append(("Lease", "not yet claimed; no turn has run"))
        }
        if let record = try? await database.fetch(Lease.recordID), let server = Lease(record: record) {
            rows.append(("Lease record", "\(server.holder.rawValue) epoch \(server.epoch), expires \(Self.clock(server.expiresAt))"))
        } else {
            rows.append(("Lease record", database.lastError == nil ? "none" : "could not read"))
        }
        rows.append(("Last CloudKit error", database.lastError.map { "\(Self.clock($0.at)) \($0.message)" } ?? "none"))
        rows.append(("Last CloudKit success", database.lastSuccess.map(Self.clock) ?? "none"))
        rows.append(("Brain", await brain.describe()))
        rows.append(("Unfinished turn", unfinished.map { "\($0.ref): \(unfinishedWords ?? "")" } ?? "none"))
        rows.append(("Claude login", LoginCache(defaults: defaults).status?.summary ?? "signed out"))
        rows.append(("Model", "\(name(of: model)) (\(model.rawValue))"))
        rows.append(("Turns on screen", "\(turns.count)"))
        return Diagnostics(rows: rows)
    }

    private static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
    }

    /// `limbInfo` on a device that is not signed in to Claude, which starts nothing itself.
    static func clientInfo(_ outcome: LeaseOutcome) -> String {
        if case .vacant = outcome { return "Saved. A device signed in to Claude will answer." }
        return limbInfo(outcome)
    }

    /// What the chat says when a turn went into the log for another device's primary to answer:
    /// the words are saved, who answers them, and that the reply comes here. It is a notice in the
    /// navigation bar, so it is short enough for two lines beside the badge on the narrowest phone.
    /// A lease that says it answers is never out of reach while it is fresh (`HolderProbe`).
    static func limbInfo(_ outcome: LeaseOutcome) -> String {
        switch outcome {
        case .primary: "Saved. The reply will appear here."
        case .held(let lease) where HolderProbe.isHub(lease.holder),
             .unreachable(let lease) where HolderProbe.isHub(lease.holder):
            "Saved. Your Mac will answer here."
        case .vacant: "Saved. Starting Topo…"
        case .held(let by): "Saved. \(by.holder.rawValue) will answer here."
        case .unreachable(let lease): "Saved. \(lease.holder.rawValue) will answer; it's out of reach now."
        case .contended: "Saved. Another device will answer here."
        }
    }
}

/// Where the guest's activity goes on its way to the screen: the bridge is made before the harness,
/// so it tells this, and the harness hands it on to whoever set `onGuest`.
@MainActor
final class GuestRelay {
    var handler: (@MainActor (GuestActivity) -> Void)?
    /// The harness's own ear, for the reply as it is written (`Harness.writing`).
    var writing: (@MainActor (GuestActivity) -> Void)?
    /// And for what became of words given to the guest ahead of their turn.
    var heard: (@MainActor (GuestHeard) -> Void)?
    nonisolated init() {}
    func tell(_ what: GuestHeard) { heard?(what) }
    func tell(_ activity: GuestActivity) {
        writing?(activity)
        handler?(activity)
    }
}

/// The database with a memory: the last error any call raised and the last time one worked,
/// for the diagnostics screen. Everything else passes straight through.
final class RecordingDatabase: RecordDatabase, @unchecked Sendable {
    struct Failure { var at: Date; var message: String }

    private let base: any RecordDatabase
    private let lock = NSLock()
    private var _lastError: Failure?
    private var _lastSuccess: Date?

    init(_ base: any RecordDatabase) { self.base = base }

    var lastError: Failure? { lock.withLock { _lastError } }
    var lastSuccess: Date? { lock.withLock { _lastSuccess } }

    func save(_ records: [Record]) async throws -> [Record] {
        try await noting(Self.save(records)) { try await base.save(records) }
    }
    func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] {
        try await noting(Self.fetch(ids)) { try await base.fetch(ids) }
    }
    func query(_ query: RecordQuery) async throws -> [Record] {
        try await noting("query \(query.type)") { try await base.query(query) }
    }
    func records(ofType type: String) async throws -> [Record] {
        try await noting("records \(type)") { try await base.records(ofType: type) }
    }

    /// The base's bounded saves and fetches, noted here like the rest: the lease asks for
    /// these, and a wrapper that answered with itself would leave its requests unbounded.
    func answering(within seconds: TimeInterval) -> any RecordDatabase {
        Bounded(recording: self, base: base.answering(within: seconds))
    }

    private struct Bounded: RecordDatabase {
        let recording: RecordingDatabase
        let base: any RecordDatabase
        func save(_ records: [Record]) async throws -> [Record] {
            try await recording.noting(RecordingDatabase.save(records)) { try await base.save(records) }
        }
        func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] {
            try await recording.noting(RecordingDatabase.fetch(ids)) { try await base.fetch(ids) }
        }
        func query(_ query: RecordQuery) async throws -> [Record] { try await recording.query(query) }
        func records(ofType type: String) async throws -> [Record] { try await recording.records(ofType: type) }
        func answering(within seconds: TimeInterval) -> any RecordDatabase { recording.answering(within: seconds) }
    }

    /// Every call the turn log, the lease and the rest make of iCloud, in the `cloud` category:
    /// a failure at the default level, with its mapped case and CloudKit's code; at debug every
    /// call, with its time and what it touched. Record ids and types, never a field.
    fileprivate func noting<T>(_ what: @autoclosure () -> String, _ call: () async throws -> T) async throws -> T {
        let started = ContinuousClock.now
        func took() -> String { "\(Int((ContinuousClock.now - started) / .milliseconds(1))) ms" }
        do {
            let value = try await call()
            lock.withLock { _lastSuccess = Date() }
            Self.log.detail("\(what()) ok in \(took())")
            return value
        } catch {
            // A compare-and-set that lost is the protocol working, not a fault.
            switch error {
            case RecordDatabaseError.serverRecordChanged, RecordDatabaseError.unknownItem:
                Self.log.detail("\(what()) lost in \(took()): \(CloudLog.describe(error))")
            default:
                lock.withLock { _lastError = Failure(at: Date(), message: Self.describe(error)) }
                Self.log.error("\(what()) failed in \(took()): \(CloudLog.describe(error))")
            }
            throw error
        }
    }

    static let log = TopoLog(.cloud)

    /// A call's words: the ids it names, as far as a line holds them.
    static func save(_ records: [Record]) -> String { "save \(names(records.map(\.id)))" }
    static func fetch(_ ids: [RecordID]) -> String { "fetch \(names(ids))" }
    static func names(_ ids: [RecordID]) -> String {
        let shown = ids.prefix(4).map(\.name).joined(separator: ", ")
        return ids.count > 4 ? "\(ids.count) records: \(shown), …" : "\(ids.count == 1 ? "" : "\(ids.count) records: ")\(shown)"
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case RecordDatabaseError.unavailable(let underlying): "unavailable: \(underlying)"
        case RecordDatabaseError.rejected(let underlying): "rejected: \(underlying)"
        default: "\(error)"
        }
    }
}

/// A heads-up to a hub (`Harness.headsUp`): its connection is the one the turn's nudge goes down
/// once the turn is saved.
protocol HubHeadsUp: AnyObject, Sendable {
    /// The lease the heads-up was sent to.
    var lease: Lease { get }
    /// The turn is saved as `ref`: the nudge down the heads-up's connection, with the reply's
    /// frames handed to `frames` as the hub streams them, answering true once the hub's pass has
    /// ended. Nil for anything else (the hub did not take the heads-up, answered the line `no`, or
    /// its connection went): the nudge goes the usual way.
    func saved(_ ref: TurnRef, frames: @escaping @Sendable (ReplyFrame) async -> Void) async -> Bool?
    /// Closes the heads-up: the hub's wait for its turn ends.
    func cancel()
}

/// The last Mac's lease this device was told of, kept across launches: where a turn is said to be
/// waiting when nobody runs the mind and another device ran it last. An address that has changed
/// since costs a nudge that does not arrive.
enum LastHub {
    static let key = "topo.harness.lastHub"

    static func keep(_ lease: Lease, _ defaults: UserDefaults) {
        guard HolderProbe.isHub(lease.holder), lease.answers, let endpoint = lease.endpoint else { return }
        defaults.set(["holder": lease.holder.rawValue, "endpoint": endpoint, "epoch": lease.epoch], forKey: key)
    }

    static func read(_ defaults: UserDefaults) -> Lease? {
        guard let kept = defaults.dictionary(forKey: key), let holder = kept["holder"] as? String,
              let endpoint = kept["endpoint"] as? String, let epoch = kept["epoch"] as? Int64 else { return nil }
        return Lease(holder: DeviceID(holder), endpoint: endpoint, epoch: epoch, expiresAt: .distantPast, answers: true)
    }
}
#endif
