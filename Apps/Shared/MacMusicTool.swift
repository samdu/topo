// The hub's: MusicKit's player of the Music app is not on macOS, so on a Mac the Music app is asked
// by script, as Notes is (`NotesTool`). The watch and the television compile this
// folder too and link no tool service.
#if canImport(TopoTools)
import Foundation
import TopoTools
import UniformTypeIdentifiers

/// A song in the Mac's Music library. The id is Music's persistent ID.
struct MacSong: Sendable, Equatable {
    var id: String
    var title: String
    var artist: String?
    var album: String?
    var seconds: TimeInterval?
}

struct MacPlaylist: Sendable, Equatable {
    var id: String
    var title: String
}

/// What the Mac's Music app is doing, or that it is not open.
enum MacPlaying: Sendable, Equatable {
    case closed
    /// `title` is nil when Music names no current track, playing or not.
    case open(state: String, title: String?, artist: String?, at: TimeInterval)
}

/// A speaker Music can play to: a HomePod, an Apple TV, this Mac itself.
struct MacSpeaker: Sendable, Equatable {
    var name: String
    var kind: String
    var available: Bool
    /// Chosen, which is not heard: one another device has taken can stay so while the sound comes
    /// out of the Mac.
    var selected: Bool
    /// Music is connected to it. Read only while Music plays, and never off the Mac itself, whose
    /// own is wrong.
    var active: Bool
    var volume: Int?
    /// False for a screen that takes video alone, which is no speaker but has a name all the same.
    var sounds = true

    var isMac: Bool { kind == "computer" }
}

struct MacSpeakers: Sendable, Equatable {
    var all: [MacSpeaker]
    var playing: Bool
    /// Music's AirPlay is on: off, what it plays comes out of the Mac whatever is selected.
    var airplay: Bool

    var listed: [MacSpeaker] { all.filter(\.sounds) }
    var selected: [MacSpeaker] { all.filter(\.selected) }
    /// The speakers chosen that the sound does not reach. While nothing plays, Music says only
    /// whether it has let go of them all.
    var unheard: [MacSpeaker] { selected.filter { !$0.isMac && !(airplay && (!playing || $0.active)) } }
}

enum MacTransport: String, Sendable, Equatable, CaseIterable {
    case play, pause, next, previous
}

/// The Music app on this Mac: a script on the hub, a fake in the suites.
protocol MacMusicService: Sendable {
    func playlists(limit: Int) async throws -> (playlists: [MacPlaylist], more: Int)
    /// The playlist with that id and what is on it, or nil when there is none.
    func playlist(id: String, limit: Int) async throws -> (playlist: MacPlaylist, songs: [MacSong], more: Int)?
    /// The library's songs by when each was last played, newest first.
    func recent(limit: Int) async throws -> [MacSong]
    func song(id: String) async throws -> MacSong?
    /// The library's songs whose title, artist and album hold every word of `term` between them.
    func search(_ term: String, limit: Int) async throws -> (songs: [MacSong], more: Int)
    func now() async throws -> MacPlaying
    func play(song id: String) async throws
    func play(playlist id: String) async throws
    /// False when Music is not open and was left so; `play` opens it.
    func transport(_ act: MacTransport) async throws -> Bool
    func speakers() async throws -> MacSpeakers
    /// Plays to the speakers of those names, and to no other; `afresh` lets go of them first, since
    /// choosing again what is chosen connects nothing.
    func choose(_ names: [String], afresh: Bool) async throws
    /// Adds the file to the library; the song's id and title where Music says them.
    func add(path: String) async throws -> (id: String, title: String)?
}

/// `topo music` on the hub: the phone's forms where the Mac's Music app has them, and the speakers
/// and the import a phone has no call for.
struct MacMusicTool: Tool {
    let service: any MacMusicService
    /// What `~/` in a path is.
    var home: String = NSHomeDirectory()

    /// At most this many playlists, songs of one, or songs played lately.
    static let listed = 100
    static let lately = 25
    /// What a search answers unless `--limit` says, and the most it may.
    static let found = 25
    static let foundMost = 100

