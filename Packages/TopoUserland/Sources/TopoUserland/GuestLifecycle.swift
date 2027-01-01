import Foundation

/// iOS's background time as the lifecycle asks for it: `UIApplication` in the app, a double in
/// the suite.
@MainActor
public protocol BackgroundTime: AnyObject {
    /// Asks for background time; `expiration` is iOS's handler for its running out. Answers
    /// `GraceBudget.refused` when iOS will not give any.
    func begin(expiration: @escaping @MainActor () -> Void) -> Int
    func end(_ task: Int)
    /// `backgroundTimeRemaining`: infinite in the foreground, and inside `DidEnterBackground`
    /// itself, finite from the first tick after.
    var remaining: TimeInterval { get }
}

/// iOS's continued-processing task for a turn (`BGContinuedProcessingTask`): the app's wrapper of
/// it, a double in the suite. It keeps the app running behind another app until it is completed
/// or iOS expires it — the person's cancel in the system's pill included.
@MainActor
public protocol ContinuedTask: AnyObject {
    /// Sets iOS's handler for the task's expiry.
    func onExpiry(_ handler: @escaping @MainActor () -> Void)
    func complete(success: Bool)
}

/// How a turn's continued-processing task reports progress: iOS expires a task whose progress
/// stops moving, and a turn's length is not known, so the fraction rises with time alone —
/// `t / (t + halfway)` of `total` units — and never reaches the end before the turn does. One
/// unit at least changes per `tick` for the first three hours.
public enum TurnProgress {
    public static let total: Int64 = 1_000_000
    public static let tick: Duration = .seconds(2)
    /// When the bar is half full.
    public static let halfway: TimeInterval = 60

    public static func completed(after elapsed: TimeInterval) -> Int64 {
        guard elapsed.isFinite, elapsed > 0 else { return 0 }
        return min(total - 1, Int64((Double(total) * elapsed / (elapsed + halfway)).rounded(.down)))
    }
}

/// How the grace is spent. Measured on an iPhone 15 Pro (sprint P0): iOS grants 29.2–29.3 s after
/// `DidEnterBackground`, the expiration handler fires with about 5 s still showing, so about 26 s
/// is usable, and ending Claude Code takes 3–4 s. The process is ended with 8 s of the usable time
/// left, so the teardown lands well inside it.
public enum GraceBudget {
    /// What `BackgroundTime.begin` answers when iOS refuses (`UIBackgroundTaskIdentifier.invalid`).
    public static let refused = 0
    /// When the remaining time is first read: `backgroundTimeRemaining` is infinite inside the
    /// notification and finite a tick later.
    public static let firstTick: Duration = .seconds(1)
    /// What iOS's expiration handler leaves on the clock when it fires.
    public static let expiryMargin: TimeInterval = 5
    /// The usable time kept back for the teardown.
    public static let reserve: TimeInterval = 8
    /// What is assumed when the reading is not a grant (still infinite, or absurd): the measured
    /// grant less the tick already spent.
    public static let assumedRemaining: TimeInterval = 28
    /// How long a teardown may take to be confirmed: the reserve less a second for ending the
    /// background task after it.
    public static let teardownBound: Duration = .seconds(7)
    /// The same once the expiration handler has fired: what the handler leaves, less a second.
    public static let expiredTeardownBound: Duration = .seconds(4)
    /// How long after the expiration handler the background task is held for a teardown still
    /// running before it is ended without it: just short of what the handler leaves.
    public static let expiryHold: Duration = .milliseconds(4_500)

    /// Whether a `backgroundTimeRemaining` reading is a grant rather than the foreground's infinity.
    public static func isGrant(_ remaining: TimeInterval) -> Bool {
        remaining.isFinite && remaining <= 600
    }

    /// How long a turn in flight may run, from the first tick, before the process is ended.
    public static func teardownDelay(remaining: TimeInterval) -> Duration {
        let reading = isGrant(remaining) ? remaining : assumedRemaining
        return .milliseconds(Int64((max(0, reading - expiryMargin - reserve) * 1000).rounded()))
    }
}

