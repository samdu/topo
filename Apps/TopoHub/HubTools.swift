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

    static let skill = """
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
    - `topo widget` writes the person's home-screen and lock-screen widgets and watch complications from this Mac, with nothing asked of the phone: `topo help widget` says how, and `topo widget example` shows the shape. A slot is the person's whichever device wrote it: a set here replaces what is there, and `topo widget` lists every slot, the phone's included.
    - `topo notify TITLE [BODY]` shows a notification on every one of the person's devices now; with `--action ID:TITLE` (up to 4) it is a notice whose buttons show when it is pressed open on the phone (whether the watch shows them is not known yet), and a tap is only noted on the phone for now. For one at a later time, use the phone's own: `topo --device iphone notify TITLE --in 15m`.
    - `topo secret` reads the person's 1Password vaults that their connected service account reaches, run on this Mac: `topo secret vaults`, `topo secret list [VAULT]`, `topo secret show ITEM VAULT` (what an item holds, no values) and `topo secret get op://VAULT/ITEM/FIELD` (one value). `topo help secret` says the rest. Read a value only when the task needs it, and never repeat one to the person unless they ask for it.

    Your own Claude Code's launch is yours to add to: write `~/Library/Application Support/Topo Hub/launch.json` as `{"arguments": ["--mcp-config", "/path/servers.json", "--channels", "name"]}`. The flags taken are `--channels`, `--mcp-config`, `--add-dir`, `--append-system-prompt`, `--plugin-dir`, `--settings` and `--dangerously-load-development-channels`, each with one value. A channel of the person's own (an MCP server from `--mcp-config` or your settings) is loaded with the last: `\"--dangerously-load-development-channels\", \"server:buddy-inbox\"`, several names in the one value with spaces between. It takes effect at your next turn, when your process is started again with them and resumes this conversation. If Claude Code will not start with them it is started without, so check the file when what you added is not there.

    You can have this Mac watch things for the person and tell you what is new: write `~/Library/Application Support/Topo Hub/inbox.json`.

        {"sources": [{"name": "mail", "command": "…", "every": "15m", "urgent": false}],
         "flush": "2h", "quiet": {"from": "23:00", "to": "07:00"}}

    Two sources need nothing installed: `topo calendar --watch --to "$(date -v+14d +%F)"`, the events of the next two weeks, and `topo reminders --watch`, every reminder not yet done. `--watch` prints a line made for this: an item's id, title and time, written the same way wherever this Mac is, with no notes or location and never more than a source may print. A new item, or one whose title or time changed, is a new line, and an event is told when it first comes inside the span, each occurrence of a repeating one included; a list that empties prints one line saying so, which is told once. Where there are more than fit, the rest are not watched and a line says so, and one that comes inside the cut later, as others are done, is told then as if new. Call each once yourself first, with the person at the Mac, so macOS's question is answered: a source that is waiting on it, or that was refused, exits non-zero and tells nothing.

    Each source is a shell command you write that prints what there is now, one item a line, the same line for the same item every time (mail, messages with `imsg`, calendar events, reminders, anything a command can read). The hub runs it every `every` (`90s`, `15m`, `2h`; a minute at least), remembers the lines it has printed, and hands you only new ones as a turn headed as from the inbox. A source's first run tells you nothing: what is there already is not news. New lines wait together for `flush` and are not told in the `quiet` hours, except from a source marked `urgent`, whose new line is told at once at any hour. A command that exits non-zero tells you nothing, so test it in your shell first. In a pipeline, begin the command with `set -o pipefail;`: without it a command that failed is hidden by the filter after it, and what it said in failing is taken for its list. The file is read afresh each time, so a change needs no restart, and taking a source out forgets what it had seen. For something that should reach you the moment it happens, have whatever notices it run `topo inbox TEXT` instead. Each batch is a turn of yours, so watch only what the person asked for, at the pace they asked.

    A call to a device waits up to a minute for it. The phone answers at once while Topo is open on it, and otherwise when the system wakes it; a call nothing claimed is cancelled and never runs late, and `topo` says so. Tell the person plainly when the phone did not answer.
    """

    /// Writes the command, its skill and this launch's address and token.
    static func install(port: UInt16, token: String, root: URL, config: URL) throws {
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
        try Data(skill.utf8).write(to: skills.appending(path: "SKILL.md"), options: .atomic)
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

    let name = "device"
    let summary = "run one of another device's own tools on it: topo --device iphone timer …"
    let usage = """
    topo --device NAME <tool> [arguments…]   run the tool on that device and print its answer
    topo --device NAME help [tool]           the tools that device lets this Mac run

    NAME is iphone, ipad, watch, a device's id, or part of its name (topo devices lists them).
    """

    func run(_ arguments: [String]) async -> ToolReply {
        guard arguments.count >= 2 else { return .usage(usage + "\n") }
        let all = await devices().filter { $0.id != hub }
        guard let target = Self.resolve(arguments[0], among: all) else {
            return .failed("topo: no device called \(arguments[0]); topo devices lists them\n")
        }
        let argv = Array(arguments.dropFirst())
        let after = alertAfter()
        do {
            let answer = try await RemoteCalls.call(argv, on: target.id, from: hub, in: database, wakeAfter: max(after, 0)) { call in
                guard after >= 0 else { return }
                try? await RemoteAlert(hub: hub, title: "Topo", body: "Using \(target.name): \(argv.prefix(3).joined(separator: " "))")
                    .save(to: database)
            }
            Perf.mark("hub.call.answered \(argv.first ?? "") status=\(answer.status ?? -1) \(answer.evidence ?? "")")
            return ToolReply(status: Int32(answer.status ?? Int64(ToolReply.failed)), text: answer.text ?? "")
        } catch RemoteCalls.Failure.busy {
            return .failed("topo: \(target.name) is still on the call before this one; try again in a moment\n")
        } catch RemoteCalls.Failure.unclaimed {
            Perf.mark("hub.call.unclaimed \(argv.first ?? "")")
            return ToolReply(status: ToolReply.unreachable, text:
                "topo: \(target.name) did not pick the call up within 45 s, so it was cancelled and will not run. It runs at once while Topo is open on the device.\n")
        } catch RemoteCalls.Failure.unanswered {
            return ToolReply(status: ToolReply.timedOut, text: "topo: \(target.name) took the call and did not answer; it may or may not have run\n")
        } catch {
            return .failed("topo: iCloud could not be reached for the call\n")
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

/// `topo notify TITLE [BODY]`: words shown now on every device of the Apple ID (`RemoteAlert`),
/// or, with buttons, a notice (`Notice`, `HubNotify`).
struct AlertTool: Tool {
    let hub: DeviceID
    let database: any RecordDatabase
    var now: @Sendable () -> Date = { Date() }
    let name = "notify"
    let summary = "a notification on every one of the person's devices, now, with buttons if asked"
    let usage = """
    topo notify TITLE [BODY]            shown now on each device that has Topo and allows its notifications
    topo notify TITLE BODY [--detail TEXT] --action ID:TITLE... [--unlock]
                                        a notice with buttons, up to 4, shown when pressed open on the phone

    For one at a later time, schedule it on the phone: topo --device iphone notify TITLE --in 15m
    A notice's TITLE and BODY are up to 100 characters (and 400 bytes) each, --detail up to 2,000 and kept on the
    record, not shown yet; a button's ID is 1 to 16 lowercase letters and digits and its TITLE up
    to 20 characters, the four within 100 bytes. --unlock makes every button ask for the phone to be unlocked. A tap on a
    button answers nothing and runs nothing yet: the phone keeps a line saying it was pressed.
    """

    func run(_ arguments: [String]) async -> ToolReply {
        let send: HubNotify.Send
        do {
            send = try HubNotify.parse(arguments, hub: hub, at: now())
        } catch let misuse as Misuse {
            return .usage("topo: \(misuse.text)\n" + usage + "\n")
        } catch let failure as ToolFailure {
            return ToolReply(status: failure.status, text: "topo: \(failure.text)\n")
        } catch {
            return .usage(usage + "\n")
        }
        do {
            switch send {
            case let .alert(title, body):
                try await RemoteAlert(hub: hub, title: title, body: body).save(to: database)
                Perf.mark("hub.alert.saved")
                return .ok("sent; iCloud delivers it, usually within seconds\n")
            case let .notice(notice):
                try await notice.save(to: database)
                Perf.mark("hub.notice.saved")
                let ids = (NoticeButtons.items(notice.ids) ?? []).joined(separator: ", ")
                return .ok("sent: \(notice.notice) | buttons \(ids); iCloud delivers it, usually within seconds\n")
            }
        } catch RecordDatabaseError.unavailable {
            // The save may have landed: a second send would be a second notice.
            return .failed("topo: iCloud did not answer in time, so the notification may or may not have been sent; sending it again may show it twice\n")
        } catch RecordDatabaseError.rejected {
            return .failed("topo: iCloud refused the notification (a store without the Notice type refuses a notice until it is deployed)\n")
        } catch {
            return .failed("topo: iCloud could not be reached for the notification\n")
        }
    }
}
