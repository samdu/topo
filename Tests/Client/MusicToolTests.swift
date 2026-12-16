import Foundation
import MusicKit
import TopoTools
import UIKit
import XCTest

@testable import Topo

/// A permission standing where the test puts it, counting its prompts.
private final class Permission: ThrowingPrompt, @unchecked Sendable {
    let name = "Media & Apple Music"
    private let lock = NSLock()
    private var standing: Access
    /// What the prompt leaves standing.
    private let after: Access
    private var _prompts = 0
    /// Called as the standing is read: where a test sends Topo to the background between the
    /// broker's read and the prompt.
    var onAccess: @Sendable () async -> Void = {}

    init(_ standing: Access = .granted, after: Access = .granted) {
        self.standing = standing
        self.after = after
    }

    var prompts: Int { lock.withLock { _prompts } }
    func access() async -> Access {
        await onAccess()
        return lock.withLock { standing }
    }
    func request() async -> Bool { await prompt() == .granted }
    func prompt() async -> Access {
        lock.withLock {
            _prompts += 1
            standing = after
            return after
        }
    }
}

/// Where the test puts Topo.
@MainActor
private final class Standing {
    var value = UIApplication.State.active
    nonisolated init() {}
}

/// The Music app's shuffle and repeat as the person left them.
private final class Order: PlayOrder {
    var shuffleMode: MusicPlayer.ShuffleMode?
    var repeatMode: MusicPlayer.RepeatMode?
    init(_ shuffle: MusicPlayer.ShuffleMode?, _ again: MusicPlayer.RepeatMode?) {
        shuffleMode = shuffle
        repeatMode = again
    }
}

/// Apple Music as the test fills it, remembering what it was asked to do.
private final class Music: MusicService, @unchecked Sendable {
    private let lock = NSLock()
    var catalogue: [MusicRecord] = []
    var lists: [MusicRecord] = []
    var tracks: [String: [MusicRecord]] = [:]
    var lately: [MusicRecord] = []
    var playing = NowPlaying(status: "stopped", title: nil, subtitle: nil, at: 0)
    var playable: [String: MusicRecord] = [:]
    var failure: ToolFailure?
    private var _asked: [String] = []

    var asked: [String] { lock.withLock { _asked } }
    private func note(_ line: String) { lock.withLock { _asked.append(line) } }

    func search(_ term: String, kinds: [MusicKind], limit: Int) async throws -> [MusicRecord] {
        note("search \(term) \(kinds.map(\.rawValue).joined(separator: ",")) \(limit)")
        if let failure { throw failure }
        return catalogue.filter { kinds.contains($0.kind) }
    }

    func playlists(limit: Int) async throws -> [MusicRecord] {
        note("playlists \(limit)")
        return lists
    }

    func playlist(id: String, limit: Int) async throws -> (playlist: MusicRecord, tracks: [MusicRecord])? {
        note("playlist \(id) \(limit)")
        guard let playlist = lists.first(where: { $0.id == id }) else { return nil }
        return (playlist: playlist, tracks: tracks[id] ?? [])
    }

    func recent(limit: Int) async throws -> [MusicRecord] {
        note("recent \(limit)")
        return lately
    }

    func now() async throws -> NowPlaying {
        note("now")
        return lock.withLock { playing }
    }

    func play(_ kind: MusicKind, id: String) async throws -> MusicRecord? {
        note("play \(kind.rawValue) \(id)")
        guard let record = playable[id], record.kind == kind else { return nil }
        lock.withLock { playing = NowPlaying(status: "playing", title: record.title, subtitle: record.by, at: 0) }
        return record
    }

    func transport(_ act: MusicTransport) async throws {
        note(act.rawValue)
        if let failure { throw failure }
        lock.withLock {
            switch act {
            case .resume: playing.status = "playing"
            case .pause: playing.status = "paused"
            case .next, .previous: break
            }
        }
    }
}

private let song = MusicRecord(kind: .song, id: "1440833098", title: "Example Song", by: "An Artist", on: "An Album", seconds: 222)
private let album = MusicRecord(kind: .album, id: "1440833060", title: "An Album", by: "An Artist")
private let artist = MusicRecord(kind: .artist, id: "262836961", title: "An Artist")
private let list = MusicRecord(kind: .playlist, id: "p.abc123", title: "Sunday\nmorning", by: nil)

