import AppKit
import Darwin
import OSLog
import ServiceManagement
import SwiftUI
import TopoMind

/// One hub on a store, settled before anything of the hub starts (`HubInstance`): a hub opened
/// beside a running one exits, and the kept hub asks the other to quit and waits for its lock.
enum HubSingle {
    private static let log = Logger(subsystem: "zone.hexagon.topo.hub", category: "keeping")
    /// The lock, kept for the process's life.
    @MainActor private static var lock: HubLock?

    /// SIGTERM is heard by one source for the process's life, made at the hub's first line, so no
    /// signal falls between two. Before the hub has started (the kept hub's wait for the lock and
    /// the start's wait on the keychain) nothing is held but the lock and the quit is the exit;
    /// once it has (`started`), it is the hub's own quit, bounded here. Either way the exit is
    /// 0: a hub ended by the signal's default exits as a crash does and is started again.
    @MainActor private static var source: (any DispatchSourceSignal)?
    /// What the signal does on each side of the start (`HubTerm`); every ending is an exit 0.
    private static let term = HubTerm(
        after: { bound, block in DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(Int(bound.components.seconds)), execute: block) },
        end: { ending in
            switch ending {
            case .beforeStart: log.notice("hub: SIGTERM before the hub started; exiting")
            case .unfinished: log.error("hub: the quit was not done within 10 s; exiting")
            }
            exit(0)
        })

    @MainActor
    private static func hearTerm() {
        signal(SIGTERM, SIG_IGN)
        source = termSource()
    }

    /// Nonisolated, so the handler is not the main actor's: it runs on a global queue, where a
    /// main-actor closure's executor check traps, and which a start blocked on the main queue
    /// does not hold.
    private nonisolated static func termSource() -> any DispatchSourceSignal {
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler {
            log.notice("hub: SIGTERM")
            term.signalled()
        }
        source.resume()
        return source
    }

    /// The hub has started: from here SIGTERM runs `quit`, which lets the lease go and reaps the
    /// mind's process, and then exits 0.
    static func started(quit: @escaping @Sendable () -> Void) {
        term.started(quit: quit)
    }

    /// Whether `pid` is a hub's process: the same executable name as this one. The pid is read
    /// from the lock's file, and a number is all it is until the process it names is looked at.
    private nonisolated static func isHub(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return URL(fileURLWithPath: String(cString: path)).lastPathComponent == ProcessInfo.processInfo.processName
    }

    /// Returns when this process is the one hub; exits otherwise. A hub that yields exits 0, which
    /// launchd does not answer with a relaunch. A kept hub whose wait ran out exits 1 having
    /// started nothing, and launchd starts it again a minute later to ask again. So does a hub
    /// whose lock could not be opened or asked for: with no lock nothing says it is the one hub.
    @MainActor
    static func settle() {
        hearTerm()
        let environment = ProcessInfo.processInfo.environment
        let launch = HubLaunch(environment: environment, entitled: HubIdentity.hasCloudKitEntitlement)
        let url = HubInstance.lock(in: MindHome.root(memory: launch.store == .memory))
        let kept = HubInstance.isKept(environment: environment)
        do {
            // SIGTERM is a hub's Quit (`HubModel.listenForSignals`): the lease let go and the
            // mind's process reaped, within 10 s.
            let settled = try HubInstance.settle(at: url, kept: kept, quit: { holder in
                guard isHub(holder) else {
                    log.error("hub: the lock names pid \(holder, privacy: .public), which is no hub; waiting for the lock without asking it")
                    return
                }
                log.notice("hub: kept by launchd; asking the hub at pid \(holder, privacy: .public) to quit")
                _ = kill(holder, SIGTERM)
            })
            switch settled {
            case .run(let held):
                lock = held
            case .yield(let holder):
                log.notice("hub: another hub is running (pid \(holder.map(String.init) ?? "unknown", privacy: .public)); this one exits")
                exit(0)
            case .blocked(let holder):
                log.error("hub: the hub at pid \(holder.map(String.init) ?? "unknown", privacy: .public) did not quit; exiting to be started again")
                exit(1)
            }
        } catch {
            log.error("hub: the lock at \(url.path, privacy: .public) could not be taken (\(String(describing: error), privacy: .public)); not starting")
            exit(1)
        }
    }
}