    let name = "music"
    let summary = "play the person's music in the Music app on this Mac, and choose the speakers it plays to"
    let usage = """
    topo music playlists                the playlists in this Mac's Music library, id first
    topo music playlist ID              what is on one of them, in order: kind, id, title, artist, album, length
    topo music search TERM --library [--limit N]
                                        the library's songs whose title, artist and album hold every word of TERM
    topo music recent                   the library's songs played lately, newest first
    topo music now                      what the Music app has on, and whether it is playing
    topo music play                     carry on with what is paused
    topo music play song|playlist ID    play that now, in place of what was on; an id from this Mac's own listings
    topo music pause | next | previous
    topo music speakers                 the speakers Music can play to: name, kind, on or off, volume of those on;
                                        "on, not heard" is chosen but not connected, as when another device took it
    topo music speakers set NAME…       play to these speakers and no others, each name as listed; a set of the
                                        same ones again connects afresh those not heard
    topo music import PATH              add an audio file on this Mac to its Music library

    This is the Music app of the Mac the hub runs on, and whatever it plays is heard in the house. Another
    program that drives the same app can undo what is set here, a pause or a choice of speakers included.
    It reaches the library alone: Apple Music's catalogue is not searched or played from here.

    The first call makes macOS ask the person at this Mac whether Topo Hub may control Music, and waits for
    the answer. Every form but now, pause, next and previous opens the Music app if it is not open.
    """

    enum Kind: String { case song, playlist }

    enum Call: Equatable {
        case playlists
        case playlist(id: String)
        case recent
        case search(String, limit: Int)
        case now
        case play(Kind, id: String)
        case transport(MacTransport)
        case speakers
        case choose([String])
        case add(path: String)
    }

    func run(_ arguments: [String]) async -> ToolReply {
        await PhoneTool.run({ (_: Call) -> (any Authorizer)? in nil }, broker: PermissionBroker(mac: true), usage: usage,
                            parse: { try parse(arguments) }) { call in
            switch call {
            case .playlists:
                let found = try await service.playlists(limit: Self.listed)
                return .ok(PhoneTool.lines(Self.listing(found.playlists.map { PhoneTool.line([$0.id, $0.title]) }, more: found.more),
                                           none: "this Mac's Music library has no playlists"))
            case let .playlist(id):
                guard let found = try await service.playlist(id: id, limit: Self.listed) else { throw Self.missing(.playlist, id) }
                var lines = ["playlist: \(PhoneTool.flat(found.playlist.title))"] + found.songs.map(Self.line)
                if found.songs.isEmpty { lines.append("nothing is on it") }
                return .ok(Self.listing(lines, more: found.more).joined(separator: "\n") + "\n")
            case .recent:
                return .ok(PhoneTool.lines(try await service.recent(limit: Self.lately).map(Self.line),
                                           none: "nothing in this Mac's Music library has been played"))
            case let .search(term, limit):
                let found = try await service.search(term, limit: limit)
                var lines = found.songs.map(Self.line)
                if found.more > 0 { lines.append("and \(found.more) more; ask with more words, or a larger --limit") }
                return .ok(PhoneTool.lines(lines, none: "no song in this Mac's Music library matches \(PhoneTool.flat(term))"))
            case .now:
                return .ok(Self.said(try await service.now()) + "\n")
            case let .play(.song, id):
                guard let song = try await service.song(id: id) else { throw Self.missing(.song, id) }
                try await service.play(song: id)
                return .ok("asked the Music app to play: \(Self.line(song))\n")
            case let .play(.playlist, id):
                guard let found = try await service.playlist(id: id, limit: 0) else { throw Self.missing(.playlist, id) }
                try await service.play(playlist: id)
                return .ok("asked the Music app to play: \(PhoneTool.line(["playlist", id, found.playlist.title]))\n")
            case let .transport(act):
                guard try await service.transport(act) else {
                    throw ToolFailure("the Music app is not open on this Mac, so there is nothing to \(act == .pause ? "pause" : "skip")")
                }
                // Asked already, so a reading that fails is not said as the asking failing.
                let now = try? await service.now()
                return .ok("asked the Music app to \(act.rawValue); \(now.map { "it has: \(Self.said($0))" } ?? "what it has now could not be read")\n")
            case .speakers:
                let speakers = try await service.speakers()
                var lines = speakers.listed.map { Self.line($0, heard: !speakers.playing || !speakers.unheard.contains($0)) }
                if Self.alone(speakers.listed) { lines.append(Self.finding) }
                return .ok(PhoneTool.lines(lines, none: "the Music app lists no speakers"))
            case let .choose(names):
                return .ok(try await choose(names))
            case let .add(path):
                let file = try audio(path)
                guard let song = try await service.add(path: file) else { return .ok("added to this Mac's Music library; Music gave no id for it\n") }
                return .ok("added to this Mac's Music library: \(PhoneTool.line(["song", song.id, song.title]))\n")
            }
        }
    }

