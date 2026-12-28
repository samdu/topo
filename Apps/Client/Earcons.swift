#if os(iOS)
import AVFoundation
import Foundation

/// A player for one cue: `AVAudioPlayer` in the app (`EarconPlayer`), a recorder in the suite.
@MainActor
protocol CuePlayer: AnyObject {
    /// Plays the cue from its start and says whether it started. `whenDone` is called on the
    /// main actor once the cue has been heard out, and not for a play that was started again
    /// before then.
    func play(whenDone: @escaping @MainActor () -> Void) -> Bool
    /// Stops the cue where it is; its `whenDone` is not called.
    func stop()
}

/// `AVAudioPlayer` as a `CuePlayer`, its own delegate: the player's finish is posted on whatever
/// thread the system chooses, and reaches the main actor here. A finish says only that some play
/// of this player ended, not which: so it ends the play standing only if the player is silent
/// when it arrives. A player sounding then is a later play's, mid-cue; a silent one has nothing
/// left to finish, a play begun in the finish's window included, which does not sound.
@MainActor
final class EarconPlayer: NSObject, CuePlayer, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    private var whenDone: (@MainActor () -> Void)?

    convenience init(url: URL) throws {
        try self.init(player: AVAudioPlayer(contentsOf: url))
    }

    /// Over a player made elsewhere: the suite's, whose play and finish it states.
    init(player: AVAudioPlayer) {
        self.player = player
        super.init()
        player.delegate = self
        player.prepareToPlay()
    }

    func play(whenDone: @escaping @MainActor () -> Void) -> Bool {
        player.currentTime = 0
        guard player.play() else { return false }
        self.whenDone = whenDone
        return true
    }

    func stop() {
        whenDone = nil
        player.stop()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard !self.player.isPlaying, let done = self.whenDone else { return }
            self.whenDone = nil
            done()
        }
    }
}

/// The four cues a spoken exchange sounds — `listening` as the microphone opens at a press, `sent`
/// at a release that heard words, `done` as a reply read aloud comes to its end, and `failed` when
/// a release heard nothing or a spoken turn fails — each a UI SFX Zen sound (CC0, `THIRD-PARTY`)
/// bundled as `earcon_<cue>.mp3`. On unless turned off (`EarconsSetting`: a toggle in the settings
/// sheet and `topo voice earcons`).
///
/// A cue is a moment, not a reply. It is played on the session as it stands — live
/// (`AudioSession.ensureLive()`), and refused when it is not, since a moment configures nothing and
/// activates nothing, in the background under a hold least of all. Where a turn's hold already
/// stands (`AudioSession.heldForATurn`: neither a cue's nor the keeper's sound's) it holds the process for its own length too (`AudioSession.Hold.cue`, let go
/// when the player has finished and the route's tail has passed, or at `bound`), taken before the
/// player starts, so that `done` behind the lock is heard out before the last hold goes and it is
/// let go of; its caller plays it before dropping the hold it follows, so the process is never let
/// go of between the two. With nothing held — `listening` at a press in front — a cue holds
/// nothing, so a claim change waits on no cue; and under nothing but the cue before it, it lets
/// that one's hold go, so cues cannot keep the process alive by themselves. Nothing but `listening`
/// is played into an open microphone, and a cue still sounding as a press opens one is stopped
/// (`microphoneOpening`); one still sounding as a conversation opens the microphone again is
/// heard out, being that moment's tone, with the conversation's gate shut under it
/// (`stillSounding`). The players are handles into mediaserverd: the speaker tells of a media
/// services reset (`mediaServicesWereReset`), after it has dropped its own queue, and they are
/// dropped and nothing built, so the next cue makes its own afresh. Lifted from Daphne's `Earcons`,
/// per `THIRD-PARTY`. Main only.
@MainActor
final class Earcons {
    enum Cue: String, CaseIterable, Sendable {
        case listening, sent, done, failed

        /// The bundled file's name, without its extension.
        var file: String { "earcon_\(rawValue)" }

        /// How long the file sounds.
        var length: Duration {
            switch self {
            case .listening: .milliseconds(370)
            case .sent: .milliseconds(370)
            case .done: .milliseconds(680)
            case .failed: .milliseconds(530)
            }
        }

        /// What a press or a release that sends `heard` sounds: words went, or nothing did.
        static func sending(_ heard: String) -> Cue { heard.isEmpty ? .failed : .sent }
    }

