import Foundation
import MusicKit
import TopoTools
import UIKit

enum MusicKind: String, Sendable, Equatable, CaseIterable {
    case song, album, artist, playlist
}

/// A song, an album, an artist or a playlist, from Apple Music's catalogue or the person's library.
struct MusicRecord: Sendable, Equatable {
    var kind: MusicKind
    var id: String
    var title: String
    /// The artist, or a playlist's curator.
    var by: String?
    /// The album a song is on.
    var on: String?
    var seconds: TimeInterval?
}

/// What the Music app is doing.
struct NowPlaying: Sendable, Equatable {
    /// `playing`, `paused`, `stopped`, `interrupted`, `seeking`.
    var status: String
    var title: String?
    var subtitle: String?
    /// Seconds into the entry.
    var at: TimeInterval
}

enum MusicTransport: String, Sendable, Equatable, CaseIterable {
    case resume, pause, next, previous
}

/// Apple Music and the Music app's player: MusicKit on the phone, a fake in the suites. It reads
/// the catalogue and the library and drives the Music app's own player; it adds nothing to the
/// library and changes no playlist.
protocol MusicService: Sendable {
    func search(_ term: String, kinds: [MusicKind], limit: Int) async throws -> [MusicRecord]
    func playlists(limit: Int) async throws -> [MusicRecord]
    /// The playlist in the person's library with that id and what is on it, or nil when there is none.
    func playlist(id: String, limit: Int) async throws -> (playlist: MusicRecord, tracks: [MusicRecord])?
    func recent(limit: Int) async throws -> [MusicRecord]
    func now() async throws -> NowPlaying
    /// Queues the item in place of what was queued and starts it; nil when neither the library
    /// nor the catalogue has one of that kind with that id.
    func play(_ kind: MusicKind, id: String) async throws -> MusicRecord?
    func transport(_ act: MusicTransport) async throws
}