    /// The names are matched to what Music lists before anything is changed, and what Music then has
    /// is read back: it can keep the Mac on beside the rest, or play out of the Mac with a speaker
    /// still chosen.
    private func choose(_ names: [String]) async throws -> String {
        let before = try await service.speakers()
        let wanted = try Self.resolve(names, among: before.all)
        let asked = "the Music app was asked to play to \(wanted.joined(separator: ", "))"
        var refusal: ToolFailure?
        do {
            try await service.choose(wanted, afresh: Set(before.selected.map(\.name)) == Set(wanted) && !before.unheard.isEmpty)
        } catch let failure as ToolFailure where failure.status == ToolReply.failed {
            // It may have been refused part of the way: what it has on is said all the same.
            refusal = failure
        }
        let after: MacSpeakers
        do {
            after = try await service.speakers()
        } catch let failure as ToolFailure {
            throw ToolFailure("\(asked), and what it has on could not be read: \((refusal ?? failure).text)", status: failure.status)
        }
        let on = after.selected.map(\.name)
        let said = on.isEmpty ? "none" : on.map(PhoneTool.flat).joined(separator: ", ")
        if let refusal { throw ToolFailure("\(asked), and has on: \(said). \(refusal.text)") }
        guard Set(on) == Set(wanted) else { throw ToolFailure("\(asked), and has on: \(said)") }
        let unheard = after.unheard
        if after.playing, !unheard.isEmpty {
            throw ToolFailure("\(asked), and the sound does not reach \(unheard.map { PhoneTool.flat($0.name) }.joined(separator: ", ")); it may be coming out of this Mac. Another device may have taken it; the same call again connects it afresh")
        }
        let lines = after.selected.map { Self.line($0, heard: true) }
        return PhoneTool.lines([after.playing ? "the Music app is playing to:" : "the Music app is set to play to, and whether the sound reaches them shows once it plays:"] + lines, none: "")
    }

    /// The speakers the names mean, as Music spells them: each whole, in either case and either apostrophe.
    static func resolve(_ names: [String], among all: [MacSpeaker]) throws -> [String] {
        let speakers = all.filter(\.sounds)
        func folded(_ name: String) -> String {
            name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'").lowercased()
        }
        var wanted: [String] = []
        for name in names {
            let exact = speakers.filter { $0.name == name }
            let found = exact.isEmpty ? speakers.filter { folded($0.name) == folded(name) } : exact
            guard let speaker = found.first else {
                let listed = speakers.map { PhoneTool.flat($0.name) }.joined(separator: ", ")
                throw ToolFailure("no speaker called \(PhoneTool.flat(name)); nothing was changed. The Music app lists: \(listed.isEmpty ? "none" : listed)"
                                  + (alone(speakers) ? ". \(finding)" : ""))
            }
            // The script asks for a speaker by its name, one to a line.
            guard found.count == 1, all.filter({ $0.name == speaker.name }).count == 1, speaker.name.rangeOfCharacter(from: .newlines) == nil else {
                throw ToolFailure("\(PhoneTool.flat(name)) does not name one speaker and no other; nothing was changed. The person can rename one in the Home app")
            }
            guard speaker.available else {
                throw ToolFailure("\(PhoneTool.flat(speaker.name)) is not available to the Music app now; nothing was changed")
            }
            if !wanted.contains(speaker.name) { wanted.append(speaker.name) }
        }
        return wanted
    }

    /// Only the Mac itself is listed, which is also how the list reads while Music looks for the rest.
    static func alone(_ speakers: [MacSpeaker]) -> Bool { speakers.allSatisfy(\.isMac) }
    static let finding = "a Music app opened just now takes up to half a minute to find the speakers in the house; ask again then"