final class MusicToolTests: XCTestCase {
    private func tool(_ music: Music = Music(), _ permission: Permission = Permission(),
                      state: UIApplication.State = .active) -> MusicTool {
        MusicTool(service: music, authorizer: permission, broker: PermissionBroker(), state: { state })
    }

    // MARK: Parsing

    func testTheCallsTheToolTakes() throws {
        let tool = tool()
        XCTAssertEqual(try tool.parse(["search", "example song"]),
                       .search(term: "example song", kinds: MusicKind.searched, limit: MusicTool.found))
        XCTAssertEqual(try tool.parse(["search", "example", "--kind", "album", "--limit", "12"]),
                       .search(term: "example", kinds: [.album], limit: 12))
        XCTAssertEqual(try tool.parse(["playlists"]), .playlists)
        XCTAssertEqual(try tool.parse(["playlist", "p.abc123"]), .playlist(id: "p.abc123"))
        XCTAssertEqual(try tool.parse(["recent"]), .recent)
        XCTAssertEqual(try tool.parse(["now"]), .now)
        XCTAssertEqual(try tool.parse(["play"]), .transport(.resume))
        XCTAssertEqual(try tool.parse(["play", "album", "1440833060"]), .play(.album, id: "1440833060"))
        XCTAssertEqual(try tool.parse(["pause"]), .transport(.pause))
        XCTAssertEqual(try tool.parse(["next"]), .transport(.next))
        XCTAssertEqual(try tool.parse(["previous"]), .transport(.previous))
    }

