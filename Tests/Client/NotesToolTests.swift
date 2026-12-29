import Foundation
import JavaScriptCore
import TopoTools
import XCTest

@testable import Topo

/// The notes as the test fills them, remembering what was asked.
private final class Notes: NoteStore, @unchecked Sendable {
    private let lock = NSLock()
    var held: [NoteText] = []
    var shelves: [NoteFolder] = []
    private var _asked: [String] = []

    var asked: [String] { lock.withLock { _asked } }
    private func note(_ line: String) { lock.withLock { _asked.append(line) } }

    func folders() async throws -> [NoteFolder] {
        note("folders")
        return shelves
    }

    func notes(folder: String?, limit: Int) async throws -> NoteListing {
        note("notes \(folder ?? "-") \(limit)")
        let found = held.map(\.entry).filter { folder == nil || $0.folder == folder }
        return NoteListing(notes: Array(found.prefix(limit)), more: max(0, found.count - limit))
    }

    func search(_ text: String, limit: Int) async throws -> NoteListing {
        note("search \(text) \(limit)")
        let found = held.filter { $0.text.contains(text) || $0.entry.name.contains(text) }.map(\.entry)
        return NoteListing(notes: Array(found.prefix(limit)), more: max(0, found.count - limit))
    }

    func note(id: String, characters: Int) async throws -> NoteText? {
        note("note \(id) \(characters)")
        return held.first { $0.entry.id == id }
    }
}

/// What the script was run with, and what the test has it answer.
private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var _environments: [[String: String]] = []
    private let status: Int32
    private let output: String

    init(status: Int32 = 0, _ output: String) {
        self.status = status
        self.output = output
    }

    var environments: [[String: String]] { lock.withLock { _environments } }
    var store: ScriptedNotes {
        ScriptedNotes { [self] environment in
            lock.withLock { _environments.append(environment) }
            return (status, output)
        }
    }
}

private let pacific = TimeZone(secondsFromGMT: -8 * 3600)!
private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

private let shopping = NoteText(
    entry: NoteEntry(id: "x-coredata://A/ICNote/p1", name: "Shopping", folder: "Notes", modified: at("2026-12-12T12:15:00-08:00")),
    created: at("2026-12-01T09:00:00-08:00"), text: "milk\neggs")
private let plan = NoteText(
    entry: NoteEntry(id: "x-coredata://A/ICNote/p2", name: "Trip\nplan", folder: "Work", modified: at("2026-12-10T08:00:00-08:00")),
    created: nil, text: "book the train")

final class NotesToolTests: XCTestCase {
    private func tool(_ store: any NoteStore) -> NotesTool { NotesTool(store: store, zone: pacific) }

    // MARK: Parsing

    func testTheCallsTheToolTakes() throws {
        let tool = tool(Notes())
        XCTAssertEqual(try tool.parse([]), .list(folder: nil, limit: NotesTool.listed))
        XCTAssertEqual(try tool.parse(["--folder", "Work", "--limit", "5"]), .list(folder: "Work", limit: 5))
        XCTAssertEqual(try tool.parse(["search", "milk"]), .search("milk", limit: NotesTool.listed))
        XCTAssertEqual(try tool.parse(["search", "milk", "--limit", "3"]), .search("milk", limit: 3))
        XCTAssertEqual(try tool.parse(["show", "x-coredata://A/ICNote/p1"]), .show(id: "x-coredata://A/ICNote/p1"))
        XCTAssertEqual(try tool.parse(["folders"]), .folders)
    }

