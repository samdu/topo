import Foundation
import JavaScriptCore
import TopoTools
import XCTest

@testable import Topo

/// A Music app behind the two scripts: what each was run with, and what the test has it answer, in
/// turn; the last answer stands for every run after it.
private final class Script: @unchecked Sendable {
    struct Ran: Equatable {
        var command: String
        var environment: [String: String]
        var bound: TimeInterval
        var words: [String] { ["TOPO_MUSIC_OP", "TOPO_MUSIC_ARG"].compactMap { environment[$0] } }
    }

    private let lock = NSLock()
    private var _ran: [Ran] = []
    private var answers: [(status: Int32, output: String)]

    init(_ outputs: String...) { answers = outputs.map { (0, $0) } }
    init(status: Int32, _ output: String = "") { answers = [(status, output)] }
    init(answers: [(status: Int32, output: String)]) { self.answers = answers }

    var ran: [Ran] { lock.withLock { _ran } }
    /// The acts asked for, each with its word, and not the readings.
    var acts: [[String]] { ran.filter { $0.command == ScriptedMusic.actCommand }.map(\.words) }
    var service: ScriptedMusic {
        ScriptedMusic { [self] command, environment, bound in
            lock.withLock {
                _ran.append(Ran(command: command, environment: environment, bound: bound))
                return answers.count > 1 ? answers.removeFirst() : answers[0]
            }
        }
    }
}

private let tune = "00000000000000A1"
private let list = "00000000000000B2"
private let song = #"{"songs":[{"id":"00000000000000A1","name":"Tide","artist":"The Lamps","album":"Harbour","seconds":222.4}]}"#