    func testWhatTheToolDoesNotTakeIsAUsageError() async {
        let music = Music()
        let permission = Permission(.undetermined)
        let tool = tool(music, permission)
        for arguments in [
            [], ["search"], ["search", " "], ["search", "a", "--kind", "podcast"], ["search", "a", "--limit", "0"],
            ["search", "a", "--limit", "26"], ["search", "a", "--limit", "many"], ["play", "artist", "262836961"],
            ["search", "a", "--kind", "video"], ["play", "video", "1440833098"],
            ["play", "song"], ["play", "station", "1"], ["pause", "--limit", "3"], ["playlist"], ["stop"],
            // Nothing here adds to the library or changes a playlist.
            ["add", "song", "1440833098"], ["playlist", "p.abc123", "add", "1440833098"],
        ] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, arguments.joined(separator: " "))
        }
        XCTAssertEqual(permission.prompts, 0)
        XCTAssertEqual(music.asked, [])
    }

    // MARK: The permission

    func testThePromptIsNotAskedForBehindAnotherApp() async {
        let music = Music()
        let permission = Permission(.undetermined)
        let reply = await tool(music, permission, state: .background).run(["now"])
        XCTAssertEqual(reply, MusicTool.offScreen)
        XCTAssertEqual(permission.prompts, 0)
        XCTAssertEqual(music.asked, [])
    }

    /// Topo leaves the screen after the call began and before its prompt could go up.
    func testAPromptIsNotRaisedOnceTopoHasLeftTheScreen() async {
        let music = Music()
        let permission = Permission(.undetermined)
        let standing = Standing()
        permission.onAccess = { @MainActor in standing.value = .background }
        let tool = MusicTool(service: music, authorizer: permission, broker: PermissionBroker(), state: { standing.value })
        let reply = await tool.run(["now"])
        XCTAssertEqual(reply, MusicTool.offScreen)
        XCTAssertEqual(permission.prompts, 0)
        XCTAssertEqual(music.asked, [])
    }

    /// A widget's tap in the background: the permission is noted as never asked for, which is what
    /// brings Topo forward to ask (`WidgetActions`), rather than answered as the mind's call is.
    func testAWidgetsTapInTheBackgroundNotesThePermission() async {
        let music = Music()
        let permission = Permission(.undetermined)
        let unasked = Unasked()
        let tool = tool(music, permission, state: .background)
        let reply = await PermissionBroker.$unasked.withValue(unasked) { await tool.run(["now"]) }
        XCTAssertEqual(reply.status, ToolReply.denied)
        XCTAssertEqual(unasked.names, [permission.name])
        XCTAssertEqual(permission.prompts, 0)
        XCTAssertEqual(music.asked, [])
    }

    func testTheFirstCallOnTheScreenAsksOnce() async {
        let music = Music()
        let permission = Permission(.undetermined)
        let tool = tool(music, permission)
        let first = await tool.run(["now"])
        let second = await tool.run(["now"])
        XCTAssertEqual(first.text, "stopped, with nothing queued\n")
        XCTAssertEqual(second.status, ToolReply.ok)
        XCTAssertEqual(permission.prompts, 1)
    }

    func testARefusalSaysWhereItIsAllowedAndDoesNothing() async {
        let music = Music()
        let reply = await tool(music, Permission(.denied)).run(["pause"])
        XCTAssertEqual(reply.status, ToolReply.denied)
        XCTAssertTrue(reply.text.contains("Apps › Topo › Media & Apple Music"), reply.text)
        XCTAssertEqual(music.asked, [])
    }

    func testAPromptLeftUnansweredSaysSo() async {
        let music = Music()
        let reply = await tool(music, Permission(.undetermined, after: .undetermined)).run(["play"])
        XCTAssertEqual(reply, MusicTool.unsettled)
        XCTAssertEqual(music.asked, [])
    }

    // MARK: Answers

    func testASearchIsALineEachWithTheIdSecond() async {
        let music = Music()
        music.catalogue = [song, album, artist]
        let tool = tool(music)
        let all = await tool.run(["search", "example"])
        XCTAssertEqual(all.text, """
        song | 1440833098 | Example Song | An Artist | An Album | 3:42
        album | 1440833060 | An Album | An Artist
        artist | 262836961 | An Artist

        """)
        let songs = await tool.run(["search", "example", "--kind", "song", "--limit", "2"])
        XCTAssertEqual(songs.text, "song | 1440833098 | Example Song | An Artist | An Album | 3:42\n")
        XCTAssertEqual(music.asked, ["search example song,album,artist,playlist 5", "search example song 2"])
        music.catalogue = []
        let none = await tool.run(["search", "example"])
        XCTAssertEqual(none.text, "Apple Music found nothing for example\n")
    }

    func testPlaylistsAndWhatIsOnOne() async {
        let music = Music()
        music.lists = [list]
        music.tracks["p.abc123"] = [song]
        let tool = tool(music)
        let lists = await tool.run(["playlists"])
        XCTAssertEqual(lists.text, "p.abc123 | Sunday morning\n")
        let one = await tool.run(["playlist", "p.abc123"])
        XCTAssertEqual(one.text, "playlist: Sunday morning\nsong | 1440833098 | Example Song | An Artist | An Album | 3:42\n")
        // A music video is not said to be a song: `play song` would not find it.
        music.tracks["p.abc123"] = [MusicRecord(kind: .video, id: "1445834567", title: "Example Video", by: "An Artist")]
        let video = await tool.run(["playlist", "p.abc123"])
        XCTAssertEqual(video.text, "playlist: Sunday morning\nvideo | 1445834567 | Example Video | An Artist\n")
        music.tracks = [:]
        let empty = await tool.run(["playlist", "p.abc123"])
        XCTAssertEqual(empty.text, "playlist: Sunday morning\nnothing is on it\n")
        let missing = await tool.run(["playlist", "p.gone"])
        XCTAssertEqual(missing.status, ToolReply.failed)
        XCTAssertEqual(missing.text, "topo: no playlist in the person's library with the id p.gone\n")
        XCTAssertEqual(music.asked, ["playlists 100", "playlist p.abc123 100", "playlist p.abc123 100", "playlist p.abc123 100",
                                     "playlist p.gone 100"])
    }

    func testWhatWasPlayedLatelyAndWhatIsOn() async {
        let music = Music()
        music.lately = [song]
        music.playing = NowPlaying(status: "paused", title: "Example Song", subtitle: "An Artist", at: 62)
        let tool = tool(music)
        let recent = await tool.run(["recent"])
        XCTAssertEqual(recent.text, "song | 1440833098 | Example Song | An Artist | An Album | 3:42\n")
        let now = await tool.run(["now"])
        XCTAssertEqual(now.text, "paused | Example Song | An Artist | at 1:02\n")
    }

    func testPlayingAnItemSaysWhatWasAsked() async {
        let music = Music()
        music.playable = [song.id: song, album.id: album]
        let tool = tool(music)
        let played = await tool.run(["play", "song", song.id])
        XCTAssertEqual(played.text, "asked the Music app to play: song | 1440833098 | Example Song | An Artist | An Album | 3:42\n")
        // An id of another kind is not that kind's item.
        let wrong = await tool.run(["play", "playlist", album.id])
        XCTAssertEqual(wrong.status, ToolReply.failed)
        XCTAssertEqual(wrong.text, "topo: no playlist with the id 1440833060 in the person's library or Apple Music's catalogue\n")
        XCTAssertEqual(music.asked, ["play song 1440833098", "play playlist 1440833060"])
    }

    func testTheTransportSaysWhatTheMusicAppHasAfter() async {
        let music = Music()
        music.playing = NowPlaying(status: "playing", title: "Example Song", subtitle: "An Artist", at: 3725)
        let tool = tool(music)
        let paused = await tool.run(["pause"])
        XCTAssertEqual(paused.text, "asked the Music app to pause; it has: paused | Example Song | An Artist | at 1:02:05\n")
        let resumed = await tool.run(["play"])
        XCTAssertEqual(resumed.text, "asked the Music app to play; it has: playing | Example Song | An Artist | at 1:02:05\n")
        let next = await tool.run(["next"])
        XCTAssertEqual(next.text, "asked the Music app to next; it has: playing | Example Song | An Artist | at 1:02:05\n")
        XCTAssertEqual(music.asked, ["pause", "now", "resume", "now", "next", "now"])
    }

    func testAFailureOfAppleMusicIsItsOwnSentence() async {
        let music = Music()
        music.failure = ToolFailure("Apple Music did not do that: no subscription")
        let reply = await tool(music).run(["search", "example"])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertEqual(reply.text, "topo: Apple Music did not do that: no subscription\n")
    }

    // MARK: The service's own

    func testOnlyACatalogueIdIsAskedOfTheCatalogue() {
        XCTAssertTrue(AppleMusicService.inCatalogue("1440833098"))
        XCTAssertTrue(AppleMusicService.inCatalogue("pl.f4d106fed2bd41149aaacabb233eb5eb"))
        // The library's own ids, which the catalogue refuses rather than does not find.
        XCTAssertFalse(AppleMusicService.inCatalogue("i.KoJeOLDFXwPrdZ"))
        XCTAssertFalse(AppleMusicService.inCatalogue("p.abc123"))
        XCTAssertFalse(AppleMusicService.inCatalogue(""))
    }

    /// Mutant: the guard in `find` removed, which asks the catalogue for a library's id.
    func testTheLibraryIsAskedFirstAndTheCatalogueOnlyForItsOwnIds() async throws {
        func asked(_ id: String, mine: String? = nil) async throws -> (found: String?, asked: [String]) {
            var asked: [String] = []
            let found = try await AppleMusicService.find(id) { id in
                asked.append("library \(id.rawValue)")
                return mine
            } catalogue: { id in
                asked.append("catalogue \(id.rawValue)")
                return "theirs"
            }
            return (found, asked)
        }
        let mine = try await asked("1440833098", mine: "mine")
        XCTAssertEqual(mine.found, "mine")
        XCTAssertEqual(mine.asked, ["library 1440833098"])
        let theirs = try await asked("1440833098")
        XCTAssertEqual(theirs.found, "theirs")
        XCTAssertEqual(theirs.asked, ["library 1440833098", "catalogue 1440833098"])
        let gone = try await asked("i.KoJeOLDFXwPrdZ")
        XCTAssertNil(gone.found)
        XCTAssertEqual(gone.asked, ["library i.KoJeOLDFXwPrdZ"])
    }

    func testAnAlbumOrAPlaylistPlaysInOrder() {
        let shuffled = Order(.songs, .one)
        AppleMusicService.inOrder(shuffled)
        XCTAssertEqual(shuffled.shuffleMode, .off)
        XCTAssertEqual(shuffled.repeatMode, MusicPlayer.RepeatMode.none)
        // Repeating all of it keeps the order, so it is left as the person has it.
        let again = Order(.songs, .all)
        AppleMusicService.inOrder(again)
        XCTAssertEqual(again.shuffleMode, .off)
        XCTAssertEqual(again.repeatMode, .all)
    }

    func testMusicKitsErrorIsSaidAsAppleMusics() throws {
        let error = CocoaError(.featureUnsupported)
        let said = try XCTUnwrap(AppleMusicService.said(error) as? ToolFailure)
        XCTAssertEqual(said.text, "Apple Music did not do that: \(error.localizedDescription)")
        XCTAssertTrue(AppleMusicService.said(CancellationError()) is CancellationError)
    }

    func testLengths() {
        XCTAssertEqual(MusicTool.length(222), "3:42")
        XCTAssertEqual(MusicTool.length(3725), "1:02:05")
        XCTAssertEqual(MusicTool.length(0), "0:00")
        XCTAssertEqual(MusicTool.length(.nan), "0:00")
    }
}
