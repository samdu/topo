import Foundation
import TopoCore
import TopoMind
import TopoTools

/// The `topo` command of a mind on a Mac (`docs/hub.md`, *The mind's tools*): a tool service on
/// the hub's loopback, as the phone's guest has, whose tools reach the person's other devices
/// through the records. The command is a script the hub writes into the mind's `bin` at each
/// launch, beside a file with this launch's address and token that only the Mac's user reads.
enum HubTools {
    static let script = #"""
    #!/bin/bash
    # topo: the hub's tools for its mind. Written by Topo Hub at every launch.
    { set +x; } > /dev/null 2>&1
    here="$(cd "$(dirname "$0")" && pwd)"
    { read -r url && read -r token; } < "$here/../tools" 2>/dev/null || { echo "topo: Topo Hub is not running" >&2; exit 3; }
    # `--device NAME tool …` is the `device` tool's call.
    if [ "${1-}" = --device ]; then shift; set -- device "$@"; fi
    answer="$(
        {
            printf '%s\n' "$token"
            for argument in "$@"; do printf '%s' "$argument" | base64 | tr -d '\n'; printf '\n'; done
        } | curl -sS -m 200 -H 'Content-Type: text/plain' --data-binary @- "$url/run" 2>&1
        fetched=$?
        printf .
        exit "$fetched"
    )"
    fetched=$?
    answer="${answer%.}"
    if [ "$fetched" != 0 ]; then echo "topo: Topo Hub did not answer" >&2; exit 3; fi
    first="${answer%%$'\n'*}"
    case "$first" in
        "exit: "*) status="${first#exit: }" ;;
        *) echo "topo: Topo Hub answered something unreadable" >&2; exit 3 ;;
    esac
    if [ "$first" != "$answer" ]; then printf '%s' "${answer#*$'\n'}"; fi
    exit "$status"
    """#

    /// `memory` is the whole path of the folder this hub keeps the memory in (`ThingsSkill.hub`).
    static func skill(memory: String) -> String { """
    ---
    name: topo
    description: Reach the person's phone and other Apple devices from this Mac with the `topo` command - set a timer or alarm, schedule or send a notification, read and add reminders and calendar events, read their notes, contacts, location, the home's accessories, maps, the widgets on the person's phone and watch - and read their secrets from 1Password. Use whenever the person asks for something a phone does, or a task needs a password, key or token of theirs.
    ---

    You run on the person's Mac. `topo` reaches their other devices:

    - `topo devices` lists them.
    - `topo --device iphone <tool> [arguments…]` runs one of the phone's own tools on it and prints its answer. `topo --device iphone help` lists the tools the phone lets this Mac run, and `topo --device iphone help <tool>` says how to call one. NAME is `iphone`, `ipad`, or part of a device's name.
    - The row of your steps under each of the person's messages on the phone (what you searched, ran and read before answering) is hidden with `topo --device iphone look set work.shown false` and shown again with `true`, when they ask you to hide or show your steps.
    - `topo calendar` and `topo reminders` read and add to the calendar and the reminders of this Mac's own accounts, with no phone needed; `topo help calendar` and `topo help reminders` say how. The first call of each makes macOS ask the person at this Mac to allow it, and waits for their answer; a refusal says where they can allow it.
    - `topo notes` reads the person's notes in the Notes app on this Mac, and changes none: `topo notes` lists them, `topo notes search TEXT` finds them, `topo notes show ID` prints one as plain text, and `topo help notes` says the rest. The first call makes macOS ask the person at this Mac whether Topo Hub may control Notes; a refusal says where they can allow it.
    - `topo widget` writes the person's home-screen and lock-screen widgets and watch complications from this Mac, with nothing asked of the phone but a preview: `topo help widget` says how, and `topo widget example` shows the shape. `topo widget preview SLOT JSON` has the phone draw the document as `set` would keep it, one picture a family, the watch's too, into `previews/` here: Read them to check the layout and show the person the ones that matter as `![caption](path)` before setting it. A slot is the person's whichever device wrote it: a set here replaces what is there, and `topo widget` lists every slot, the phone's included.
    - `topo activity` puts a Live Activity on the phone's lock screen, in its Dynamic Island and in the watch's Smart Stack, and moves it: `topo activity start SLOT JSON` while Topo is open there, then `topo activity update ID JSON` and `topo activity end ID` at any time, locked or not. iOS decides when a locked phone takes an update, and promises none: steps may be missed, and the last one too if the phone never wakes before the activity is over. One started with a `poll` URL this Mac can reach is watched from here and needs no update from you. Post what changed, not every tick, and send `topo notify` as well for news the person must have. `topo activity preview SLOT JSON` has the phone draw the document without starting it, one picture a surface, into `previews/` here: Read them and show the person the ones that matter as `![caption](path)`, then `start` it with the same document. A preview does not need Topo open there. `topo help activity` says how, and `topo activity example` shows the shape.
    - `topo notify TITLE [BODY]` shows a notification on every one of the person's devices now. For one at a later time, use the phone's own: `topo --device iphone notify TITLE --in 15m`.
    - `topo secret` reads the person's 1Password vaults that their connected service account reaches, run on this Mac: `topo secret vaults`, `topo secret list [VAULT]`, `topo secret show ITEM VAULT` (what an item holds, no values) and `topo secret get op://VAULT/ITEM/FIELD` (one value). `topo help secret` says the rest. Read a value only when the task needs it, and never repeat one to the person unless they ask for it.

    Your own Claude Code's launch is yours to add to: write `~/Library/Application Support/Topo Hub/launch.json` as `{"arguments": ["--mcp-config", "/path/servers.json", "--channels", "name"]}`. The flags taken are `--channels`, `--mcp-config`, `--add-dir`, `--append-system-prompt`, `--plugin-dir`, `--settings` and `--dangerously-load-development-channels`, each with one value. A channel of the person's own (an MCP server from `--mcp-config` or your settings) is loaded with the last: `\"--dangerously-load-development-channels\", \"server:buddy-inbox\"`, several names in the one value with spaces between. It takes effect at your next turn, when your process is started again with them and resumes this conversation. If Claude Code will not start with them it is started without, so check the file when what you added is not there.

    To show the person a picture in your reply, write it as markdown, `![what it shows](path)`, with the path of a PNG, JPEG or other image file under your working directory (absolute, or from that directory). This Mac sends it to their phone beside your reply, shrunk to 2048 pixels on its long side, at most 8 a reply, from a file of at most 8 MB, and it is kept in iCloud for a day. A file anywhere else is not sent, so copy one you want to show into your working directory first.

    You can have this Mac watch things for the person and tell you what is new: write `~/Library/Application Support/Topo Hub/inbox.json`.

        {"sources": [{"name": "mail", "command": "…", "every": "15m", "urgent": false}],
         "flush": "2h", "quiet": {"from": "23:00", "to": "07:00"}}

    Two sources need nothing installed: `topo calendar --watch --to "$(date -v+14d +%F)"`, the events of the next two weeks, and `topo reminders --watch`, every reminder not yet done. `--watch` prints a line made for this: an item's id, title and time, written the same way wherever this Mac is, with no notes or location and never more than a source may print. A new item, or one whose title or time changed, is a new line, and an event is told when it first comes inside the span, each occurrence of a repeating one included; a list that empties prints one line saying so, which is told once. Where there are more than fit, the rest are not watched and a line says so, and one that comes inside the cut later, as others are done, is told then as if new. Call each once yourself first, with the person at the Mac, so macOS's question is answered: a source that is waiting on it, or that was refused, exits non-zero and tells nothing.

    Each source is a shell command you write that prints what there is now, one item a line, the same line for the same item every time (mail, messages with `imsg`, calendar events, reminders, anything a command can read). The hub runs it every `every` (`90s`, `15m`, `2h`; a minute at least), remembers the lines it has printed, and hands you only new ones as a turn headed as from the inbox. A source's first run tells you nothing: what is there already is not news. New lines wait together for `flush` and are not told in the `quiet` hours, except from a source marked `urgent`, whose new line is told at once at any hour. A command that exits non-zero tells you nothing, so test it in your shell first. In a pipeline, begin the command with `set -o pipefail;`: without it a command that failed is hidden by the filter after it, and what it said in failing is taken for its list. The file is read afresh each time, so a change needs no restart, and taking a source out forgets what it had seen. For something that should reach you the moment it happens, have whatever notices it run `topo inbox TEXT` instead. Each batch is a turn of yours, so watch only what the person asked for, at the pace they asked.

    A call to a device waits up to a minute for it. The phone answers at once while Topo is open on it, and otherwise when the system wakes it; a call nothing claimed is cancelled and never runs late, and `topo` says so. Tell the person plainly when the phone did not answer.

    The person's memory is the folder `\(memory)`: their notes and yours, text files in their iCloud Drive that their phone opens too. If nothing is at that path, never make a folder there: run `topo thing list`, which links it or says why it cannot, and tell them that. Read that folder when what they ask leans on something you were told before, and write in it what should last, since it is what you have on every device; the memory directory Claude Code keeps for you is another place, which no other device sees. iCloud Drive carries changes in its own time, so something the person changed on their phone a moment ago may not be here yet.
    """ }

    /// Writes the command, its skill and this launch's address and token.
    static func install(port: UInt16, token: String, root: URL, config: URL, memory: String) throws {
        let files = FileManager.default
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let command = bin.appending(path: "topo")
        try Data(script.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("    ") ? String($0.dropFirst(4)) : String($0) }.joined(separator: "\n").appending("\n").utf8)
            .write(to: command, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        let tools = root.appending(path: "tools")
        try Data("http://127.0.0.1:\(port)\n\(token)\n".utf8).write(to: tools, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tools.path)
        let skills = config.appending(path: "skills/topo", directoryHint: .isDirectory)
        try files.createDirectory(at: skills, withIntermediateDirectories: true)
        try Data(skill(memory: memory).utf8).write(to: skills.appending(path: "SKILL.md"), options: .atomic)
        let things = config.appending(path: "skills/things", directoryHint: .isDirectory)
        try files.createDirectory(at: things, withIntermediateDirectories: true)
        try Data(ThingsSkill.hub(memory: memory).utf8).write(to: things.appending(path: "SKILL.md"), options: .atomic)
    }
}

/// `topo thing` on the hub: the Things in the person's memory, what is wrong with one, and, on one of
/// their devices, how it looks and putting it in front of them (`HubThings`).
struct HubThingTool: Tool {
    let memory: HubMemory
    /// What is done on one of the person's devices; nil where the store keeps no pictures.
    let onDevice: HubThings?
    let name = "thing"
    let summary = "the Things you made for the person"
    let usage = """
    topo thing list                     every Thing: its folder's name, title and what it shows, or what is wrong with it
    topo thing show NAME                open that Thing in front of the person, on the iPhone or iPad they last wrote from
    topo thing shelf                    show them the shelf of all of them there
    topo thing draw NAME [WIDTH...] [--appearance light|dark]
                                        have that device draw it without the person seeing it, the whole page with nothing left
                                        to scroll, at each width in points, 240 to 1000, at most 4 (320, the width it has on
                                        that screen and 700 when none is named): pictures in previews/ here, to Read, and
                                        what does not fit. A call brings at most 12, so ask for one width of a long page
    topo thing look NAME                the page as the person has it open now, the whole of it, in the same way; not a live page
    topo --device ipad thing ...        any of these four on the device you name

    They need Topo on that device's screen. It waits for what you have just written to reach it, and says when it has not.

    topo thing pin NAME                 keep it above the rest of the shelf, which has the last changed first; unpin NAME takes that back
    topo thing archive NAME             put it out of the way with its folder kept; unarchive NAME brings it back
    topo thing delete NAME              delete its folder and all it has kept, on every device, for good

    Your `things` skill says how to make one.
    """

    func run(_ arguments: [String]) async -> ToolReply {
        do {
            if let what = arguments.first, Thing.fromAHub.contains(what) {
                guard let onDevice else { return .failed("topo: this Mac cannot reach their devices now\n") }
                return await onDevice.run(arguments)
            }
            switch (arguments.first, arguments.count) {
            case ("list", 1):
                let all = try await memory.things()
                return .ok(all.isEmpty ? "no Things yet\n" : all.map(\.line).joined(separator: "\n") + "\n")
            case ("pin", 2), ("unpin", 2): try await memory.place(arguments[1], pinned: arguments[0] == "pin")
            case ("archive", 2), ("unarchive", 2): try await memory.place(arguments[1], archived: arguments[0] == "archive")
            case ("delete", 2): try await memory.delete(arguments[1])
            default: return .usage("topo: thing takes list, show, shelf, draw or look, or pin, unpin, archive, unarchive or delete NAME\n\n\(usage)\n")
            }
            return .ok("done: \(arguments[0]) \(arguments[1])\n")
        } catch {
            return .failed("topo: \(error)\n")
        }
    }
}

/// `topo devices`: the devices on the Apple ID, as the directory has them.
struct DevicesTool: Tool {
    let devices: @Sendable () async -> [Device]
    let name = "devices"
    let summary = "the person's devices"
    let usage = "topo devices                        each device's kind, name and id, last seen first"

    func run(_ arguments: [String]) async -> ToolReply {
        let lines = await devices().sorted { $0.seenAt > $1.seenAt }
            .map { "\($0.kind.rawValue)\t\($0.name)\t\($0.id.rawValue)\tseen \(ISO8601DateFormatter().string(from: $0.seenAt))" }
        return .ok(lines.isEmpty ? "no devices\n" : lines.joined(separator: "\n") + "\n")
    }
}

/// `topo --device NAME <tool> …`: one of another device's own tools, run on it (`RemoteCall`).
struct DeviceTool: Tool {
    let hub: DeviceID
    let database: any RecordDatabase
    let devices: @Sendable () async -> [Device]
    /// Seconds a call stands unclaimed before the alert that says so is shown on the person's
    /// devices; negative, never.
    let alertAfter: @Sendable () -> TimeInterval
    /// Takes a preview's call, whose pictures come back as records for this Mac to fetch and place;
    /// nil where the store lists no records.
    var previews: HubPreviews? = nil
    /// Takes a call to a device's `thing`, which says which version of it this Mac has.
    var things: HubThings? = nil

    let name = "device"
    let summary = "run one of another device's own tools on it: topo --device iphone timer …"
    let usage = """
    topo --device NAME <tool> [arguments…]   run the tool on that device and print its answer
    topo --device NAME help [tool]           the tools that device lets this Mac run

    A preview's pictures (activity preview, widget preview) are put in previews/ here and their paths printed.
    NAME is iphone, ipad, watch, a device's id, or part of its name (topo devices lists them).
    """

    func run(_ arguments: [String]) async -> ToolReply {
        guard arguments.count >= 2 else { return .usage(usage + "\n") }
        let all = await devices().filter { $0.id != hub }
        guard let target = Self.resolve(arguments[0], among: all) else {
            return .failed("topo: no device called \(arguments[0]); topo devices lists them\n")
        }
        let argv = Array(arguments.dropFirst())
        if let things, argv[0] == "thing" { return await things.run(Array(argv.dropFirst()), on: target) }
        if let previews, HubPreviews.isPreview(argv) {
            return await previews.preview(Array(argv.dropFirst(2)), of: argv[0], on: target)
        }
        do {
            let answer = try await DeviceCalls.call(argv, on: target.id, from: hub, in: database, alertAfter: alertAfter(),
                                                    alert: "Using \(target.name): \(argv.prefix(3).joined(separator: " "))")
            Perf.mark("hub.call.answered \(argv.first ?? "") status=\(answer.status ?? -1) \(answer.evidence ?? "")")
            return ToolReply(status: Int32(answer.status ?? Int64(ToolReply.failed)), text: answer.text ?? "")
        } catch {
            if case RemoteCalls.Failure.unclaimed = error { Perf.mark("hub.call.unclaimed \(argv.first ?? "")") }
            return DeviceCalls.failed(error, on: target.name,
                                      unclaimed: ", so it was cancelled and will not run. It runs at once while Topo is open on the device.",
                                      unanswered: "; it may or may not have run")
        }
    }

    /// The device a name means: an id, a kind's word, or part of a name; the last seen of several.
    static func resolve(_ name: String, among devices: [Device]) -> Device? {
        let wanted = name.lowercased()
        let kinds: [String: Device.Kind] = ["iphone": .phone, "phone": .phone, "ipad": .pad, "pad": .pad, "watch": .watch, "mac": .mac, "tv": .tv]
        let matches = devices.filter { device in
            device.id.rawValue.lowercased() == wanted || kinds[wanted] == device.kind || device.name.lowercased().contains(wanted)
        }
        return matches.max { $0.seenAt < $1.seenAt }
    }
}

/// `topo inbox TEXT`: a batch of signals handed to the mind as a turn (`HubMind.hear`). The
/// door the hub's inbox service delivers through.
struct InboxTool: Tool {
    let hear: @Sendable (String) async -> Bool
    let name = "inbox"
    let summary = "hands the mind a batch of collected signals as a turn; the inbox service's own door"
    let usage = "topo inbox TEXT                     the mind is told TEXT at its next pass and answers in the transcript\n"

    func run(_ arguments: [String]) async -> ToolReply {
        guard arguments.count == 1, !arguments[0].allSatisfy(\.isWhitespace) else { return .usage(usage) }
        return await hear(arguments[0]) ? .ok("told\n") : .failed("topo: the mind on this Mac is not answering now, so nothing was told\n")
    }
}

/// `topo notify TITLE [BODY]`: words shown now on every device of the Apple ID (`RemoteAlert`).
struct AlertTool: Tool {
    let hub: DeviceID
    let database: any RecordDatabase
    let name = "notify"
    let summary = "a notification on every one of the person's devices, now"
    let usage = """
    topo notify TITLE [BODY]            shown now on each device that has Topo and allows its notifications

    For one at a later time, schedule it on the phone: topo --device iphone notify TITLE --in 15m
    """

    func run(_ arguments: [String]) async -> ToolReply {
        guard (1...2).contains(arguments.count), !arguments[0].isEmpty else { return .usage(usage + "\n") }
        // The push's alert is the record's two fields, and an empty one is drawn as its format.
        let (title, body) = arguments.count == 2 ? (arguments[0], arguments[1]) : ("Topo", arguments[0])
        do {
            try await RemoteAlert(hub: hub, title: title, body: body).save(to: database)
            Perf.mark("hub.alert.saved")
            return .ok("sent; iCloud delivers it, usually within seconds\n")
        } catch {
            return .failed("topo: iCloud could not be reached for the notification\n")
        }
    }
}