/// The app's lifecycle, carried to the session: the foreground starts (or keeps) the resident
/// process, and the background asks iOS for time, reads how much it got a tick later, gives the
/// session that budget less the reserve, and ends the background task once the session answers —
/// the process ended and confirmed, or kept because the app came back. Each foreground and
/// background is a generation the session is told, so the two can never act out of order on it.
@MainActor
public final class GuestLifecycle {
    public let session: GuestSession
    private let time: BackgroundTime
    private let sleep: Sleep
    private let report: @MainActor (GuestSession.BackgroundOutcome) -> Void
    private var generation = 0
    /// The background task each background generation holds, until it is ended.
    private var tasks: [Int: Int] = [:]
    /// The turn the app has open, by the number `turnBegan` gave it.
    private var openTurn: Int?
    private var turnCount = 0
    /// The continued-processing task held, for `heldTurn`.
    private var continued: ContinuedTask?
    private var heldTurn: Int?
    /// Whether `heldTurn` succeeded, once it has ended.
    private var heldResult: Bool?
    /// Tasks of turns a later turn was sent after before their end was heard, each completed with
    /// its own turn's result.
    private var parked: [Int: ContinuedTask] = [:]
    /// The background generation the continued task is carrying, in place of the grace.
    private var carrying: Int?
    /// Whether the held task has expired: it is kept only until the grace is read at the tick or
    /// the teardown answers, and holds the app for no way out after.
    private var spent = false
    /// Turns begun whose end has not been heard.
    private var unended: Set<Int> = []
    /// Whether each ended turn was answered, for a task that starts after its end: a few bytes a
    /// turn, kept for the process's life.
    private var results: [Int: Bool] = [:]
    private var inBackground = false
    /// Whether a conversation behind the lock holds the resident up (the app's `Conversation`,
    /// an open microphone carried into a call). While one does, no background is begun — no
    /// grace, no freeze, no teardown — and the resident answers turns behind the lock as it does
    /// in front. Asked with `beginning` true at `didEnterBackground`, where the app's answer
    /// begins the conversation if it is to begin, so which of the two hears the notification
    /// first does not matter; asked with false by the backstop, where it is a read and begins
    /// nothing.
    public var conversing: @MainActor (_ beginning: Bool) -> Bool = { _ in false }
    /// A turn not yet with the resident that the way out has to wait for (the app's harness, with a
    /// turn left for another device to answer): asked at the way out, nil when there is none. The
    /// grace is begun at once, and the session is told of the background once the turn has begun,
    /// the work has ended without one, or `handOffBound` has passed, since a session in the
    /// background takes no turn.
    public var handingOff: @MainActor () -> Task<Void, Never>? = { nil }
    public static let handOffBound: Duration = .seconds(8)
    static let handOffCheck: Duration = .milliseconds(100)
    /// The background generation a conversation spared, until `conversationEnded` or the
    /// backstop runs it.
    private var spared: Int?
    /// How often a spared background asks `conversing` again: the backstop for an end nobody
    /// told, so a resident is never left up behind the lock once the conversation has gone.
    public static let sparedCheck: Duration = .seconds(30)

    public init(session: GuestSession, time: BackgroundTime,
                sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
                report: @escaping @MainActor (GuestSession.BackgroundOutcome) -> Void = { _ in }) {
        self.session = session
        self.time = time
        self.sleep = sleep
        self.report = report
    }

    /// Whether a continued-processing task is held.
    public var holdsContinuedTask: Bool { continued != nil }

    // MARK: - A turn's continued-processing task

    /// A turn was sent: the answer names it to `held` and `turnEnded`. A task still held for an
    /// earlier turn whose end has not been heard yet is parked, to be completed at that end, so the
    /// new turn's task can be held.
    public func turnBegan() -> Int {
        turnCount += 1
        openTurn = turnCount
        unended.insert(turnCount)
        if let task = continued, let turn = heldTurn, heldResult == nil, carrying == nil {
            continued = nil
            heldTurn = nil
            park(task, turn: turn)
        }
        return turnCount
    }

    /// iOS started the continued-processing task asked for `turn`. Held while the turn is open
    /// and the app has not gone to the background without it. A task for a turn already over is
    /// completed with that turn's result: now when its end has been heard, and at that end when not
    /// and the app is in front; in the background, at once and unsuccessfully.
    /// One arriving after the way out began on the grace is completed at once, unsuccessfully: it
    /// is not needed, and holding it would keep the app awake for nothing.
    public func held(_ task: ContinuedTask, turn: Int) {
        if turn != openTurn {
            if unended.contains(turn), !inBackground {
                // Its turn is over but its end not yet heard: completed at that end, with its result.
                park(task, turn: turn)
            } else {
                task.complete(success: results[turn] ?? false)
            }
            return
        }
        // An expired task kept for the tick or the teardown is not needed in front, and neither is
        // the way out it was carrying.
        if continued != nil, spent, !inBackground {
            carrying = nil
            completeContinued(success: false)
        }
        guard continued == nil, !inBackground else {
            task.complete(success: false)
            return
        }
        continued = task
        heldTurn = turn
        heldResult = nil
        task.onExpiry { [weak self, weak task] in
            guard let self, let task else { return }
            self.continuedExpired(task)
        }
    }