/// The hub as the bundle's launch agent (`docs/hub.md`, *Kept running*): opened at login and
/// started again after a crash. What the menu shows is the system's own word, read each time,
/// since the person can turn it off in System Settings.
@MainActor @Observable
final class HubKeeping {
    private static let log = Logger(subsystem: "zone.hexagon.topo.hub", category: "keeping")
    private var service: SMAppService { .agent(plistName: HubInstance.agentPlist) }

    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var failure: String?

    var isOn: Bool { status == .enabled || status == .requiresApproval }

    func read() { status = service.status }

    func set(_ on: Bool, memory: Bool) {
        failure = nil
        // Turning it off is always allowed: it ends the hub macOS keeps, which is the real store's.
        guard !on || HubInstance.registers(memory: memory) else { return }
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            Self.log.error("keeping: \(on ? "register" : "unregister", privacy: .public) failed: \(String(describing: error), privacy: .public)")
            failure = error.localizedDescription
        }
        read()
    }
}

extension HubKeeping {
    /// The system's word for the agent, as the shell is told it.
    static func name(of status: SMAppService.Status) -> String {
        switch status {
        case .enabled: "enabled"
        case .notRegistered: "not registered"
        case .requiresApproval: "turned off in System Settings"
        case .notFound: "not found"
        @unknown default: "unknown"
        }
    }

    /// The executable asked from a shell (`HubInstance.Ask`): the switch turned as the menu
    /// turns it, the system's word printed, and the exit; no hub is started. Exit 0 when the
    /// system says what was asked for, 1 when it does not or the switch was refused, 2 for an
    /// ask that is none. Returns when the arguments ask nothing.
    static func answer(arguments: [String], environment: [String: String]) {
        guard let ask = HubInstance.Ask.read(arguments: arguments) else { return }
        let memory = HubLaunch(environment: environment, entitled: HubIdentity.hasCloudKitEntitlement).store == .memory
        let keeping = HubKeeping()
        func say(_ line: String, to stream: UnsafeMutablePointer<FILE> = stdout) { fputs(line + "\n", stream); fflush(stream) }
        switch ask {
        case .unknown(let word):
            say("usage: TopoHub --keep on|off|status (not '\(word)')", to: stderr)
            exit(2)
        case .status:
            keeping.read()
            say("kept: \(name(of: keeping.status))")
            exit(0)
        case .keep(let on):
            guard !on || HubInstance.registers(memory: memory) else {
                say("not from a hub on the in-memory store: the hub macOS keeps is not this one", to: stderr)
                exit(1)
            }
            keeping.set(on, memory: memory)
            if let failure = keeping.failure { say("failed: \(failure)", to: stderr) }
            say("kept: \(name(of: keeping.status))")
            exit(keeping.failure == nil && (keeping.status == .enabled) == on ? 0 : 1)
        }
    }
}

/// The switch, and what stands between it and the system keeping the hub.
struct KeepingSection: View {
    @Environment(HubModel.self) private var hub
    @State private var keeping = HubKeeping()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Open at login and keep running", isOn: Binding(get: { keeping.isOn }, set: { keeping.set($0, memory: hub.store == .memory) }))
                .disabled(!keeping.isOn && !HubInstance.registers(memory: hub.store == .memory))
                .help("macOS opens Topo Hub when you log in and starts it again if it stops unexpectedly. Quit still quits it until the next login. Turning this off quits the hub macOS is keeping.")
            if !HubInstance.registers(memory: hub.store == .memory) {
                Text("Not from a hub on the in-memory store: the hub macOS keeps is not this one")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if keeping.status == .requiresApproval {
                HStack {
                    Text("Turned off in System Settings").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
                }
            }
            if let failure = keeping.failure {
                Text(failure).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { keeping.read() }
    }
}