    /// How long a cue's hold stands at most: a player whose finish never comes is let go of here,
    /// so no hold outlives the cue it was taken for by more than this.
    static let bound: Duration = .seconds(2)
    /// What a cue is given past its length for its reverb, Daphne's (`earconHold`).
    static let reverb: Duration = .milliseconds(150)

    private let audio: AudioSession
    private let defaults: UserDefaults
    private let bundle: Bundle
    private let makePlayer: @MainActor (URL) throws -> any CuePlayer
    private let sleep: @Sendable (Duration) async throws -> Void
    /// How long a cue the player has finished still takes to leave the route (`outputTail`).
    private let tail: @MainActor () -> Duration
    /// Whether a microphone is open or opening; `Speaker` answers it.
    var microphoneOpen: @MainActor () -> Bool = { false }
    private var players: [Cue: any CuePlayer] = [:]
    /// The reset count the players were made under (`AudioSession.resets`): one made before a
    /// reset is a dead handle however live the session is now.
    private var madeUnder = 0
    /// The cue being played, by serial, so a finish or a bound of an earlier one moves nothing.
    private var playing: Int?
    /// Which cue that is, so a microphone opening stops anything but its own.
    private var playingCue: Cue?
    /// Whether the cue holds the process (`AudioSession.Hold.cue`), which it does only when a
    /// hold already stood as it began: a cue extends a held reply or wait and never holds alone.
    private var holding = false
    private var serial = 0
    private var bounding: Task<Void, Never>?
    /// When the last cue began, for the go-ahead, which a cue that has just sounded stands in for.
    private var lastBegan: ContinuousClock.Instant?
    /// When every cue begun is past its length and its reverb: one begun over another leaves that
    /// one sounding, so this is the latest of their ends.
    private var soundsUntil: ContinuousClock.Instant?
    /// The clock that is read; a suite moves its own.
    var now: @MainActor () -> ContinuousClock.Instant = { .now }
    #if DEBUG
    /// Every cue played, in order, for a test.
    private(set) var played: [Cue] = []
    /// The cue playing and the last one begun, by serial, for a test.
    var playingForATest: Int? { playing }
    var serialForATest: Int { serial }
    #endif

    init(audio: AudioSession, defaults: UserDefaults = .standard, bundle: Bundle = .main,
         makePlayer: @escaping @MainActor (URL) throws -> any CuePlayer = { try EarconPlayer(url: $0) },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         tail: @escaping @MainActor () -> Duration = Earcons.outputTail) {
        self.tail = tail
        self.audio = audio
        self.defaults = defaults
        self.bundle = bundle
        self.makePlayer = makePlayer
        self.sleep = sleep
        madeUnder = audio.resets
    }

    /// iOS reset the media server, and the speaker has dropped its queue: the players were
    /// handles into it and are dropped, and the cue that was playing is over with it. Nothing is
    /// built here; the next cue makes its own. Told by `Speaker` rather than observed, so the
    /// cue's hold goes after the speaker's own have, never into a keeper restarted on the engine
    /// the reset killed.
    func mediaServicesWereReset() {
        players = [:]
        madeUnder = audio.resets
        if let playing { ended(playing, "the media server was reset") }
        AudioLog.say("media services reset: the earcons' players dropped")
    }

    /// Asked before any cached player is touched. The session counts a reset at its notification,
    /// before the speaker has dropped the players here, so a cue in between finds them made under
    /// an earlier count and drops them rather than speaking to them (as `KeeperSounds.dropStale`).
    private func dropStale() {
        guard madeUnder != audio.resets else { return }
        players = [:]
        madeUnder = audio.resets
        AudioLog.say("the earcons' players were made before a media services reset: dropped")
    }

    /// Sounds `cue`, and says whether it was played. Nothing is played with the setting off,
    /// into an open microphone (`listening` excepted, which is the microphone's own), on a
    /// session that is not live, or for a file the bundle lacks.
    @discardableResult
    func play(_ cue: Cue) -> Bool {
        guard EarconsSetting.enabled(defaults) else { return false }
        if cue != .listening, microphoneOpen() {
            AudioLog.say("earcon \(cue) not played: the microphone is open")
            return false
        }
        do {
            try audio.ensureLive()
        } catch {
            AudioLog.say("earcon \(cue) refused: \(error)")
            return false
        }
        dropStale()
        guard let player = player(for: cue) else { return false }
        serial += 1
        let mine = serial
        bounding?.cancel()
        playing = mine
        playingCue = cue
        // The hold before the player, so the process is held from the cue's first frame; only
        // where a turn's hold stands (neither a cue's nor the keeper's sound's), since in front nothing suspends and a cue
        // that held alone would keep a claim change waiting for nothing. Under nothing but the
        // cue before it, that one's hold goes now: it was taken for a turn that is over.
        if audio.heldForATurn {
            if !holding {
                audio.wantAlive(true, for: .cue)
                holding = true
            }
        } else if holding {
            holding = false
            audio.wantAlive(false, for: .cue)
        }
        guard player.play(whenDone: { [weak self] in self?.finished(mine) }) else {
            AudioLog.say("earcon \(cue) did not start")
            ended(mine, "it did not start")
            return false
        }
        AudioLog.say("earcon \(cue) (\(route()))")
        let began = now()
        lastBegan = began
        let end = began + cue.length + Self.reverb
        soundsUntil = max(soundsUntil ?? end, end)
        #if DEBUG
        played.append(cue)
        #endif
        bounding = Task { [sleep] in
            try? await sleep(Self.bound)
            guard !Task.isCancelled else { return }
            self.ended(mine, "its bound passed")
        }
        return true
    }