/// Every speaker that is on is connected, unless the Music app is said not to reach `lost`.
private func speakers(playing: Bool = false, airplay: Bool = true, lost: String = "", _ rows: (name: String, kind: String, on: Bool)...) -> String {
    let each = rows.map { #"{"name":"\#($0.name)","kind":"\#($0.kind)","available":\#($0.kind != "gone"),"selected":\#($0.on),"active":\#($0.on && $0.name != lost),"volume":30,"audio":\#($0.kind != "Screen")}"# }
    return #"{"speakers":[\#(each.joined(separator: ","))],"airplay":\#(airplay),"state":"\#(playing ? "playing" : "paused")"}"#
}

private let mac = speakers(("This Mac", "computer", true), ("Attic", "HomePod", false), ("Cook’s Corner", "HomePod", false), ("Shed", "gone", false))

final class MacMusicToolTests: XCTestCase {
    private func run(_ script: Script, _ arguments: String...) async -> ToolReply {
        await MacMusicTool(service: script.service).run(arguments)
    }

    // MARK: Parsing

    func testTheCallsTheToolTakes() throws {
        let tool = MacMusicTool(service: Script("").service)
        XCTAssertEqual(try tool.parse(["playlists"]), .playlists)
        XCTAssertEqual(try tool.parse(["playlist", "00000000000000b2"]), .playlist(id: list))
        XCTAssertEqual(try tool.parse(["recent"]), .recent)
        XCTAssertEqual(try tool.parse(["search", "low tide", "--library"]), .search("low tide", limit: MacMusicTool.found))
        XCTAssertEqual(try tool.parse(["search", "tide", "--library", "--limit", "3"]), .search("tide", limit: 3))
        XCTAssertEqual(try tool.parse(["now"]), .now)
        XCTAssertEqual(try tool.parse(["play"]), .transport(.play))
        XCTAssertEqual(try tool.parse(["play", "song", tune]), .play(.song, id: tune))
        XCTAssertEqual(try tool.parse(["play", "playlist", list]), .play(.playlist, id: list))
        XCTAssertEqual(try tool.parse(["pause"]), .transport(.pause))
        XCTAssertEqual(try tool.parse(["next"]), .transport(.next))
        XCTAssertEqual(try tool.parse(["previous"]), .transport(.previous))
        XCTAssertEqual(try tool.parse(["speakers"]), .speakers)
        XCTAssertEqual(try tool.parse(["speakers", "set", "Attic", "Shed"]), .choose(["Attic", "Shed"]))
        XCTAssertEqual(try tool.parse(["import", "~/Music/a.mp3"]), .add(path: "~/Music/a.mp3"))
    }

    func testWhatTheToolDoesNotTakeIsAUsageErrorAndAsksMusicNothing() async {
        let script = Script(mac)
        for arguments in [
            [], ["playlist"], ["playlist", "p.abc"], ["play", "song"], ["play", "song", "i.abc"], ["play", "song", "1440833060"],
            ["play", "album", tune], ["play", "artist", tune], ["stop"], ["now", "--limit", "3"],
            ["speakers", "set"], ["speakers", "set", " "], ["speakers", "Attic"], ["import"], ["import", ""],
            // The phone's form: the catalogue is not reached from the Mac.
            ["search", "tide"], ["search", "tide", "--kind", "song"],
            ["search", " ", "--library"], ["search", "tide", "--library", "--kind", "song"], ["search", "tide", "--library", "--limit", "0"],
            ["search", "tide", "--library", "--limit", "101"], ["recent", "--library"],
        ] {
            let reply = await MacMusicTool(service: script.service).run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, arguments.joined(separator: " "))
        }
        XCTAssertEqual(script.ran, [])
        let search = await run(script, "search", "tide")
        XCTAssertTrue(search.text.contains("catalogue is not reached from this Mac; search TERM --library"), search.text)
    }

    // MARK: What is said

    func testTheListingsAreThePhonesLines() async {
        let lists = await run(Script(#"{"playlists":[{"id":"00000000000000B2","name":"Slow\nmorning"}],"more":0}"#), "playlists")
        XCTAssertEqual(lists.text, "00000000000000B2 | Slow morning\n")
        let more = await run(Script(#"{"playlists":[{"id":"00000000000000B2","name":"Slow"}],"more":7}"#), "playlists")
        XCTAssertEqual(more.text, "00000000000000B2 | Slow\nonly the first 100 are listed, of 107\n")
        let none = await run(Script(#"{"playlists":[],"more":0}"#), "playlists")
        XCTAssertEqual(none.text, "this Mac's Music library has no playlists\n")
        let one = await run(Script(#"{"playlist":{"id":"00000000000000B2","name":"Slow"},"songs":[{"id":"00000000000000A1","name":"Tide","artist":"The Lamps","album":"","seconds":3725}],"more":0}"#), "playlist", list)
        XCTAssertEqual(one.text, "playlist: Slow\nsong | 00000000000000A1 | Tide | The Lamps | 1:02:05\n")
        let empty = await run(Script(#"{"playlist":{"id":"00000000000000B2","name":"Slow"},"songs":[],"more":0}"#), "playlist", list)
        XCTAssertEqual(empty.text, "playlist: Slow\nnothing is on it\n")
        let gone = await run(Script(#"{"missing":true}"#), "playlist", list)
        XCTAssertEqual(gone.text, "topo: no playlist with the id \(list) in this Mac's Music library\n")
        let recent = await run(Script(song), "recent")
        XCTAssertEqual(recent.text, "song | 00000000000000A1 | Tide | The Lamps | Harbour | 3:42\n")
        let found = await run(Script(#"{"songs":[{"id":"00000000000000A1","name":"Tide"}],"more":2}"#), "search", "tide", "--library", "--limit", "1")
        XCTAssertEqual(found.text, "song | 00000000000000A1 | Tide\nand 2 more; ask with more words, or a larger --limit\n")
        let unfound = await run(Script(#"{"songs":[],"more":0}"#), "search", "reef", "--library")
        XCTAssertEqual(unfound.text, "no song in this Mac's Music library matches reef\n")
        let unplayed = await run(Script(#"{"songs":[]}"#), "recent")
        XCTAssertEqual(unplayed.text, "nothing in this Mac's Music library has been played\n")
    }

    func testNowSaysWhatMusicSaysAndNoMore() async {
        for (answer, said) in [
            (#"{"running":true,"state":"playing","name":"Tide","artist":"The Lamps","position":61}"#, "playing | Tide | The Lamps | at 1:01"),
            (#"{"running":true,"state":"rewinding","name":"Tide","artist":"","position":1}"#, "seeking | Tide | at 0:01"),
            (#"{"running":true,"state":"stopped"}"#, "stopped, with nothing queued"),
            // Music can play what it names no track for: that is not an empty queue.
            (#"{"running":true,"state":"playing"}"#, "playing, and the Music app does not say what"),
            (#"{"running":false}"#, "the Music app is not open on this Mac"),
        ] {
            let reply = await run(Script(answer), "now")
            XCTAssertEqual(reply.text, said + "\n")
        }
    }

    // MARK: Playing

    func testASongOrAPlaylistIsLookedUpAndThenPlayed() async {
        let one = Script(song, "ok\n")
        let played = await run(one, "play", "song", tune)
        XCTAssertEqual(played.text, "asked the Music app to play: song | 00000000000000A1 | Tide | The Lamps | Harbour | 3:42\n")
        XCTAssertEqual(one.ran.map(\.words), [["song", tune], ["song", tune]])
        XCTAssertEqual(one.ran.map(\.command), [ScriptedMusic.readCommand, ScriptedMusic.actCommand])
        let whole = Script(#"{"playlist":{"id":"00000000000000B2","name":"Slow"},"songs":[],"more":40}"#, "ok\n")
        let started = await run(whole, "play", "playlist", list)
        XCTAssertEqual(started.text, "asked the Music app to play: playlist | 00000000000000B2 | Slow\n")
        XCTAssertEqual(whole.acts, [["playlist", list]])
        let missing = Script(#"{"missing":true}"#)
        let reply = await run(missing, "play", "song", tune)
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertEqual(missing.acts, [])
    }

    func testTransportSaysWhatIsOnAfterIt() async {
        let script = Script("ok\n", #"{"running":true,"state":"paused","name":"Tide","artist":"The Lamps","position":5}"#)
        let paused = await run(script, "pause")
        XCTAssertEqual(paused.text, "asked the Music app to pause; it has: paused | Tide | The Lamps | at 0:05\n")
        XCTAssertEqual(script.acts, [["pause", ""]])
        // The act was taken: a reading that then fails is not the act failing.
        let unread = await run(Script(answers: [(0, "ok\n"), (137, "")]), "next")
        XCTAssertEqual(unread.status, 0)
        XCTAssertEqual(unread.text, "asked the Music app to next; what it has now could not be read\n")
        let closed = Script("closed\n")
        let nothing = await run(closed, "pause")
        XCTAssertEqual(nothing.text, "topo: the Music app is not open on this Mac, so there is nothing to pause\n")
        XCTAssertEqual(closed.ran.count, 1)
    }

    // MARK: Speakers

    func testTheSpeakersAreALineEach() async {
        let reply = await run(Script(mac), "speakers")
        XCTAssertEqual(reply.text, """
        This Mac | computer | on | volume 30
        Attic | HomePod | off
        Cook’s Corner | HomePod | off
        Shed | gone | off | not available

        """)
        let early = await run(Script(speakers(("This Mac", "computer", true))), "speakers")
        XCTAssertTrue(early.text.contains("takes up to half a minute to find the speakers"), early.text)
    }

    func testSpeakersAreChosenByTheNamesMusicGivesAndReadBack() async {
        let after = speakers(("This Mac", "computer", false), ("Attic", "HomePod", true), ("Cook’s Corner", "HomePod", true))
        let script = Script(mac, "ok\n", after)
        let reply = await run(script, "speakers", "set", "cook's corner", "Attic", "attic")
        XCTAssertEqual(reply.text, """
        the Music app is set to play to, and whether the sound reaches them shows once it plays:
        Attic | HomePod | on | volume 30
        Cook’s Corner | HomePod | on | volume 30

        """)
        XCTAssertEqual(script.acts, [["choose", "Cook’s Corner\nAttic"]])
        // All of it ends before the tool service's bound does.
        XCTAssertLessThan(script.ran.map(\.bound).reduce(0, +), 190)
    }

    func testASpeakerThatIsNotThereChangesNothing() async {
        for (names, said) in [(["Attic", "Cellar"], "no speaker called Cellar"), (["Shed"], "Shed is not available")] {
            let script = Script(mac)
            let reply = await MacMusicTool(service: script.service).run(["speakers", "set"] + names)
            XCTAssertEqual(reply.status, ToolReply.failed)
            XCTAssertTrue(reply.text.contains(said), reply.text)
            XCTAssertEqual(script.acts, [])
        }
        let twins = Script(speakers(("Attic", "HomePod", false), ("Attic", "Apple TV", false)))
        let reply = await run(twins, "speakers", "set", "Attic")
        XCTAssertTrue(reply.text.contains("does not name one speaker and no other"), reply.text)
        XCTAssertEqual(twins.acts, [])
        // The script asks by name, so a screen that plays no sound shares one all the same.
        let screen = Script(speakers(("Attic", "Screen", false), ("Attic", "HomePod", false)))
        let shared = await run(screen, "speakers", "set", "Attic")
        XCTAssertEqual(shared.status, ToolReply.failed)
        XCTAssertEqual(screen.acts, [])
        let listed = await run(screen, "speakers")
        XCTAssertEqual(listed.text, "Attic | HomePod | off\n")
    }

    /// A speaker another device took stays chosen while Music plays out of the Mac, and choosing
    /// it again connects nothing (music-butler's `airplay-findings.md`, Q1).
    func testASpeakerChosenAndNotHeardIsConnectedAfreshAndNeverSaidAsPlaying() async {
        let lost = speakers(playing: true, airplay: false, lost: "Attic", ("This Mac", "computer", false), ("Attic", "HomePod", true))
        let back = speakers(playing: true, ("This Mac", "computer", false), ("Attic", "HomePod", true))
        let listed = await run(Script(lost), "speakers")
        XCTAssertEqual(listed.text, "This Mac | computer | off\nAttic | HomePod | on, not heard | volume 30\n")
        let healed = Script(lost, "ok\n", back)
        let reply = await run(healed, "speakers", "set", "Attic")
        XCTAssertEqual(reply.text, "the Music app is playing to:\nAttic | HomePod | on | volume 30\n")
        XCTAssertEqual(healed.acts, [["rechoose", "Attic"]])
        let still = await run(Script(lost, "ok\n", lost), "speakers", "set", "Attic")
        XCTAssertEqual(still.status, ToolReply.failed)
        XCTAssertTrue(still.text.contains("the sound does not reach Attic"), still.text)
        // Paused, Music says only that it let go; connected, the same choice is left alone.
        let paused = Script(speakers(airplay: false, ("Attic", "HomePod", true)), "ok\n", speakers(("Attic", "HomePod", true)))
        _ = await run(paused, "speakers", "set", "Attic")
        XCTAssertEqual(paused.acts, [["rechoose", "Attic"]])
        let same = Script(back, "ok\n", back)
        _ = await run(same, "speakers", "set", "Attic")
        XCTAssertEqual(same.acts, [["choose", "Attic"]])
        // One of two connected, and the Mac alone, which has nothing to connect to.
        let half = speakers(playing: true, lost: "Loft", ("Attic", "HomePod", true), ("Loft", "HomePod", true))
        let partial = await run(Script(half, "ok\n", half), "speakers", "set", "Attic", "Loft")
        XCTAssertTrue(partial.text.contains("does not reach Loft;"), partial.text)
        let mac = speakers(playing: true, airplay: false, lost: "This Mac", ("This Mac", "computer", true))
        let alone = await run(Script(mac, "ok\n", mac), "speakers", "set", "This Mac")
        XCTAssertEqual(alone.text, "the Music app is playing to:\nThis Mac | computer | on | volume 30\n")
    }

    /// Music answers a choice it did not take as one it did.
    func testAChoiceMusicDidNotTakeIsAFailure() async {
        let reply = await run(Script(mac, "ok\n", mac), "speakers", "set", "Attic")
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertEqual(reply.text, "topo: the Music app was asked to play to Attic, and has on: This Mac\n")
        // Refused part of the way, what is on is still said.
        let part = await run(Script(mac, "error\n-15014\nAn error of type -15014 has occurred.", mac), "speakers", "set", "Attic")
        XCTAssertEqual(part.status, ToolReply.failed)
        XCTAssertTrue(part.text.contains("has on: This Mac. the Music app refused that"), part.text)
        let beside = await run(Script(mac, "ok\n", speakers(("This Mac", "computer", true), ("Attic", "HomePod", true))), "speakers", "set", "Attic")
        XCTAssertEqual(beside.status, ToolReply.failed)
        let unread = await run(Script(answers: [(0, mac), (0, "ok\n"), (137, "")]), "speakers", "set", "Attic")
        XCTAssertEqual(unread.status, ToolReply.timedOut)
        XCTAssertTrue(unread.text.contains("was asked to play to Attic, and what it has on could not be read"), unread.text)
    }

    // MARK: Import

    func testAnAudioFileIsAddedByItsWholePath() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "music-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: "Folder.mp3"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["-e \"$HOME\".mp3", "notes.txt", "library.xml", "list.m3u", "list.m3u8"] {
            try Data("x".utf8).write(to: home.appending(path: name))
        }
        let script = Script("ok\n00000000000000A1\nTide\n")
        let tool = MacMusicTool(service: script.service, home: home.path)
        let added = await tool.run(["import", "~/-e \"$HOME\".mp3"])
        XCTAssertEqual(added.text, "added to this Mac's Music library: song | 00000000000000A1 | Tide\n")
        XCTAssertEqual(script.acts, [["add", home.resolvingSymlinksInPath().appending(path: "-e \"$HOME\".mp3").path]])
        for path in ["~/Folder.mp3", "~/notes.txt", "~/library.xml", "~/list.m3u", "~/list.m3u8", "~/gone.mp3", "a.mp3", "~"] {
            let reply = await tool.run(["import", path])
            XCTAssertNotEqual(reply.status, 0, path)
        }
        XCTAssertEqual(script.ran.count, 1)
        for (answer, said) in [("error\n-50\nAn error.", "could not read that file"), ("error\n-2753\nnot defined", "added nothing"), ("ok", "gave no id")] {
            let reply = await MacMusicTool(service: Script(answer).service, home: home.path).run(["import", "~/-e \"$HOME\".mp3"])
            XCTAssertTrue(reply.text.contains(said), reply.text)
        }
    }

    // MARK: The scripts

    func testTheScriptsAreHandedTheCallAsArgumentsAndNeverAsText() async throws {
        let name = "Attic\"; do shell script \"true"
        let script = Script("ok\n")
        try await script.service.choose([name], afresh: false)
        XCTAssertEqual(script.ran, [Script.Ran(command: ScriptedMusic.actCommand, environment: [
            "TOPO_MUSIC_SCRIPT": ScriptedMusic.acts, "TOPO_MUSIC_OP": "choose", "TOPO_MUSIC_ARG": name,
        ], bound: ScriptedMusic.boundAfter)])
        XCTAssertEqual(ScriptedMusic.actCommand, #"/usr/bin/osascript -e "$TOPO_MUSIC_SCRIPT" -- "$TOPO_MUSIC_OP" "$TOPO_MUSIC_ARG""#)
        XCTAssertEqual(ScriptedMusic.readCommand,
                       #"/usr/bin/osascript -l JavaScript -e "$TOPO_MUSIC_SCRIPT" -- "$TOPO_MUSIC_OP" "$TOPO_MUSIC_ARG" "$TOPO_MUSIC_LIMIT""#)
    }

    func testTheScriptsTakeNothingOutAndRunNoShell() {
        for word in ["delete", "duplicate", "move ", "make new", "do shell script", "run script", "open location", "System Events"] {
            XCTAssertFalse(ScriptedMusic.acts.contains(word), word)
        }
        for word in ["delete", "duplicate", "make(", ".play(", ".pause(", ".add(", "doShellScript", "includeStandardAdditions"] {
            XCTAssertFalse(ScriptedMusic.reads.contains(word), word)
        }
    }

    func testARefusalOfAutomationSaysWhereItIsAllowed() async {
        for (answer, call) in [(#"{"error":"Not authorized.","number":-1743}"#, "now"), ("error\n-1743\nNot authorized.", "pause")] {
            let reply = await run(Script(answer), call)
            XCTAssertEqual(reply.status, ToolReply.denied)
            XCTAssertTrue(reply.text.contains("Privacy & Security › Automation › Topo Hub › Music"), reply.text)
        }
    }

    func testAScriptEndedAtItsBoundSaysThePromptMayBeUpAndTheActMayStand() async {
        for status: Int32 in [124, 137] {
            let read = await run(Script(status: status), "playlists")
            XCTAssertEqual(read.status, ToolReply.timedOut)
            XCTAssertTrue(read.text.contains("If macOS is asking whether Topo Hub may control Music"), read.text)
            XCTAssertFalse(read.text.contains("may or may not have done it"), read.text)
            let act = await run(Script(status: status), "pause")
            XCTAssertEqual(act.status, ToolReply.timedOut)
            XCTAssertTrue(act.text.contains("may or may not have done it"), act.text)
        }
        let long = await run(Script(status: 137, #"{"playlists":["#), "playlists")
        XCTAssertEqual(long.text, "topo: the Music app answered more than can be read at once\n")
    }

    func testAScriptThatDidNotRunOrAnsweredNothingReadableFails() async {
        let unrun = await run(Script(status: 1), "playlists")
        XCTAssertEqual(unrun.text, "topo: the script that asks the Music app did not run (status 1)\n")
        // An answer without what was asked for is not an empty library.
        for (answer, call) in [("execution error", "playlists"), ("{}", "playlists"), ("{}", "recent"), ("{}", "now"), ("{}", "speakers"), ("", "pause")] {
            let reply = await run(Script(answer), call)
            XCTAssertEqual(reply.status, ToolReply.failed)
            XCTAssertEqual(reply.text, "topo: the Music app answered something unreadable\n", call)
        }
        let refused = await run(Script("error\n-1712\nAppleEvent timed out."), "next")
        XCTAssertEqual(refused.text, "topo: the Music app refused that: AppleEvent timed out.\n")
    }

    // MARK: The reading script, run by JavaScriptCore against a Music made of plain objects

    /// `refusing` is Apple's number every reading of the library is refused with.
    private func scripted(_ operation: String, _ argument: String = "", limit: Int = 100, with setup: String = "", refusing: Int? = nil) throws -> ScriptedMusic.Answer {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        function failed(number) { var e = new Error("refused"); e.errorNumber = number; return e; }
        // A collection answers a property of all its members, refused as missing where it has none.
        function collection(rows, properties) {
          var each = rows.map(function (row) {
            var one = {};
            properties.forEach(function (p) { one[p] = function () { return row[p] === undefined ? null : row[p]; }; });
            if (row.tracks) one.tracks = row.tracks;
            return one;
          });
          properties.forEach(function (p) {
            Object.defineProperty(each, p, {value: function () {
              if (\(refusing ?? 0)) throw failed(\(refusing ?? 0));
              if (rows.length === 0) throw failed(-1728);
              return rows.map(function (row) { return row[p] === undefined ? null : row[p]; });
            }});
          });
          return each;
        }
        var song = ["persistentID", "name", "artist", "album", "duration", "playedDate"];
        var songs = [
          {persistentID: "A1", name: "Tide", artist: "The Lamps", album: "Harbour", duration: 222.5, playedDate: new Date(2000)},
          {persistentID: "A2", name: "Unheard", artist: "The Lamps", album: "Harbour", duration: 10},
          {persistentID: "A3", name: "Ebb", duration: null, playedDate: new Date(3000)}
        ];
        var own = [
          {persistentID: "L0", name: "Library", specialKind: "Music", tracks: collection(songs, song)},
          {persistentID: "B1", name: "Trips", specialKind: "folder", tracks: collection(songs, song)},
          {persistentID: "B2", name: "Slow", specialKind: "none", tracks: collection(songs, song)},
          {persistentID: "B3", name: "Empty", specialKind: "none", tracks: collection([], song)}
        ];
        var followed = [{persistentID: "C1", name: "New songs", tracks: collection(songs.slice(0, 1), song)}];
        var open = true, state = "playing", current = songs[0];
        var rooms = [
          {name: "This Mac", kind: "computer", available: true, selected: true, active: false, soundVolume: 50, supportsAudio: true},
          {name: "Screen", kind: "TV", available: true, selected: false, active: false, soundVolume: 50, supportsAudio: false},
          {name: "Attic", kind: "HomePod", available: false, selected: false, active: true, soundVolume: 50, supportsAudio: true}
        ];
        \(setup)
        function Application() {
          return {
            running: function () { return open; }, playerState: function () { return state; }, playerPosition: function () { return 12.5; },
            airplayEnabled: function () { return true; },
            get currentTrack() {
              function ask(p) { return function () { if (!current) throw failed(\(refusing ?? -1728)); return current[p]; }; }
              return {name: ask("name"), artist: ask("artist")};
            },
            airplayDevices: collection(rooms, ["name", "kind", "available", "selected", "active", "soundVolume", "supportsAudio"]),
            userPlaylists: collection(own, ["persistentID", "name", "specialKind"]),
            subscriptionPlaylists: collection(followed, ["persistentID", "name"]),
            libraryPlaylists: [{tracks: collection(songs, song)}]
          };
        }
        """)
        context.evaluateScript(ScriptedMusic.reads)
        let printed = context.objectForKeyedSubscript("run").call(withArguments: [[operation, argument, String(limit)]])
        XCTAssertNil(context.exception, "\(context.exception!)")
        return try JSONDecoder().decode(ScriptedMusic.Answer.self, from: Data(XCTUnwrap(printed?.toString()).utf8))
    }

    func testTheScriptListsThePersonsPlaylistsAndWhatIsOnThem() throws {
        let all = try scripted("playlists")
        XCTAssertEqual(all.playlists?.map(\.id), ["B2", "B3", "C1"])
        XCTAssertEqual(all.more, 0)
        let cut = try scripted("playlists", limit: 2)
        XCTAssertEqual(cut.playlists?.map(\.id), ["B2", "B3"])
        XCTAssertEqual(cut.more, 1)
        XCTAssertEqual(try scripted("playlists", with: "own = []; followed = [];").playlists, [])
        let slow = try scripted("playlist", "B2", limit: 2)
        XCTAssertEqual(slow.playlist?.name, "Slow")
        XCTAssertEqual(slow.songs?.map(\.id), ["A1", "A2"])
        XCTAssertEqual(slow.more, 1)
        XCTAssertEqual(try scripted("playlist", "C1").songs?.map(\.name), ["Tide"])
        XCTAssertEqual(try scripted("playlist", "B3").songs, [])
        XCTAssertEqual(try scripted("playlist", "B2", limit: 0).songs, [])
        XCTAssertEqual(try scripted("playlist", "Z9").missing, true)
    }

    func testTheScriptReadsTheLibraryByWhatWasPlayedAndById() throws {
        XCTAssertEqual(try scripted("recent", limit: 25).songs?.map(\.id), ["A3", "A1"])
        XCTAssertEqual(try scripted("recent", limit: 1).songs?.map(\.id), ["A3"])
        XCTAssertEqual(try scripted("recent", with: "songs = [];").songs, [])
        let found = try XCTUnwrap(scripted("song", "A1").songs?.first)
        XCTAssertEqual(found, .init(id: "A1", name: "Tide", artist: "The Lamps", album: "Harbour", seconds: 222.5))
        XCTAssertEqual(try scripted("song", "Z9").missing, true)
        XCTAssertEqual(try scripted("search", " LAMPS  tide ").songs?.map(\.id), ["A1"])
        let lamps = try scripted("search", "lamps", limit: 1)
        XCTAssertEqual(lamps.songs?.map(\.id), ["A1"])
        XCTAssertEqual(lamps.more, 1)
        XCTAssertEqual(try scripted("search", "reef").songs, [])
        XCTAssertEqual(try scripted("search", "tide", with: "songs = [];").songs, [])
        XCTAssertNil(try scripted("song", "A3").songs?.first?.seconds)
    }

    func testTheScriptSaysWhatIsOnAndAsksAClosedMusicNothing() throws {
        let now = try scripted("now")
        XCTAssertEqual([now.state, now.name, now.artist], ["playing", "Tide", "The Lamps"])
        XCTAssertEqual(now.position, 12.5)
        let unnamed = try scripted("now", with: "current = null;")
        XCTAssertEqual(unnamed.state, "playing")
        XCTAssertNil(unnamed.name)
        let closed = try scripted("now", with: "open = false; state = undefined;")
        XCTAssertEqual(closed.running, false)
        XCTAssertNil(closed.state)
    }

    func testTheScriptListsWhatPlaysSound() throws {
        let answer = try scripted("speakers")
        let rows = try XCTUnwrap(answer.speakers)
        XCTAssertEqual(rows.map(\.name), ["This Mac", "Screen", "Attic"])
        XCTAssertEqual(rows.map(\.audio), [true, false, true])
        XCTAssertEqual(rows.map(\.selected), [true, false, false])
        XCTAssertEqual(rows.map(\.active), [false, false, true])
        XCTAssertEqual(rows.map(\.available), [true, true, false])
        XCTAssertEqual(answer.airplay, true)
        XCTAssertEqual(answer.state, "playing")
        XCTAssertEqual(try scripted("speakers", with: "rooms = [];").speakers, [])
    }

    /// Only a collection with nothing in it is empty: every other refusal is said.
    func testARefusalIsNotAnEmptyLibrary() throws {
        for operation in ["playlists", "recent", "speakers", "playlist", "song", "search"] {
            let answer = try scripted(operation, "A1", refusing: ScriptedMusic.notAllowed)
            XCTAssertEqual(answer.number, ScriptedMusic.notAllowed, operation)
        }
        // No current track is -1728; any other number is Music not answering, and not nothing queued.
        for number in [ScriptedMusic.notAllowed, -1712] {
            XCTAssertEqual(try scripted("now", with: "state = 'stopped'; current = null;", refusing: number).number, number)
        }
    }

    /// The acting script is run by no suite: what it must hold is read off its text.
    func testTheActingScriptLeavesAClosedMusicClosedAndTurnsTheMacOff() throws {
        let acts = ScriptedMusic.acts
        let guarded = try XCTUnwrap(acts.range(of: #"if not (application "Music" is running) then return "closed""#))
        let first = try XCTUnwrap(acts.range(of: #"tell application "Music""#))
        XCTAssertLessThan(guarded.lowerBound, first.lowerBound)
        XCTAssertTrue(acts.contains("if not keepsComputer then set selected of (every AirPlay device whose kind is computer) to false"))
        XCTAssertTrue(acts.contains(#"if theAct is in {"pause", "next", "previous"} then"#))
        for (act, words) in [("play", "play"), ("pause", "pause"), ("next", "next track"), ("previous", "previous track")] {
            XCTAssertTrue(acts.contains("if theAct is \"\(act)\" then\n      tell application \"Music\" to \(words)\n"), act)
        }
        XCTAssertTrue(acts.contains("whose persistent ID is theWord) with once"))
        // Let go of by way of the Mac, and then chosen.
        let away = try XCTUnwrap(acts.range(of: #"if theAct is "rechoose" then set current AirPlay devices to {first AirPlay device whose kind is computer}"#))
        let chosen = try XCTUnwrap(acts.range(of: "set current AirPlay devices to theTargets"))
        XCTAssertLessThan(away.lowerBound, chosen.lowerBound)
    }

    /// The tool service has answered for a cancelled call: nothing more is asked of Music for it.
    func testACancelledCallActsOnNothing() async {
        let script = Script(song, "ok\n")
        let inner = script.service
        let service = ScriptedMusic { command, environment, bound in
            let ran = await inner.run(command, environment, bound)
            withUnsafeCurrentTask { $0?.cancel() }
            return ran
        }
        let reply = await Task { await MacMusicTool(service: service).run(["play", "song", tune]) }.value
        XCTAssertEqual(reply, PhoneTool.late)
        XCTAssertEqual(script.acts, [])
        let before = Script("ok\n")
        let early = await Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await before.service.transport(.next); return false } catch { return error is CancellationError }
        }.value
        XCTAssertTrue(early)
        XCTAssertEqual(before.ran, [])
    }
}
