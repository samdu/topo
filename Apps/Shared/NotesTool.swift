// The hub's: Apple gives an app no framework for Notes, so the phone has no such tool. The Notes
// app on a Mac can be asked by script, and the hub asks it that way. The watch and the television
// compile this folder too and link no tool service.
#if canImport(TopoTools)
import Foundation
import TopoTools

struct NoteFolder: Sendable, Equatable {
    var name: String
    var account: String?
}

/// A note as a listing has it: no text.
struct NoteEntry: Sendable, Equatable {
    var id: String
    var name: String
    var folder: String?
    var modified: Date?
}

struct NoteListing: Sendable, Equatable {
    var notes: [NoteEntry]
    /// How many more there were than were asked for.
    var more: Int = 0
    /// How many locked notes a search could read only the title of.
    var locked: Int = 0
}

/// One note with its text, as plain text.
struct NoteText: Sendable, Equatable {
    var entry: NoteEntry
    var created: Date?
    /// Locked with a password: Notes hands out no text for it.
    var locked = false
    var text: String
    /// The text ran past what one answer carries, and stops there.
    var cut = false
}

/// The person's notes, read only: the Notes app on the Mac, a fake in the suites.
protocol NoteStore: Sendable {
    func folders() async throws -> [NoteFolder]
    /// Newest change first, in the folder of that name where one is given.
    func notes(folder: String?, limit: Int) async throws -> NoteListing
    /// The notes whose title or text holds `text`, newest change first.
    func search(_ text: String, limit: Int) async throws -> NoteListing
    /// The note with that id, or nil when there is none.
    func note(id: String, characters: Int) async throws -> NoteText?
}

/// `topo notes`: read the person's notes. Nothing is written, changed or deleted.
struct NotesTool: Tool {
    let store: any NoteStore
    var zone: TimeZone = .current

    /// What a listing carries unless `--limit` says, and the most it may.
    static let listed = 50
    static let listedMost = 200
    /// The most of one note's text an answer carries.
    static let characters = 12000

    let name = "notes"
    let summary = "read the person's notes in the Notes app on this Mac (read only)"
    let usage = """
    topo notes [--folder NAME] [--limit N]    the notes, newest change first: id, title, folder, when it last changed
    topo notes search TEXT [--limit N]        the notes whose title or text holds TEXT
    topo notes show ID                        one note: its title, folder, dates, and its text as plain text
    topo notes folders                        the folders, each with the account it is in

    The first call makes macOS ask the person at this Mac whether Topo Hub may control Notes, and waits for
    the answer. Asking opens the Notes app if it is not open. A note locked with a password has no text here.
    """

    enum Call: Equatable {
        case list(folder: String?, limit: Int)
        case search(String, limit: Int)
        case show(id: String)
        case folders
    }

    func run(_ arguments: [String]) async -> ToolReply {
        await PhoneTool.run({ (_: Call) -> (any Authorizer)? in nil }, broker: PermissionBroker(mac: true), usage: usage,
                            parse: { try parse(arguments) }) { call in
            switch call {
            case let .list(folder, limit):
                let listing = try await store.notes(folder: folder, limit: limit)
                return .ok(PhoneTool.lines(lines(listing), none: folder.map { "no notes in a folder named \($0)" } ?? "there are no notes"))
            case let .search(text, limit):
                let listing = try await store.search(text, limit: limit)
                var reply = PhoneTool.lines(lines(listing), none: "no note Topo can read holds \(text)")
                if listing.locked > 0 { reply += "locked notes searched by title alone: \(listing.locked)\n" }
                return .ok(reply)
            case let .show(id):
                guard let note = try await store.note(id: id, characters: Self.characters) else {
                    throw ToolFailure("no note with the id \(id)")
                }
                var head = ["title: \(note.entry.name)"]
                if let folder = note.entry.folder { head.append("folder: \(folder)") }
                if let created = note.created { head.append("created: \(ToolDates.write(created, in: zone))") }
                if let modified = note.entry.modified { head.append("changed: \(ToolDates.write(modified, in: zone))") }
                head = head.map(PhoneTool.flat)
                if note.locked { return .ok((head + ["locked with a password: Notes gives out no text for it"]).joined(separator: "\n") + "\n") }
                var text = head.joined(separator: "\n") + "\n\n" + note.text
                if !text.hasSuffix("\n") { text += "\n" }
                if note.cut { text += "\n(the note goes on: only its first \(Self.characters) characters are here)\n" }
                return .ok(text)
            case .folders:
                let lines = try await store.folders().map { PhoneTool.line([$0.name, $0.account]) }
                return .ok(PhoneTool.lines(lines, none: "Notes has no folders"))
            }
        }
    }

    private func lines(_ listing: NoteListing) -> [String] {
        var lines = listing.notes.map {
            PhoneTool.line([$0.id, $0.name, $0.folder, $0.modified.map { ToolDates.write($0, in: zone) }])
        }
        if !lines.isEmpty, listing.more > 0 { lines.append("and \(listing.more) more; ask with a larger --limit, a --folder, or a search") }
        return lines
    }