/// `topo music`: find music, see what is playing, and drive the Music app's player. A widget's
/// control may run it; a remote call may not (`RemoteCallRunner.allowed`).
struct MusicTool: Tool {
    let service: any MusicService
    let authorizer: any Authorizer
    let broker: PermissionBroker
    /// Where Topo stands: the system's prompt is shown only with Topo on the screen.
    var state: @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState }

    /// What a search answers of each kind unless `--limit` says, and the most it may.
    static let found = 5
    static let foundMost = 25
    /// At most this many playlists, tracks of one, or songs played lately.
    static let listed = 100
    static let lately = 25

    let name = "music"
    let summary = "search Apple Music, list the person's playlists, see what is playing, play and pause it"
    let usage = """
    topo music search TERM [--kind song|album|artist|playlist] [--limit N]
                                        Apple Music's catalogue; one a line: kind, id, title, artist, album, length
    topo music playlists                the playlists in the person's library, id first
    topo music playlist ID              what is on one of them, in order
    topo music recent                   the songs played lately, newest first
    topo music now                      what the Music app has on, and whether it is playing
    topo music play                     carry on with what is paused
    topo music play song|album|playlist ID
                                        play that now in the Music app, in place of what was queued there
    topo music pause | next | previous

    Topo's own voice and microphone take the sound from the Music app: with Topo on the screen, a reply read
    aloud stops what was just started, and it can carry on once Topo leaves the screen.

    The sound comes out wherever the Music app is playing to: an app cannot choose a speaker. Playing
    from the catalogue needs an Apple Music subscription; what is in the library plays without one.
    """

    enum Call: Equatable {
        case search(term: String, kinds: [MusicKind], limit: Int)
        case playlists
        case playlist(id: String)
        case recent
        case now
        case play(MusicKind, id: String)
        case transport(MusicTransport)
    }

    static let offScreen = ToolReply.denied(
        "topo: Topo has not asked to use Apple Music yet, and the prompt that asks is shown only with Topo on the screen. Ask the person to open Topo, then call again.\n")
    static let unsettled = ToolReply.denied(
        "topo: the prompt for Apple Music was not answered, so Topo has been allowed nothing yet. Ask the person to open Topo, then call again.\n")

    func run(_ arguments: [String]) async -> ToolReply {
        if (try? parse(arguments)) != nil, PermissionBroker.unasked == nil,
           await authorizer.access() == .undetermined, await state() == .background {
            return Self.offScreen
        }
        let reply = await PhoneTool.run(authorizer, broker: broker, usage: usage, parse: { try parse(arguments) }) { call in
            switch call {
            case let .search(term, kinds, limit):
                let lines = try await service.search(term, kinds: kinds, limit: limit).map(Self.line)
                return .ok(PhoneTool.lines(lines, none: "Apple Music found nothing for \(term)"))
            case .playlists:
                let found = try await service.playlists(limit: Self.listed)
                var lines = found.map { PhoneTool.line([$0.id, $0.title, $0.by]) }
                if found.count >= Self.listed { lines.append("only the first \(Self.listed) are listed") }
                return .ok(PhoneTool.lines(lines, none: "the person's library has no playlists"))
            case let .playlist(id):
                guard let found = try await service.playlist(id: id, limit: Self.listed) else {
                    throw ToolFailure("no playlist in the person's library with the id \(id)")
                }
                var lines = ["playlist: \(PhoneTool.flat(found.playlist.title))"] + found.tracks.map(Self.line)
                if found.tracks.isEmpty { lines.append("nothing is on it") }
                if found.tracks.count >= Self.listed { lines.append("only the first \(Self.listed) are listed") }
                return .ok(lines.joined(separator: "\n") + "\n")
            case .recent:
                let lines = try await service.recent(limit: Self.lately).map(Self.line)
                return .ok(PhoneTool.lines(lines, none: "Apple Music says nothing was played lately"))
            case .now:
                let now = try await service.now()
                return .ok(Self.said(now) + "\n")
            case let .play(kind, id):
                guard let item = try await service.play(kind, id: id) else {
                    throw ToolFailure("no \(kind.rawValue) with the id \(id) in the person's library or Apple Music's catalogue")
                }
                return .ok("asked the Music app to play: \(Self.line(item))\n")
            case let .transport(act):
                try await service.transport(act)
                let now = try await service.now()
                return .ok("asked the Music app to \(act == .resume ? "play" : act.rawValue); it has: \(Self.said(now))\n")
            }
        }
        if reply.status == ToolReply.denied, await authorizer.access() == .undetermined { return Self.unsettled }
        return reply
    }

    static func line(_ record: MusicRecord) -> String {
        PhoneTool.line([record.kind.rawValue, record.id, record.title, record.by, record.on, record.seconds.map(length)])
    }

    static func said(_ now: NowPlaying) -> String {
        guard let title = now.title else { return "\(now.status), with nothing queued" }
        return PhoneTool.line([now.status, title, now.subtitle, "at \(length(now.at))"])
    }

    /// `3:42`, `1:02:05`.
    static func length(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e7 else { return "0:00" }
        let whole = Int(seconds.rounded())
        if whole >= 3600 { return String(format: "%d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60) }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// The call the arguments make, or why they make none: nothing here needs the permission.
    func parse(_ arguments: [String]) throws -> Call {
        let parsed = try Arguments(arguments, options: ["kind", "limit"])
        let words = parsed.words
        if words.first != "search" { try parsed.only([], for: words.first ?? "music") }
        switch (words.first, words.count) {
        case ("search", 2) where !words[1].trimmingCharacters(in: .whitespaces).isEmpty:
            var kinds = MusicKind.allCases
            if let kind = parsed.options["kind"] {
                guard let named = MusicKind(rawValue: kind) else {
                    throw ToolFailure("--kind \(kind) is not one of song, album, artist, playlist", status: ToolReply.usage)
                }
                kinds = [named]
            }
            var limit = Self.found
            if let given = parsed.options["limit"] {
                guard let count = Int(given), (1...Self.foundMost).contains(count) else {
                    throw ToolFailure("--limit \(given) is not a number from 1 to \(Self.foundMost)", status: ToolReply.usage)
                }
                limit = count
            }
            return .search(term: words[1], kinds: kinds, limit: limit)
        case ("playlists", 1): return .playlists
        case ("playlist", 2): return .playlist(id: words[1])
        case ("recent", 1): return .recent
        case ("now", 1): return .now
        case ("play", 1): return .transport(.resume)
        case ("play", 3):
            guard let kind = MusicKind(rawValue: words[1]), kind != .artist else {
                throw ToolFailure("play takes a song, an album or a playlist, not \(words[1])", status: ToolReply.usage)
            }
            return .play(kind, id: words[2])
        case ("pause", 1): return .transport(.pause)
        case ("next", 1): return .transport(.next)
        case ("previous", 1): return .transport(.previous)
        default:
            throw Misuse("music takes search, playlists, playlist, recent, now, play, pause, next or previous")
        }
    }
}

struct MusicAuthorizer: Authorizer {
    /// What Settings calls the switch.
    let name = "Media & Apple Music"

    func access() async -> Access {
        switch MusicAuthorization.currentStatus {
        case .authorized: .granted
        case .notDetermined: .undetermined
        case .restricted: .restricted
        case .denied: .denied
        @unknown default: .denied
        }
    }

    func request() async -> Bool {
        await MusicAuthorization.request() == .authorized
    }
}

/// MusicKit. Its requests are async and answer off the caller's thread. The player is the Music
/// app's own (`SystemMusicPlayer`), so what Topo starts carries on with Topo suspended and shows
/// in the Music app as anything else played there does.
struct AppleMusicService: MusicService {
    func search(_ term: String, kinds: [MusicKind], limit: Int) async throws -> [MusicRecord] {
        var types: [any MusicCatalogSearchable.Type] = []
        for kind in kinds {
            switch kind {
            case .song: types.append(Song.self)
            case .album: types.append(Album.self)
            case .artist: types.append(Artist.self)
            case .playlist: types.append(Playlist.self)
            }
        }
        var request = MusicCatalogSearchRequest(term: term, types: types)
        request.limit = limit
        let response: MusicCatalogSearchResponse
        do {
            response = try await request.response()
        } catch {
            throw Self.said(error)
        }
        var records: [MusicRecord] = []
        for song in response.songs { records.append(Self.record(song)) }
        for album in response.albums { records.append(Self.record(album)) }
        for artist in response.artists { records.append(MusicRecord(kind: .artist, id: artist.id.rawValue, title: artist.name)) }
        for playlist in response.playlists { records.append(Self.record(playlist)) }
        return records
    }

    func playlists(limit: Int) async throws -> [MusicRecord] {
        var request = MusicLibraryRequest<Playlist>()
        request.limit = limit
        do {
            var records: [MusicRecord] = []
            for playlist in try await request.response().items { records.append(Self.record(playlist)) }
            return records
        } catch {
            throw Self.said(error)
        }
    }

    func playlist(id: String, limit: Int) async throws -> (playlist: MusicRecord, tracks: [MusicRecord])? {
        do {
            guard let playlist = try await Self.libraryPlaylist(id) else { return nil }
            let detailed = try await playlist.with([.tracks])
            var tracks: [MusicRecord] = []
            if let all = detailed.tracks {
                for track in all.prefix(limit) {
                    tracks.append(MusicRecord(kind: .song, id: track.id.rawValue, title: track.title, by: track.artistName,
                                              on: track.albumTitle, seconds: track.duration))
                }
            }
            return (playlist: Self.record(playlist), tracks: tracks)
        } catch {
            throw Self.said(error)
        }
    }

    func recent(limit: Int) async throws -> [MusicRecord] {
        var request = MusicRecentlyPlayedRequest<Song>()
        request.limit = limit
        do {
            var records: [MusicRecord] = []
            for song in try await request.response().items { records.append(Self.record(song)) }
            return records
        } catch {
            throw Self.said(error)
        }
    }

    func now() async throws -> NowPlaying {
        let player = SystemMusicPlayer.shared
        let status: String
        switch player.state.playbackStatus {
        case .playing: status = "playing"
        case .paused: status = "paused"
        case .stopped: status = "stopped"
        case .interrupted: status = "interrupted"
        case .seekingForward, .seekingBackward: status = "seeking"
        @unknown default: status = "unknown"
        }
        let entry = player.queue.currentEntry
        return NowPlaying(status: status, title: entry?.title, subtitle: entry?.subtitle, at: player.playbackTime)
    }

    func play(_ kind: MusicKind, id: String) async throws -> MusicRecord? {
        let player = SystemMusicPlayer.shared
        do {
            let record: MusicRecord
            switch kind {
            case .song:
                guard let song = try await Self.song(id) else { return nil }
                player.queue = MusicPlayer.Queue(for: [song], startingAt: nil)
                record = Self.record(song)
            case .album:
                guard let album = try await Self.album(id) else { return nil }
                player.queue = MusicPlayer.Queue(for: [album], startingAt: nil)
                record = Self.record(album)
            case .playlist:
                guard let playlist = try await Self.playlist(id) else { return nil }
                player.queue = MusicPlayer.Queue(for: [playlist], startingAt: nil)
                record = Self.record(playlist)
            case .artist:
                return nil
            }
            try await player.play()
            return record
        } catch {
            throw Self.said(error)
        }
    }

    func transport(_ act: MusicTransport) async throws {
        let player = SystemMusicPlayer.shared
        do {
            switch act {
            case .resume: try await player.play()
            case .pause: player.pause()
            case .next: try await player.skipToNextEntry()
            case .previous: try await player.skipToPreviousEntry()
            }
        } catch {
            throw Self.said(error)
        }
    }

    // An item by its id: the library's first, since a library id (`i.…`, `l.…`, `p.…`) is not a
    // catalogue id and the catalogue refuses one rather than not finding it; then the catalogue's,
    // whose ids are numbers, or `pl.…` for a playlist.

    private static func song(_ id: String) async throws -> Song? {
        var mine = MusicLibraryRequest<Song>()
        mine.filter(matching: \.id, equalTo: MusicItemID(id))
        mine.limit = 1
        if let song = try await mine.response().items.first { return song }
        guard inCatalogue(id) else { return nil }
        return try await MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id)).response().items.first
    }

    private static func album(_ id: String) async throws -> Album? {
        var mine = MusicLibraryRequest<Album>()
        mine.filter(matching: \.id, equalTo: MusicItemID(id))
        mine.limit = 1
        if let album = try await mine.response().items.first { return album }
        guard inCatalogue(id) else { return nil }
        return try await MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id)).response().items.first
    }

    private static func libraryPlaylist(_ id: String) async throws -> Playlist? {
        var mine = MusicLibraryRequest<Playlist>()
        mine.filter(matching: \.id, equalTo: MusicItemID(id))
        mine.limit = 1
        return try await mine.response().items.first
    }

    private static func playlist(_ id: String) async throws -> Playlist? {
        if let playlist = try await libraryPlaylist(id) { return playlist }
        guard inCatalogue(id) else { return nil }
        return try await MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(id)).response().items.first
    }

    static func inCatalogue(_ id: String) -> Bool {
        !id.isEmpty && (id.allSatisfy(\.isNumber) || id.hasPrefix("pl."))
    }

    private static func record(_ song: Song) -> MusicRecord {
        MusicRecord(kind: .song, id: song.id.rawValue, title: song.title, by: song.artistName, on: song.albumTitle, seconds: song.duration)
    }

    private static func record(_ album: Album) -> MusicRecord {
        MusicRecord(kind: .album, id: album.id.rawValue, title: album.title, by: album.artistName)
    }

    private static func record(_ playlist: Playlist) -> MusicRecord {
        MusicRecord(kind: .playlist, id: playlist.id.rawValue, title: playlist.name, by: playlist.curatorName)
    }

    /// MusicKit's error as a sentence that says whose it is: no developer token for the app, no
    /// subscription, nobody signed in to Apple Music.
    private static func said(_ error: any Error) -> any Error {
        if error is ToolFailure || error is CancellationError { return error }
        return ToolFailure("Apple Music did not do that: \(error.localizedDescription)")
    }
}