    /// `turn`'s updates, passed on and read to the end whoever listens, telling `turnEnded` when
    /// they end and whether an answer was among them: a failure, an abandonment, or a stream that
    /// ends with no end at all (a sign-out mid-turn) is not a success.
    public func carry(_ updates: AsyncStream<GuestSession.TurnUpdate>, turn: Int) -> AsyncStream<GuestSession.TurnUpdate> {
        let (stream, continuation) = AsyncStream<GuestSession.TurnUpdate>.makeStream()
        Task { @MainActor [weak self] in
            var answered = false
            for await update in updates {
                if case .ended(.answered) = update { answered = true }
                continuation.yield(update)
            }
            continuation.finish()
            self?.turnEnded(turn, succeeded: answered)
        }
        return stream
    }

    /// `turn` ended: `succeeded` when its answer arrived. Its task is completed with that, now in
    /// the foreground, and in the background once the way out it carries has ended the process. An
    /// expired task is not: the expiry's own path completes it, unsuccessfully.
    public func turnEnded(_ turn: Int, succeeded: Bool) {
        unended.remove(turn)
        results[turn] = succeeded
        parked.removeValue(forKey: turn)?.complete(success: succeeded)
        if turn == openTurn { openTurn = nil }
        guard turn == heldTurn else { return }
        heldResult = succeeded
        if carrying == nil, !spent { completeContinued(success: succeeded) }
    }

    // MARK: - The app's lifecycle

    public func willEnterForeground() {
        inBackground = false
        spared = nil
        generation += 1
        let mine = generation
        let session = session
        Task { await session.foreground(generation: mine) }
    }

    public func didEnterBackground() {
        inBackground = true
        generation += 1
        let mine = generation
        if conversing(true) {
            spared = mine
            report(.conversing)
            watchSpared(mine)
            return
        }
        leave(mine)
    }

    /// The conversation that spared the background has ended: the background runs now, as the
    /// app's leaving would have run it, with a generation of its own. Nothing in front, or when
    /// no background was spared.
    public func conversationEnded() {
        guard inBackground, spared != nil else { return }
        spared = nil
        generation += 1
        leave(generation)
    }

    /// The backstop: a spared background asks `conversing` again every `sparedCheck`, and runs
    /// when the answer is no, whoever forgot to say so.
    private func watchSpared(_ mine: Int) {
        Task { [weak self, sleep] in
            while true {
                try? await sleep(Self.sparedCheck)
                guard let self, self.spared == mine, self.inBackground else { return }
                guard !self.conversing(false) else { continue }
                self.report(.conversationGone)
                self.conversationEnded()
                return
            }
        }
    }

    /// The way out for background `mine`: the continued task's wait, or the grace.
    private func leave(_ mine: Int) {
        let session = session
        // The moment the app left, for a cut's note: the way out below is called a tick later.
        let left = session.now()
        if continued != nil, !spent {
            // The continued task holds the app up, so no grace is begun: the turn is waited for
            // with no deadline, and the task is completed once the process is ended. Its expiry
            // begins the grace, which has the turn only once it is read (`continuedExpired`).
            carrying = mine
            Task { [weak self] in
                let outcome = await session.background(budget: nil, generation: mine, left: left)
                guard let self else { return }
                self.report(outcome)
                self.endTask(mine)
                guard self.carrying == mine else { return }
                self.carrying = nil
                // A turn abandoned at the teardown point is a task that did not do what it was for.
                if case .ended(.abandoned, _) = outcome {
                    self.completeContinued(success: false)
                } else if self.spent {
                    // An expired task did not do what it was for, whatever the turn came to.
                    self.completeContinued(success: false)
                } else if let result = self.heldResult {
                    self.completeContinued(success: result)
                }
                // Otherwise the turn's end has not been heard — back in front with it still running,
                // or the process ended before the turn's stream was read to its end — and
                // `turnEnded` completes the task with its result; kept, it stays for the next way out.
            }
            return
        }
        beginGrace(mine)
        let handing = handingOff()
        Task { [weak self, sleep] in
            if let handing { await self?.waitForHandOff(handing, generation: mine) }
            try? await sleep(GraceBudget.firstTick)
            guard let self else { return }
            guard self.generation == mine else {
                // The app came back within the tick: nothing to end.
                self.endTask(mine)
                return
            }
            let budget = GraceBudget.teardownDelay(remaining: self.time.remaining)
            let outcome = await session.background(budget: budget, generation: mine, left: left)
            self.report(outcome)
            self.endTask(mine)
        }
    }