    func parse(_ arguments: [String]) throws -> Call {
        let parsed = try Arguments(arguments, options: ["folder", "limit"])
        let words = parsed.words
        var limit = Self.listed
        if let given = parsed.options["limit"] {
            guard let count = Int(given), (1...Self.listedMost).contains(count) else {
                throw ToolFailure("--limit \(given) is not a number from 1 to \(Self.listedMost)", status: ToolReply.usage)
            }
            limit = count
        }
        switch (words.first, words.count) {
        case (nil, 0):
            return .list(folder: parsed.options["folder"], limit: limit)
        case ("search", 2) where !words[1].trimmingCharacters(in: .whitespaces).isEmpty:
            try parsed.only(["limit"], for: "search")
            return .search(words[1], limit: limit)
        case ("show", 2):
            try parsed.only([], for: "show")
            return .show(id: words[1])
        case ("folders", 1):
            try parsed.only([], for: "folders")
            return .folders
        default:
            throw Misuse("notes takes nothing, search, show or folders")
        }
    }
}

/// The Notes app, asked by a script of JavaScript for Automation that `osascript` runs: Notes has
/// no other door. `run` is handed the environment the command reads its words from and answers
/// the command's status and what it printed; the hub's is its bounded shell (`InboxService.shell`),
/// so a script waiting on macOS's question, or on a Notes that does not answer, ends at the bound.
///
/// The script's text is fixed and nothing of a call is written into it or into the command: the
/// operation, the folder, the search text and the id are the script's arguments, each one whole
/// environment variable the shell expands inside double quotes. The script only reads.
struct ScriptedNotes: NoteStore {
    let run: @Sendable (_ environment: [String: String]) async -> (status: Int32, output: String)

    /// The longest the script may run, in seconds: the first call waits here on macOS's question.
    static let bound: TimeInterval = 60

    static let command =
        #"/usr/bin/osascript -l JavaScript -e "$TOPO_NOTES_SCRIPT" "$TOPO_NOTES_OP" "$TOPO_NOTES_ARG" "$TOPO_NOTES_LIMIT""#