    /// Whether a cue began within `span`: the moment's receipt, which a go-ahead would say twice
    /// (Daphne's `Earcons.recent`, at her `earconReceipt`).
    func recent(_ span: Duration) -> Bool {
        guard let lastBegan else { return false }
        return now() - lastBegan < span
    }

    /// How long a cue may still be sounding, whichever ends last, or nil once all are heard out.
    var stillSounding: Duration? {
        guard let soundsUntil else { return nil }
        let left = soundsUntil - now()
        return left > .zero ? left : nil
    }

    /// A press is opening a microphone (`Speaker.microphoneOpening`): every cue still sounding is
    /// stopped — the one playing and any it was begun over — so none is heard by the
    /// microphone, `listening` excepted, which is the microphone's own; and the hold goes with
    /// the one playing.
    func microphoneOpening() {
        dropStale()
        for (cue, player) in players where cue != .listening { player.stop() }
        guard let playing, playingCue != .listening else { return }
        ended(playing, "the microphone is opening")
    }

    /// The player has handed the cue's last frame to the route, which is not the person having
    /// heard it: what the route still holds is lost with the session, and the hold this cue
    /// stands on is the last one when it is `done` behind the lock, so its going lets the session
    /// go. So the hold stands for the route's tail too, and the bound still caps the whole. A cue
    /// begun in the tail is the one playing, and this one's end moves nothing.
    private func finished(_ mine: Int) {
        guard playing == mine else { return }
        let tail = tail()
        guard holding, tail > .zero else { return ended(mine, "heard out") }
        Task { [sleep] in
            try? await sleep(tail)
            self.ended(mine, "heard out")
        }
    }

    /// What a finished cue still takes to leave the route: the session's output latency and one
    /// I/O buffer, and a margin over both, since the session let go of tears the route down at
    /// once and a Bluetooth link's own buffering is more than the session reports for it.
    static func outputTail() -> Duration {
        let session = AVAudioSession.sharedInstance()
        return .seconds(session.outputLatency + session.ioBufferDuration) + margin
    }

    /// Where a cue goes and how loud the session is, for the log: a cue played and not heard is
    /// told apart from one played into the receiver or at a call's volume.
    private func route() -> String {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
        return "route \(outputs.isEmpty ? "none" : outputs), mode \(session.mode.rawValue), volume \(String(format: "%.2f", session.outputVolume))"
    }

    /// The margin `outputTail` adds over what the session reports.
    static let margin: Duration = .milliseconds(250)

    /// The cue `mine` is over, one way or another: its hold goes. Free for any other cue's.
    private func ended(_ mine: Int, _ why: String) {
        guard playing == mine else { return }
        playing = nil
        playingCue = nil
        bounding?.cancel()
        bounding = nil
        AudioLog.say("earcon over: \(why)")
        guard holding else { return }
        holding = false
        audio.wantAlive(false, for: .cue)
    }

    private func player(for cue: Cue) -> (any CuePlayer)? {
        if let player = players[cue] { return player }
        guard let url = bundle.url(forResource: cue.file, withExtension: "mp3") else {
            AudioLog.say("earcon \(cue) is not bundled")
            return nil
        }
        do {
            let player = try makePlayer(url)
            players[cue] = player
            return player
        } catch {
            AudioLog.say("earcon \(cue) has no player: \(error)")
            return nil
        }
    }
}

/// Whether the cues sound at all: the settings sheet's toggle, kept in the defaults.
enum EarconsSetting {
    static let key = "earcons"

    /// On unless turned off: a phone that has never been asked sounds them.
    static func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
}
#endif