    func testWhatTheToolDoesNotTakeIsAUsageErrorAndNothingWrites() async {
        let notes = Notes()
        let tool = tool(notes)
        for arguments in [
            ["search"], ["search", " "], ["search", "milk", "--folder", "Work"], ["show"], ["show", "a", "b"],
            ["show", "a", "--limit", "3"], ["folders", "--folder", "Work"], ["--limit", "0"], ["--limit", "201"], ["--limit", "all"],
            // The tool reads: there is no form that makes, changes or deletes a note.
            ["add", "Shopping", "milk"], ["new", "Shopping"], ["delete", "x-coredata://A/ICNote/p1"],
            ["edit", "x-coredata://A/ICNote/p1", "eggs"], ["append", "x-coredata://A/ICNote/p1", "eggs"],
        ] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, arguments.joined(separator: " "))
        }
        XCTAssertEqual(notes.asked, [])
    }

    // MARK: Answers

    func testAListingIsALineEachWithTheIdFirst() async {
        let notes = Notes()
        notes.held = [shopping, plan]
        let tool = tool(notes)
        let all = await tool.run([])
        XCTAssertEqual(all.text, """
        x-coredata://A/ICNote/p1 | Shopping | Notes | 2026-12-12T12:15:00-08:00
        x-coredata://A/ICNote/p2 | Trip plan | Work | 2026-12-10T08:00:00-08:00

        """)
        let one = await tool.run(["--limit", "1"])
        XCTAssertEqual(one.text, """
        x-coredata://A/ICNote/p1 | Shopping | Notes | 2026-12-12T12:15:00-08:00
        and 1 more; ask with a larger --limit, a --folder, or a search

        """)
        let work = await tool.run(["--folder", "Work"])
        XCTAssertEqual(work.text, "x-coredata://A/ICNote/p2 | Trip plan | Work | 2026-12-10T08:00:00-08:00\n")
        let none = await tool.run(["--folder", "Recipes"])
        XCTAssertEqual(none.text, "no notes in a folder named Recipes\n")
        XCTAssertEqual(notes.asked, ["notes - 50", "notes - 1", "notes Work 50", "notes Recipes 50"])
    }

    func testASearchFindsByTitleOrText() async {
        let notes = Notes()
        notes.held = [shopping, plan]
        let tool = tool(notes)
        let found = await tool.run(["search", "train"])
        XCTAssertEqual(found.text, "x-coredata://A/ICNote/p2 | Trip plan | Work | 2026-12-10T08:00:00-08:00\n")
        let none = await tool.run(["search", "passport"])
        XCTAssertEqual(none.text, "no note Topo can read holds passport\n")
        // A note it could not look into is said, so nothing found is not taken for nothing there.
        let locked = await self.tool(Script(#"{"notes":[],"more":0,"shut":2}"#).store).run(["search", "passport"])
        XCTAssertEqual(locked.text, "no note Topo can read holds passport\nlocked notes searched by title alone: 2\n")
    }

    func testANoteIsItsHeadThenItsText() async {
        let notes = Notes()
        var long = plan
        long.cut = true
        var locked = shopping
        locked.entry.id = "locked"
        locked.locked = true
        locked.text = ""
        notes.held = [shopping, long, locked]
        let tool = tool(notes)
        let shown = await tool.run(["show", shopping.entry.id])
        XCTAssertEqual(shown.text, """
        title: Shopping
        folder: Notes
        created: 2026-12-01T09:00:00-08:00
        changed: 2026-12-12T12:15:00-08:00

        milk
        eggs

        """)
        let cut = await tool.run(["show", plan.entry.id])
        XCTAssertEqual(cut.text, """
        title: Trip plan
        folder: Work
        changed: 2026-12-10T08:00:00-08:00

        book the train

        (the note goes on: only its first 12000 characters are here)

        """)
        let closed = await tool.run(["show", "locked"])
        XCTAssertEqual(closed.text, """
        title: Shopping
        folder: Notes
        created: 2026-12-01T09:00:00-08:00
        changed: 2026-12-12T12:15:00-08:00
        locked with a password: Notes gives out no text for it

        """)
        let missing = await tool.run(["show", "gone"])
        XCTAssertEqual(missing.status, ToolReply.failed)
        XCTAssertEqual(missing.text, "topo: no note with the id gone\n")
        XCTAssertEqual(notes.asked.first, "note x-coredata://A/ICNote/p1 \(NotesTool.characters)")
    }

    func testFoldersSayTheirAccount() async {
        let notes = Notes()
        notes.shelves = [NoteFolder(name: "Notes", account: "iCloud"), NoteFolder(name: "Work", account: nil)]
        let reply = await tool(notes).run(["folders"])
        XCTAssertEqual(reply.text, "Notes | iCloud\nWork\n")
    }

    // MARK: The script's answers

    func testTheScriptIsHandedTheCallAsArgumentsAndNeverAsText() async throws {
        let script = Script(#"{"notes":[{"id":"x-coredata://A/ICNote/p1","name":"Shopping","folder":"Notes","modified":"2026-12-12T20:15:00.000Z"}],"more":3}"#)
        let listing = try await script.store.search("milk'; rm -rf \"$HOME\"", limit: 7)
        XCTAssertEqual(listing, NoteListing(notes: [shopping.entry], more: 3))
        XCTAssertEqual(script.environments, [[
            "TOPO_NOTES_SCRIPT": ScriptedNotes.script, "TOPO_NOTES_OP": "search", "TOPO_NOTES_ARG": "milk'; rm -rf \"$HOME\"",
            "TOPO_NOTES_LIMIT": "7",
        ]])
        // The command is one fixed line: every word of a call reaches the script through a
        // variable the shell expands inside double quotes, where it is expanded once and not read again.
        XCTAssertEqual(ScriptedNotes.command,
                       #"/usr/bin/osascript -l JavaScript -e "$TOPO_NOTES_SCRIPT" "$TOPO_NOTES_OP" "$TOPO_NOTES_ARG" "$TOPO_NOTES_LIMIT""#)
    }

    func testTheScriptOnlyReads() {
        for word in ["make(", "delete", "duplicate", "move(", ".body", "show(", "doShellScript", "includeStandardAdditions"] {
            XCTAssertFalse(ScriptedNotes.script.contains(word), word)
        }
    }

    /// The script itself, run by JavaScriptCore against a Notes made of plain objects.
    private func scripted(_ operation: String, _ argument: String = "", limit: Int = 50, refusingWholeFolders: Bool = false) throws -> ScriptedNotes.Answer {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        function list(rows) {
          var each = rows.map(function (r) { return {plaintext: function () {
            if (r.locked) throw new Error("locked");
            return r.text;
          }}; });
          each.id = function () { return rows.map(function (r) { return r.id; }); };
          each.name = function () { return rows.map(function (r) { return r.name; }); };
          each.modificationDate = function () { return rows.map(function (r) { return new Date(r.at); }); };
          each.passwordProtected = function () { return rows.map(function (r) { return !!r.locked; }); };
          each.plaintext = function () {
            if (\(refusingWholeFolders)) throw new Error("not all of them");
            return rows.map(function (r) { return r.text; });
          };
          return each;
        }
        function folder(name, rows) { return {name: function () { return name; }, notes: list(rows), rows: rows}; }
        // A note by its id, refused as Notes refuses one that is not there: when it is asked for something.
        function byId(id) {
          function ask(answer) {
            return function () {
              for (var s = 0; s < shelves.length; s++) for (var r = 0; r < shelves[s].rows.length; r++) {
                if (shelves[s].rows[r].id === id) return answer(shelves[s].rows[r], shelves[s]);
              }
              var missing = new Error("Can't get object.");
              missing.errorNumber = -1728;
              throw missing;
            };
          }
          return {
            name: ask(function (r) { return r.name; }), plaintext: ask(function (r) { return r.text; }),
            passwordProtected: ask(function (r) { return !!r.locked; }), container: ask(function (r, shelf) { return shelf; }),
            modificationDate: ask(function (r) { return new Date(r.at); }), creationDate: ask(function (r) { return new Date(0); })
          };
        }
        var shelves = [
          folder("Notes", [{id: "old", name: "Shopping", text: "milk", at: 1000}, {id: "shut", name: "Diary", text: "passport", at: 2000, locked: true}]),
          folder("Work", [{id: "new", name: "Plan", text: "Milk train", at: 3000}]),
          folder("Recently Deleted", [{id: "gone", name: "Old milk", text: "milk", at: 4000}])
        ];
        function Application() {
          var folders = function () { return shelves; };
          // A function's own name is read-only to assignment.
          Object.defineProperty(folders, "name", {value: function () { return shelves.map(function (s) { return s.name(); }); }});
          return {folders: folders, notes: {byId: byId}, accounts: function () { return [{name: function () { return "iCloud"; }, folders: folders}]; }};
        }
        """)
        context.evaluateScript(ScriptedNotes.script)
        let printed = context.objectForKeyedSubscript("run").call(withArguments: [[operation, argument, String(limit)]])
        XCTAssertNil(context.exception, "\(context.exception!)")
        return try JSONDecoder().decode(ScriptedNotes.Answer.self, from: Data(XCTUnwrap(printed?.toString()).utf8))
    }

    func testTheScriptLeavesOutWhatWasDeleted() throws {
        XCTAssertEqual(try scripted("list").notes?.map(\.id), ["new", "shut", "old"])
        XCTAssertEqual(try scripted("search", "MILK").notes?.map(\.id), ["new", "old"])
        XCTAssertEqual(try scripted("folders").folders?.map(\.name), ["Notes", "Work"])
    }

    func testALockedNoteDoesNotFailTheSearch() throws {
        let answer = try scripted("search", "milk", refusingWholeFolders: true)
        XCTAssertNil(answer.error)
        XCTAssertEqual(answer.shut, 1)
        XCTAssertEqual(answer.notes?.map(\.id), ["new", "old"])
    }

    /// Codex on #922: Notes gives out a locked note's text while the person has it unlocked, and a
    /// search still reads its title alone.
    func testALockedNoteIsSearchedByItsTitleAlone() throws {
        for refusing in [false, true] {
            let inside = try scripted("search", "passport", refusingWholeFolders: refusing)
            XCTAssertEqual(inside.notes?.map(\.id), [])
            XCTAssertEqual(inside.shut, 1)
            XCTAssertEqual(try scripted("search", "diary", refusingWholeFolders: refusing).notes?.map(\.id), ["shut"])
        }
    }

    func testTheScriptShowsOneNote() throws {
        let whole = try XCTUnwrap(scripted("show", "new", limit: 10).note)
        XCTAssertEqual(whole.text, "Milk train")
        XCTAssertEqual(whole.cut, false)
        XCTAssertEqual(whole.folder, "Work")
        XCTAssertEqual(whole.modified, "1970-01-01T00:00:03.000Z")
        let long = try XCTUnwrap(scripted("show", "new", limit: 4).note)
        XCTAssertEqual(long.text, "Milk")
        XCTAssertEqual(long.cut, true)
        let shut = try XCTUnwrap(scripted("show", "shut").note)
        XCTAssertEqual(shut.locked, true)
        XCTAssertEqual(shut.text, "")
        XCTAssertEqual(try scripted("show", "nowhere").number, ScriptedNotes.noSuchObject)
    }

    func testANoteAndFoldersAreReadFromTheScript() async throws {
        let one = Script(#"{"note":{"id":"x-coredata://A/ICNote/p1","name":"Shopping","folder":"Notes","modified":"2026-12-12T20:15:00.000Z","created":"2026-12-01T17:00:00.000Z","locked":false,"text":"milk\neggs","cut":false}}"#)
        let note = try await one.store.note(id: "x-coredata://A/ICNote/p1", characters: 12000)
        XCTAssertEqual(note, shopping)
        XCTAssertEqual(one.environments.first?["TOPO_NOTES_LIMIT"], "12000")
        let shelves = Script(#"{"folders":[{"name":"Notes","account":"iCloud"}]}"#)
        let folders = try await shelves.store.folders()
        XCTAssertEqual(folders, [NoteFolder(name: "Notes", account: "iCloud")])
    }

    func testARefusalOfAutomationSaysWhereItIsAllowed() async {
        let script = Script(#"{"error":"Not authorized to send Apple events to Notes.","number":-1743}"#)
        let reply = await tool(script.store).run([])
        XCTAssertEqual(reply.status, ToolReply.denied)
        XCTAssertTrue(reply.text.contains("Privacy & Security › Automation › Topo Hub › Notes"), reply.text)
    }

    func testANoteThatIsNotThereIsNotAFailureOfNotes() async {
        let script = Script(#"{"error":"Can't get object.","number":-1728}"#)
        let reply = await tool(script.store).run(["show", "gone"])
        XCTAssertEqual(reply.text, "topo: no note with the id gone\n")
        // The same number for a listing is Notes' own refusal, said as one.
        let listing = await tool(script.store).run([])
        XCTAssertEqual(listing.status, ToolReply.failed)
        XCTAssertEqual(listing.text, "topo: Notes refused that: Can't get object.\n")
    }

    func testAScriptEndedAtItsBoundSaysThePromptMayBeUp() async {
        for status: Int32 in [124, 137] {
            let reply = await tool(Script(status: status, "").store).run([])
            XCTAssertEqual(reply.status, ToolReply.timedOut)
            XCTAssertTrue(reply.text.contains("If macOS is asking whether Topo Hub may control Notes"), reply.text)
        }
    }

    /// The shell ends a command whose output passes what it reads with the bound's own status;
    /// that is not the question, which prints nothing.
    func testAnAnswerTooLongToReadIsNotTakenForThePrompt() async {
        let reply = await tool(Script(status: 137, #"{"notes":[{"id":"a","name":"cut he"#).store).run(["--limit", "200"])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertEqual(reply.text, "topo: Notes answered more than can be read at once; ask for fewer with --limit\n")
    }

    func testAScriptThatDidNotRunOrAnsweredNothingReadableFails() async {
        let unrun = await tool(Script(status: 127, "").store).run([])
        XCTAssertEqual(unrun.text, "topo: the script that asks Notes did not run (status 127)\n")
        let garbled = await tool(Script("execution error").store).run([])
        XCTAssertEqual(garbled.status, ToolReply.failed)
        XCTAssertEqual(garbled.text, "topo: Notes answered something unreadable\n")
    }
}