    /// Reads by whole properties of a folder's notes at a time (one Apple event each) rather than
    /// note by note, and answers one line of JSON. An error is answered as JSON too, with Apple's
    /// number for it, since the command's standard error goes nowhere.
    static let script = #"""
    function run(argv) {
      var op = argv[0], arg = argv[1] || "", limit = parseInt(argv[2] || "50", 10);
      function iso(d) { try { return d.toISOString(); } catch (e) { return null; } }
      // Cut to n characters and never through the middle of one: half a pair is not JSON a reader takes.
      function cut(s, n) {
        var t = s.slice(0, n), last = t.charCodeAt(t.length - 1);
        return last >= 0xD800 && last <= 0xDBFF ? t.slice(0, -1) : t;
      }
      // The text of each of a folder's notes, a locked one's always none: Notes gives it out while
      // the person has it unlocked. Where Notes refuses the folder's as one (a locked note among
      // them), each is asked for alone.
      function texts(notes, locked) {
        try {
          return notes.plaintext().map(function (text, i) { return locked[i] ? "" : text; });
        } catch (e) { if (e.errorNumber === -1743) throw e; }
        var out = [];
        for (var i = 0; i < locked.length; i++) out.push(locked[i] ? "" : notes[i].plaintext());
        return out;
      }
      // Notes' own trash, which its dictionary marks in no way but its name.
      var trash = "Recently Deleted";
      try {
        var app = Application("Notes");
        if (op === "folders") {
          var out = [];
          var accounts = app.accounts();
          for (var a = 0; a < accounts.length; a++) {
            var account = accounts[a].name();
            var names = accounts[a].folders.name();
            for (var i = 0; i < names.length; i++) if (names[i] !== trash) out.push({name: names[i], account: account});
          }
          return JSON.stringify({folders: out});
        }
        if (op === "list" || op === "search") {
          var found = [], shut = 0;
          var needle = arg.toLowerCase();
          var folders = app.folders();
          for (var f = 0; f < folders.length; f++) {
            var folder = folders[f].name();
            if (folder === trash) continue;
            if (op === "list" && arg !== "" && folder.toLowerCase() !== needle) continue;
            var notes = folders[f].notes;
            var ids = notes.id(), titles = notes.name(), dates = notes.modificationDate();
            var locked = op === "search" ? notes.passwordProtected() : [];
            for (var k = 0; k < locked.length; k++) if (locked[k]) shut++;
            var bodies = op === "search" ? texts(notes, locked) : null;
            for (var n = 0; n < ids.length; n++) {
              if (op === "search" && String(titles[n] || "").toLowerCase().indexOf(needle) < 0
                  && String(bodies[n] || "").toLowerCase().indexOf(needle) < 0) continue;
              found.push({id: ids[n], name: cut(String(titles[n] || ""), 120), folder: folder, modified: iso(dates[n])});
            }
          }
          found.sort(function (x, y) { return (y.modified || "") < (x.modified || "") ? -1 : 1; });
          return JSON.stringify({notes: found.slice(0, limit), more: Math.max(0, found.length - limit), shut: shut});
        }
        if (op === "show") {
          var note = app.notes.byId(arg);
          var locked = note.passwordProtected();
          var text = locked ? "" : String(note.plaintext() || "");
          return JSON.stringify({note: {id: arg, name: String(note.name() || ""), folder: note.container().name(),
            modified: iso(note.modificationDate()), created: iso(note.creationDate()), locked: locked,
            text: cut(text, limit), cut: text.length > limit}});
        }
        return JSON.stringify({error: "no such operation", number: 0});
      } catch (e) {
        return JSON.stringify({error: String(e.message || e), number: e.errorNumber || 0});
      }
    }
    """#

    /// What the script prints.
    struct Answer: Decodable, Equatable {
        struct Folder: Decodable, Equatable {
            var name: String
            var account: String?
        }

        struct Note: Decodable, Equatable {
            var id: String
            var name: String
            var folder: String?
            var modified: String?
            var created: String?
            var locked: Bool?
            var text: String?
            var cut: Bool?
        }

        var error: String?
        var number: Int?
        var folders: [Folder]?
        var notes: [Note]?
        var more: Int?
        var shut: Int?
        var note: Note?
    }

    func folders() async throws -> [NoteFolder] {
        let answer = try await ask("folders", "", limit: 0)
        return (answer.folders ?? []).map { NoteFolder(name: $0.name, account: $0.account) }
    }

    func notes(folder: String?, limit: Int) async throws -> NoteListing {
        let answer = try await ask("list", folder ?? "", limit: limit)
        return NoteListing(notes: (answer.notes ?? []).map(Self.entry), more: answer.more ?? 0)
    }

    func search(_ text: String, limit: Int) async throws -> NoteListing {
        let answer = try await ask("search", text, limit: limit)
        return NoteListing(notes: (answer.notes ?? []).map(Self.entry), more: answer.more ?? 0, locked: answer.shut ?? 0)
    }

    func note(id: String, characters: Int) async throws -> NoteText? {
        let answer: Answer
        do {
            answer = try await ask("show", id, limit: characters)
        } catch let failure as NotesFailure where failure.missing {
            return nil
        }
        guard let note = answer.note else { return nil }
        return NoteText(entry: Self.entry(note), created: note.created.flatMap { ToolDates.read($0)?.date }, locked: note.locked ?? false,
                        text: note.text ?? "", cut: note.cut ?? false)
    }

    private static func entry(_ note: Answer.Note) -> NoteEntry {
        NoteEntry(id: note.id, name: note.name, folder: note.folder, modified: note.modified.flatMap { ToolDates.read($0)?.date })
    }

    /// Apple's numbers for the two errors the tool tells apart: not allowed to send Notes events,
    /// and an object (a note of that id) that is not there.
    static let notAllowed = -1743
    static let noSuchObject = -1728

    private func ask(_ operation: String, _ argument: String, limit: Int) async throws -> Answer {
        let ran = await run([
            "TOPO_NOTES_SCRIPT": Self.script, "TOPO_NOTES_OP": operation, "TOPO_NOTES_ARG": argument,
            "TOPO_NOTES_LIMIT": String(limit),
        ])
        try Task.checkCancellation()
        guard ran.status == 0 else {
            // Ended at the bound: 124 where the script had exited and its output had not, and the
            // kill's own status otherwise.
            if ran.status == 124 || ran.status == 137 {
                // The shell also ends a command whose output passes what it reads, with the same
                // status; a script waiting on the question has printed nothing.
                guard ran.output.isEmpty else {
                    throw ToolFailure("Notes answered more than can be read at once; ask for fewer with --limit")
                }
                throw ToolFailure(
                    "Notes did not answer within \(Int(Self.bound)) s. If macOS is asking whether Topo Hub may control Notes, the person at this Mac has to answer it; ask them, then call again.",
                    status: ToolReply.timedOut)
            }
            throw ToolFailure("the script that asks Notes did not run (status \(ran.status))")
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(ran.output.utf8)) else {
            throw ToolFailure("Notes answered something unreadable")
        }
        if let error = answer.error {
            switch answer.number {
            case Self.notAllowed:
                throw ToolFailure(
                    "Topo Hub is not allowed to control Notes on this Mac. The person can allow it in System Settings, under Privacy & Security › Automation › Topo Hub › Notes; ask them, rather than trying again.",
                    status: ToolReply.denied)
            case Self.noSuchObject where operation == "show":
                throw NotesFailure(missing: true)
            default:
                throw ToolFailure("Notes refused that: \(PhoneTool.flat(error))")
            }
        }
        return answer
    }
}

/// The script's answer that there is no such note, which `note(id:)` turns into nil.
private struct NotesFailure: Error {
    var missing: Bool
}
#endif