    /// The file the path names, if it is one Music adds as a song: a playlist's or a library's own
    /// file would bring in playlists, and a folder everything in it.
    private func audio(_ path: String) throws -> String {
        let whole = path.hasPrefix("~/") ? home + path.dropFirst(1) : path
        guard whole.hasPrefix("/") else {
            throw ToolFailure("\(PhoneTool.flat(path)) is not a whole path; write it from / or ~/", status: ToolReply.usage)
        }
        let file = URL(fileURLWithPath: whole).resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey]) else {
            throw ToolFailure("there is no file at \(PhoneTool.flat(path)) that Topo Hub can see")
        }
        guard values.isRegularFile == true, values.contentType?.conforms(to: .audio) == true,
              values.contentType?.conforms(to: .m3uPlaylist) != true else {
            throw ToolFailure("\(PhoneTool.flat(path)) is not an audio file")
        }
        return file.path
    }

    private static func missing(_ kind: Kind, _ id: String) -> ToolFailure {
        ToolFailure("no \(kind.rawValue) with the id \(id) in this Mac's Music library"
                    + (kind == .song ? "; a song only on a playlist the person follows is played with its playlist" : ""))
    }

    private static func listing(_ lines: [String], more: Int) -> [String] {
        more > 0 ? lines + ["only the first \(listed) are listed, of \(listed + more)"] : lines
    }

    static func line(_ song: MacSong) -> String {
        PhoneTool.line(["song", song.id, song.title, song.artist, song.album, song.seconds.map(length)])
    }

    static func line(_ speaker: MacSpeaker, heard: Bool) -> String {
        PhoneTool.line([speaker.name, speaker.kind, speaker.selected ? (heard ? "on" : "on, not heard") : "off",
                        speaker.selected ? speaker.volume.map { "volume \($0)" } : nil, speaker.available ? nil : "not available"])
    }

    static func said(_ now: MacPlaying) -> String {
        switch now {
        case .closed: return "the Music app is not open on this Mac"
        case let .open(state, title, artist, at):
            if let title { return PhoneTool.line([state, title, artist, "at \(length(at))"]) }
            return state == "stopped" ? "stopped, with nothing queued" : "\(state), and the Music app does not say what"
        }
    }

    /// `3:42`, `1:02:05`.
    static func length(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e7 else { return "0:00" }
        let whole = Int(seconds.rounded())
        if whole >= 3600 { return String(format: "%d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60) }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    func parse(_ arguments: [String]) throws -> Call {
        // `kind` is the phone's search's, read so that its refusal is the catalogue's and not the option's.
        let parsed = try Arguments(arguments, options: ["limit", "kind"], flags: ["library"])
        let words = parsed.words
        if words.first != "search" { try parsed.only([], for: words.first ?? "music") }
        switch (words.first, words.count) {
        case ("search", 2) where !words[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            guard parsed.flags.contains("library") else {
                throw ToolFailure("Apple Music's catalogue is not reached from this Mac; search TERM --library searches the songs in its Music library",
                                  status: ToolReply.usage)
            }
            try parsed.only(["library", "limit"], for: "search TERM --library")
            var limit = Self.found
            if let given = parsed.options["limit"] {
                guard let count = Int(given), (1...Self.foundMost).contains(count) else {
                    throw ToolFailure("--limit \(given) is not a number from 1 to \(Self.foundMost)", status: ToolReply.usage)
                }
                limit = count
            }
            return .search(words[1], limit: limit)
        case ("playlists", 1): return .playlists
        case ("playlist", 2): return .playlist(id: try Self.id(words[1]))
        case ("recent", 1): return .recent
        case ("now", 1): return .now
        case ("play", 1): return .transport(.play)
        case ("play", 3):
            guard let kind = Kind(rawValue: words[1]) else {
                throw ToolFailure("play takes a song or a playlist on this Mac, not \(PhoneTool.flat(words[1]))", status: ToolReply.usage)
            }
            return .play(kind, id: try Self.id(words[2]))
        case ("pause", 1): return .transport(.pause)
        case ("next", 1): return .transport(.next)
        case ("previous", 1): return .transport(.previous)
        case ("speakers", 1): return .speakers
        case ("speakers", 3...) where words[1] == "set":
            let names = Array(words.dropFirst(2))
            guard names.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw Misuse("a speaker's name is empty") }
            return .choose(names)
        case ("import", 2) where !words[1].isEmpty: return .add(path: words[1])
        default:
            throw Misuse("music takes playlists, playlist, search, recent, now, play, pause, next, previous, speakers or import")
        }
    }

    /// Music's persistent ID: sixteen hexadecimal digits. A phone's listing gives ids of another kind.
    private static func id(_ word: String) throws -> String {
        guard word.utf8.count == 16, word.utf8.allSatisfy({ Character(UnicodeScalar($0)).isHexDigit }) else {
            throw ToolFailure("\(PhoneTool.flat(word)) is not an id of this Mac's Music library; playlists, playlist, search and recent give them, and a phone's ids are not this Mac's",
                              status: ToolReply.usage)
        }
        return word.uppercased()
    }
}

/// The Music app, asked by two fixed scripts that `osascript` runs: one of JavaScript for
/// Automation that reads whole properties at a time, and one of AppleScript for what acts, since
/// Music takes a choice of speakers from AppleScript and refuses it from JavaScript. `run` is handed
/// the command, the environment it reads its words from and the seconds it may take, and answers
/// the command's status and what it printed; the hub's is its bounded shell (`InboxService.shell`).
///
/// As in `ScriptedNotes`, nothing of a call is written into a script or a command: each word is one
/// whole environment variable the shell expands inside double quotes.
struct ScriptedMusic: MacMusicService {
    let run: @Sendable (_ command: String, _ environment: [String: String], _ bound: TimeInterval) async -> (status: Int32, output: String)

    /// The longest a script may run, in seconds, since it may wait on macOS's question, and the
    /// longest one may that follows a script Music has answered: the most a call runs, a reading, an
    /// act and a reading, ends inside the tool service's 190.
    static let bound: TimeInterval = 60
    static let boundAfter: TimeInterval = 40

    static let readCommand =
        #"/usr/bin/osascript -l JavaScript -e "$TOPO_MUSIC_SCRIPT" -- "$TOPO_MUSIC_OP" "$TOPO_MUSIC_ARG" "$TOPO_MUSIC_LIMIT""#
    static let actCommand =
        #"/usr/bin/osascript -e "$TOPO_MUSIC_SCRIPT" -- "$TOPO_MUSIC_OP" "$TOPO_MUSIC_ARG""#

    /// Answers one line of JSON, an error included with Apple's number for it.
    static let reads = #"""
    function run(argv) {
      var op = argv[0], arg = argv[1] || "", limit = parseInt(argv[2] || "0", 10);
      // Cut to a title's length, and never through the middle of a character.
      function text(v) {
        var s = v === null || v === undefined ? "" : String(v), t = s.slice(0, 120), last = t.charCodeAt(t.length - 1);
        return last >= 0xD800 && last <= 0xDBFF ? t.slice(0, -1) : t;
      }
      function number(v) { return typeof v === "number" && isFinite(v) ? v : null; }
      // A property of every one of a collection, which Music refuses as missing where it is empty.
      function all(read) {
        try { return read(); } catch (e) { if (e.errorNumber === -1728) return []; throw e; }
      }
      function song(t) {
        return {id: t.persistentID(), name: text(t.name()), artist: text(t.artist()), album: text(t.album()), seconds: number(t.duration())};
      }
      try {
        var app = Application("Music");
        if (op === "now") {
          if (!app.running()) return JSON.stringify({running: false});
          var now = {running: true, state: String(app.playerState())};
          // Asking for the current track is an error while there is none.
          try {
            now.name = text(app.currentTrack.name());
            now.artist = text(app.currentTrack.artist());
            now.position = number(app.playerPosition());
          } catch (e) { if (e.errorNumber !== -1728) throw e; }
          return JSON.stringify(now);
        }
        if (op === "speakers") {
          var d = app.airplayDevices, speakers = [];
          var names = all(function () { return d.name(); });
          var answer = {speakers: speakers, airplay: !!app.airplayEnabled(), state: String(app.playerState())};
          if (names.length === 0) return JSON.stringify(answer);
          var kinds = d.kind(), available = d.available(), selected = d.selected(), active = d.active(), volumes = d.soundVolume(), audio = d.supportsAudio();
          for (var i = 0; i < names.length; i++) {
            speakers.push({name: String(names[i]), kind: String(kinds[i]), available: !!available[i], selected: !!selected[i], active: !!active[i], volume: number(volumes[i]), audio: !!audio[i]});
          }
          return JSON.stringify(answer);
        }
        if (op === "playlists" || op === "playlist") {
          var lists = [], own = app.userPlaylists, followed = app.subscriptionPlaylists;
          var special = all(function () { return own.specialKind(); });
          [own, followed].forEach(function (c) {
            var ids = all(function () { return c.persistentID(); }), titles = all(function () { return c.name(); });
            for (var i = 0; i < ids.length; i++) {
              // The library itself and folders are playlists to Music and not to the person.
              if (c === own && ["folder", "library", "music", "purchased music"].indexOf(String(special[i]).toLowerCase()) >= 0) continue;
              lists.push({id: ids[i], name: text(titles[i]), from: c, at: i});
            }
          });
          if (op === "playlists") {
            return JSON.stringify({playlists: lists.slice(0, limit).map(function (p) { return {id: p.id, name: p.name}; }), more: Math.max(0, lists.length - limit)});
          }
          var found = lists.filter(function (p) { return p.id === arg; })[0];
          if (!found) return JSON.stringify({missing: true});
          var answer = {playlist: {id: found.id, name: found.name}, songs: [], more: 0};
          if (limit > 0) {
            var t = found.from[found.at].tracks;
            var ids = all(function () { return t.persistentID(); });
            if (ids.length > 0) {
              var titles = t.name(), artists = t.artist(), albums = t.album(), lengths = t.duration();
              for (var k = 0; k < ids.length && k < limit; k++) {
                answer.songs.push({id: ids[k], name: text(titles[k]), artist: text(artists[k]), album: text(albums[k]), seconds: number(lengths[k])});
              }
            }
            answer.more = Math.max(0, ids.length - limit);
          }
          return JSON.stringify(answer);
        }
        if (op === "recent" || op === "song" || op === "search") {
          var library = app.libraryPlaylists[0].tracks;
          if (op === "song") {
            var at = all(function () { return library.persistentID(); }).indexOf(arg);
            return JSON.stringify(at < 0 ? {missing: true} : {songs: [song(library[at])]});
          }
          if (op === "search") {
            var wanted = arg.toLowerCase().split(/\s+/).filter(function (w) { return w !== ""; });
            var columns = [function () { return library.name(); }, function () { return library.artist(); }, function () { return library.album(); }].map(all);
            var hits = [];
            columns[0].forEach(function (_, i) {
              var held = columns.map(function (c) { return String(c[i] || ""); }).join("\n").toLowerCase();
              if (wanted.every(function (w) { return held.indexOf(w) >= 0; })) hits.push(i);
            });
            return JSON.stringify({songs: hits.slice(0, limit).map(function (i) { return song(library[i]); }), more: Math.max(0, hits.length - limit)});
          }
          var played = [];
          all(function () { return library.playedDate(); }).forEach(function (date, i) {
            if (date && date.getTime) played.push({at: i, when: date.getTime()});
          });
          played.sort(function (x, y) { return y.when - x.when; });
          return JSON.stringify({songs: played.slice(0, limit).map(function (p) { return song(library[p.at]); })});
        }
        return JSON.stringify({error: "no such operation", number: 0});
      } catch (e) {
        return JSON.stringify({error: String(e.message || e), number: e.errorNumber || 0});
      }
    }
    """#

    /// Answers `ok`, with an added song's id and title on lines of their own; `closed` where Music is
    /// not open and the act is not one to open it for; or `error`, Apple's number and its words.
    /// A choice of speakers made while the Mac alone is on keeps the Mac on beside them, so the Mac
    /// is turned off after it unless it was asked for. Choosing what is already chosen does nothing,
    /// so `rechoose` goes by way of the Mac. While Music plays, a choice waits up to 5 s for every
    /// speaker to be connected. A file is named outside the block that
    /// speaks to Music, which cannot make one of a path itself.
    static let acts = #"""
    on run argv
      set theAct to item 1 of argv
      set theWord to item 2 of argv
      try
        if theAct is in {"pause", "next", "previous"} then
          if not (application "Music" is running) then return "closed"
        end if
        if theAct is "play" then
          tell application "Music" to play
        else if theAct is "pause" then
          tell application "Music" to pause
        else if theAct is "next" then
          tell application "Music" to next track
        else if theAct is "previous" then
          tell application "Music" to previous track
        else if theAct is "song" then
          tell application "Music" to play (first track of library playlist 1 whose persistent ID is theWord) with once
        else if theAct is "playlist" then
          tell application "Music" to play (first playlist whose persistent ID is theWord)
        else if theAct is "choose" or theAct is "rechoose" then
          set theNames to paragraphs of theWord
          tell application "Music"
            set theTargets to {}
            set theRooms to {}
            set keepsComputer to false
            repeat with aName in theNames
              set aDevice to AirPlay device (aName as text)
              if kind of aDevice is computer then
                set keepsComputer to true
              else
                set end of theRooms to aDevice
              end if
              set end of theTargets to aDevice
            end repeat
            if theAct is "rechoose" then set current AirPlay devices to {first AirPlay device whose kind is computer}
            set current AirPlay devices to theTargets
            if not keepsComputer then set selected of (every AirPlay device whose kind is computer) to false
            repeat 10 times
              if (count of theRooms) is 0 or player state is not playing then exit repeat
              set allHeard to AirPlay enabled
              repeat with aRoom in theRooms
                if not (active of (contents of aRoom)) then set allHeard to false
              end repeat
              if allHeard then exit repeat
              delay 0.5
            end repeat
          end tell
        else if theAct is "add" then
          set theFile to POSIX file theWord
          tell application "Music"
            set newTrack to add theFile to library playlist 1
            set madeTrack to newTrack
            try
              set theID to persistent ID of madeTrack
              set theName to name of madeTrack
            on error
              return "ok"
            end try
          end tell
          return "ok" & linefeed & theID & linefeed & theName
        else
          error "no such operation" number 0
        end if
        return "ok"
      on error theProblem number theNumber
        return "error" & linefeed & theNumber & linefeed & theProblem
      end try
    end run
    """#

    /// What the reading script prints.
    struct Answer: Decodable, Equatable {
        struct Song: Decodable, Equatable {
            var id: String
            var name: String
            var artist: String?
            var album: String?
            var seconds: Double?
        }

        struct Playlist: Decodable, Equatable {
            var id: String
            var name: String
        }

        struct Speaker: Decodable, Equatable {
            var name: String
            var kind: String
            var available: Bool
            var selected: Bool
            var active: Bool
            var volume: Int?
            var audio: Bool
        }

        var error: String?
        var number: Int?
        var missing: Bool?
        var running: Bool?
        var state: String?
        var name: String?
        var artist: String?
        var position: Double?
        var playlists: [Playlist]?
        var playlist: Playlist?
        var songs: [Song]?
        var more: Int?
        var speakers: [Speaker]?
        var airplay: Bool?
    }

    func playlists(limit: Int) async throws -> (playlists: [MacPlaylist], more: Int) {
        let answer = try await read("playlists", limit: limit)
        guard let playlists = answer.playlists else { throw Self.unreadable }
        return (playlists.map { MacPlaylist(id: $0.id, title: $0.name) }, answer.more ?? 0)
    }

    func playlist(id: String, limit: Int) async throws -> (playlist: MacPlaylist, songs: [MacSong], more: Int)? {
        let answer = try await read("playlist", id, limit: limit)
        if answer.missing == true { return nil }
        guard let playlist = answer.playlist, let songs = answer.songs else { throw Self.unreadable }
        return (MacPlaylist(id: playlist.id, title: playlist.name), songs.map(Self.song), answer.more ?? 0)
    }

    func recent(limit: Int) async throws -> [MacSong] {
        guard let songs = try await read("recent", limit: limit).songs else { throw Self.unreadable }
        return songs.map(Self.song)
    }

    func song(id: String) async throws -> MacSong? {
        let answer = try await read("song", id)
        if answer.missing == true { return nil }
        guard let song = answer.songs?.first else { throw Self.unreadable }
        return Self.song(song)
    }

    func search(_ term: String, limit: Int) async throws -> (songs: [MacSong], more: Int) {
        let answer = try await read("search", term, limit: limit)
        guard let songs = answer.songs else { throw Self.unreadable }
        return (songs.map(Self.song), answer.more ?? 0)
    }

    func now() async throws -> MacPlaying {
        let answer = try await read("now")
        if answer.running == false { return .closed }
        guard let state = answer.state else { throw Self.unreadable }
        let seeking = ["fast forwarding", "rewinding"].contains(state)
        return .open(state: seeking ? "seeking" : state, title: Self.said(answer.name), artist: Self.said(answer.artist), at: answer.position ?? 0)
    }

    func speakers() async throws -> MacSpeakers {
        let answer = try await read("speakers")
        guard let speakers = answer.speakers, let airplay = answer.airplay, let state = answer.state else { throw Self.unreadable }
        return MacSpeakers(all: speakers.map {
            MacSpeaker(name: $0.name, kind: $0.kind, available: $0.available, selected: $0.selected, active: $0.active,
                       volume: $0.volume, sounds: $0.audio)
        }, playing: state == "playing", airplay: airplay)
    }

    func play(song id: String) async throws { _ = try await act("song", id, after: true) }
    func play(playlist id: String) async throws { _ = try await act("playlist", id, after: true) }
    func transport(_ act: MacTransport) async throws -> Bool { try await self.act(act.rawValue) != ["closed"] }
    func choose(_ names: [String], afresh: Bool) async throws { _ = try await act(afresh ? "rechoose" : "choose", names.joined(separator: "\n"), after: true) }

    func add(path: String) async throws -> (id: String, title: String)? {
        let lines = try await act("add", path)
        guard lines.count >= 3 else { return nil }
        return (lines[1], lines.dropFirst(2).joined(separator: " "))
    }

    private static func song(_ song: Answer.Song) -> MacSong {
        MacSong(id: song.id, title: song.name, artist: said(song.artist), album: said(song.album), seconds: song.seconds)
    }

    private static func said(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }

    private static let unreadable = ToolFailure("the Music app answered something unreadable")

    /// Apple's numbers for the errors told apart: not allowed to send Music events, a thing that is
    /// not there, no result where one was looked for, and a file Music would not take.
    static let notAllowed = -1743
    static let noSuchObject = -1728
    static let noResult: Set<Int> = [-2753, -2763]
    static let badFile = -50

    private func read(_ operation: String, _ argument: String = "", limit: Int = 0) async throws -> Answer {
        let output = try await printed(Self.readCommand, [
            "TOPO_MUSIC_SCRIPT": Self.reads, "TOPO_MUSIC_OP": operation, "TOPO_MUSIC_ARG": argument,
            "TOPO_MUSIC_LIMIT": String(limit),
        ], bound: Self.bound, acts: false)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(output.utf8)) else { throw Self.unreadable }
        if let error = answer.error { throw Self.refusal(answer.number ?? 0, error, of: operation) }
        return answer
    }

    /// The lines the acting script printed, the first `ok` or `closed`. `after` is a script that
    /// follows one Music has answered.
    private func act(_ operation: String, _ argument: String = "", after: Bool = false) async throws -> [String] {
        let output = try await printed(Self.actCommand, [
            "TOPO_MUSIC_SCRIPT": Self.acts, "TOPO_MUSIC_OP": operation, "TOPO_MUSIC_ARG": argument,
        ], bound: after ? Self.boundAfter : Self.bound, acts: true)
        let lines = output.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        switch lines[0] {
        case "ok", "closed": return lines
        case "error" where lines.count >= 2: throw Self.refusal(Int(lines[1]) ?? 0, lines.dropFirst(2).joined(separator: " "), of: operation)
        default: throw Self.unreadable
        }
    }

    private func printed(_ command: String, _ environment: [String: String], bound: TimeInterval, acts: Bool) async throws -> String {
        // The service's bound may have passed while an earlier script of this call ran: the caller
        // has been told so, and nothing more is asked of Music.
        try Task.checkCancellation()
        let ran = await run(command, environment, bound)
        try Task.checkCancellation()
        // Ended at the bound, or for printing more than the shell reads, as `ScriptedNotes` tells them apart.
        if ran.status == 124 || ran.status == 137 {
            guard ran.output.isEmpty else { throw ToolFailure("the Music app answered more than can be read at once") }
            throw ToolFailure(
                "the Music app did not answer within \(Int(bound)) s\(acts ? ", and may or may not have done it" : ""). If macOS is asking whether Topo Hub may control Music, the person at this Mac has to answer it; ask them, then call again.",
                status: ToolReply.timedOut)
        }
        guard ran.status == 0 else { throw ToolFailure("the script that asks the Music app did not run (status \(ran.status))") }
        return ran.output
    }

    private static func refusal(_ number: Int, _ words: String, of operation: String) -> ToolFailure {
        switch (number, operation) {
        case (notAllowed, _):
            ToolFailure(
                "Topo Hub is not allowed to control Music on this Mac. The person can allow it in System Settings, under Privacy & Security › Automation › Topo Hub › Music; ask them, rather than trying again.",
                status: ToolReply.denied)
        case (noSuchObject, "song"), (noSuchObject, "playlist"):
            ToolFailure("the Music app no longer has that \(operation)")
        case (badFile, "add"):
            ToolFailure("the Music app could not read that file; one in the person's Music folder is one it can")
        case (_, "add") where noResult.contains(number):
            ToolFailure("the Music app added nothing for that file")
        default:
            ToolFailure("the Music app refused that: \(PhoneTool.flat(words))")
        }
    }
}
#endif