    /// Until the turn `work` hands the resident has begun, `work` has ended, the app is back in
    /// front, or the bound passes.
    private func waitForHandOff(_ work: Task<Void, Never>, generation mine: Int) async {
        final class Flag { var over = false }
        let flag = Flag()
        let watching = Task { @MainActor in await work.value; flag.over = true }
        defer { watching.cancel() }
        var waited: Duration = .zero
        while !flag.over, openTurn == nil, generation == mine, waited < Self.handOffBound {
            try? await sleep(Self.handOffCheck)
            waited += Self.handOffCheck
        }
    }

    /// Asks iOS for the grace for background `mine`; answers whether it was given.
    @discardableResult
    private func beginGrace(_ mine: Int) -> Bool {
        let session = session
        let task = time.begin { [weak self] in
            // The backstop: the teardown is budgeted to land before this. The process is told to
            // end now, and the task stays open until the teardown answers below, so iOS does not
            // suspend the app with the process alive — or, if the teardown has not answered just
            // short of what the handler leaves, it is ended without it and that is said.
            Task { await session.expire(generation: mine) }
            self?.holdAfterExpiry(mine)
        }
        guard task != GraceBudget.refused else { return false }
        tasks[mine] = task
        return true
    }

    /// iOS expired the continued task, or the person cancelled it. In the foreground the task is
    /// let go and the turn runs on. Carrying a way out, the grace is begun first and read a tick
    /// later, since iOS grants its assertion asynchronously, with the expired task still held: a
    /// reading that is a grant lets the task go and gives the waiting turn what the grace allows
    /// (`GuestSession.limit`); any other reading is a grace nothing has shown, and is treated as a
    /// refused one. A grace iOS refuses, or one not read, leaves nothing to hand to: the process is
    /// ended now, and the expired task is held until the way out answers — a turn that ends first
    /// included — or `expiryHold` from the moment the process is told to end runs out, which is
    /// past the expired teardown's bound. An expired task is never completed
    /// as a success. Whether `backgroundTimeRemaining` shows the grace while a continued task is
    /// held is not measured; if it never does, every expiry in the background ends the process.
    private func continuedExpired(_ task: ContinuedTask) {
        if let turn = parked.first(where: { $0.value === task })?.key {
            parked.removeValue(forKey: turn)?.complete(success: false)
            return
        }
        guard task === continued else { return }
        guard let mine = carrying else {
            completeContinued(success: false)
            return
        }
        spent = true
        let session = session
        guard beginGrace(mine) else {
            report(.graceRefused)
            endNow(mine, holding: task, for: GraceBudget.expiryHold)
            return
        }
        // The task stays held, and `carrying` set, until the grace is read at the tick: it is let go
        // only on a grant, never on a grace nothing has shown.
        Task { [weak self, weak task, sleep] in
            try? await sleep(GraceBudget.firstTick)
            guard let self, let task, task === self.continued, self.carrying == mine,
                  self.generation == mine else { return }
            let remaining = self.time.remaining
            guard GraceBudget.isGrant(remaining) else {
                self.report(.graceUnread)
                // The process is told to end only now, so the hold runs from here: the expired
                // teardown's bound and the second after it.
                self.endNow(mine, holding: task, for: GraceBudget.expiryHold)
                return
            }
            self.carrying = nil
            self.report(.handedToGrace)
            self.completeContinued(success: false)
            await session.limit(budget: GraceBudget.teardownDelay(remaining: remaining), generation: mine)
        }
    }

    /// No grace to hand an expired task's turn to: the process is ended now, and the task held until
    /// the way out answers (`carrying` stays, and its answer completes it) or `hold` runs out.
    private func endNow(_ mine: Int, holding task: ContinuedTask, for hold: Duration) {
        let session = session
        Task { await session.expire(generation: mine) }
        Task { [weak self, weak task, sleep] in
            try? await sleep(hold)
            guard let self, let task, task === self.continued else { return }
            if self.carrying == mine {
                self.carrying = nil
                self.report(.outOfTime)
            }
            self.completeContinued(success: false)
        }
    }

    private func completeContinued(success: Bool) {
        guard let task = continued else { return }
        continued = nil
        heldTurn = nil
        heldResult = nil
        spent = false
        task.complete(success: success)
    }

    private func park(_ task: ContinuedTask, turn: Int) {
        parked[turn] = task
        task.onExpiry { [weak self, weak task] in
            guard let self, let task else { return }
            self.continuedExpired(task)
        }
    }

    private func holdAfterExpiry(_ generation: Int) {
        Task { [weak self, sleep] in
            try? await sleep(GraceBudget.expiryHold)
            guard let self, self.tasks[generation] != nil else { return }
            self.report(.outOfTime)
            self.endTask(generation)
        }
    }

    private func endTask(_ generation: Int) {
        guard let task = tasks.removeValue(forKey: generation) else { return }
        time.end(task)
    }
}
