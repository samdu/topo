import AppKit
import CloudKit
import CryptoKit
import Foundation
import Observation
import os
import Security
import TopoAuth
import TopoCore
import TopoCoreTesting
import TopoLink
import TopoMind
import TopoTools
import TopoTurn

/// The hub's standing state: its own device record, the probe listener that
/// answers for the lease, the mind when it is on (`HubMind`), and what it
/// knows of the other devices. One instance for the life of the process.
@MainActor
@Observable
final class HubModel {
    enum Status: Equatable {
        case starting
        case up
        case failed(String)
    }

    typealias Store = HubLaunch.Store

    /// This Mac's device ID and public key, read from the keychain off the main actor (`keychain`),
    /// started at `start` and awaited by every try of `bringUp`; nothing registers, claims or serves
    /// until they are read.
    private(set) var device = DeviceID("")
    private var publicKey = ""
    private var identityRead = false
    /// The read of the hub's own keychain items, whose `line` the menu shows while it waits on the
    /// keychain's approval prompt or has failed.
    let keychain = KeychainWait(read: HubIdentity.items)
    let name: String
    let store: Store
    private(set) var status: Status = .starting
    private(set) var devices: [Device] = []
    private(set) var onLAN: Set<DeviceID> = []
    /// Set when the Bonjour browse cannot run, which on macOS means the app
    /// has not been allowed on the local network.
    private(set) var lanFailure: String?
    private(set) var pairingCode: PairingCode?
    private(set) var port: UInt16?
    /// The screens in the house. A browse of the same Bonjour type the lease
    /// probe advertises on; the TXT record is what tells one from a device.
    let surfaces = SurfacesModel()
    /// The hub's updates (`docs/hub.md`, *Updates*): asked for from `start`, installed once the
    /// mind is at rest.
    let updates = HubUpdates()
    /// The web-page Wombles this Mac serves, and the token each is served
    /// under. Made in `init` because its reader is this hub's databases.
    private(set) var pages: SurfacePages!

    /// Whether the mind runs on this Mac: the menu's switch, off by default, kept in the hub's
    /// defaults (`MindSwitch`, under `HubLaunch.switchKey`), where a shell sets it too
    /// (`scripts/hub-mind.sh`). The in-memory store keeps a key of its own, so a run against
    /// nothing real never leaves the real switch on.
    private(set) var mindOn: Bool
    /// What the mind last said of itself; nil until it is made.
    private(set) var mind: HubMind.Snapshot?
    /// The conversation's model, one for every device (`SharedModel`), as the menu draws it: read
    /// from the zone by the run loop, and set by the menu's picker, which says it to the others.
    var model: ClaudeModel {
        get { shared.model }
        set {
            shared.choose(newValue)
            // Before this Mac knows its own id, the run loop's first round says it.
            if !device.rawValue.isEmpty { Task { await shared.say(by: device) } }
        }
    }
    private let shared: SharedModel
    /// Whether a phone that nudges this Mac is sent its turn's reply as the mind writes it, over
    /// the nudge's channel (`ReplyFrame`, `NudgeKey`, `docs/hub.md`, *The reply as it is written*):
    /// on by default, kept in the hub's defaults under `streamKey`.
    var streams: Bool {
        didSet { UserDefaults.standard.set(streams, forKey: Self.streamKey) }
    }
    /// The lease as last read, for the menu; the mind's own decides everything.
    private(set) var lease: Lease?
    /// The command that signs the mind's Claude Code in, for the menu to show.
    let signInCommand: String
    /// Where the mind's home is.
    let mindRoot: URL

    nonisolated static let modelKey = SharedModel.key
    /// Whether each reply is also sent to the person's devices as a notification; on unless set false.
    nonisolated static let replyPushKey = "reply.push"
    nonisolated static let streamKey = "stream.replies"
    /// The switch as the defaults hold it, read off the main actor by each nudge: on unless set off.
    nonisolated static var streamsNow: Bool { UserDefaults.standard.object(forKey: streamKey) as? Bool ?? true }

    private static let log = Logger(subsystem: "zone.hexagon.topo.hub", category: "hub")
    private let database: any RecordDatabase
    private let directory: DeviceDirectory
    private let presence = LANPresence()
    private let mindConfiguration: NativeBrain.Configuration
    private let launch: HubLaunch
    private var hubMind: HubMind?
    /// The mind's brain, for a phone that takes the mind and its conversation (`NativeBrain.handOver`).
    private var brain: NativeBrain?
    /// Where the conversation a phone sends ahead waits (`docs/hub.md`, *The conversation's own file*).
    private nonisolated let shelf: SessionShelf
    /// The hourly sweep of the reply pictures past their retention (`ReplyPictures.keepSweeping`).
    private var pictureSweep: Task<Void, Never>?
    private var mindSwitch: MindSwitch?
    private var server: LeaseProbeServer?
    /// This launch's key for the nudge's channel, at its listener's port, and whether its record
    /// has been saved: minted once a launch, never logged.
    private var nudgeKey: NudgeKey?
    /// The router's public port onto the nudge's channel, for a phone off the home network.
    private let portMapping = HubPortMapping()
    /// The mind's `topo` (`HubTools`), on the loopback.
    private var tools: ToolService?
    /// GitHub and 1Password as this Mac's keychain holds them, for the menu's Connections and the
    /// mind's `topo secret`, which reads the token at each call.
    let connections = HubConnections(pasteboardChanges: { NSPasteboard.general.changeCount },
                                     clearPasteboard: { NSPasteboard.general.clearContents() })
    /// The sources the mind has asked to be watched, run and told to it in batches (`InboxService`).
    private var inbox: InboxService?
    /// The person's memory, linked from iCloud Drive for the mind to read and write (`docs/things.md`).
    private var memory: HubMemory?
    /// The person's polled Live Activities, watched while a phone's Topo is suspended (`ActivityWatcher`).
    private var activityWatch: Task<Void, Never>?
    private var nudgeKeySaved = false
    /// The kind of the last failure to save the key's record, while it is not saved.
    private(set) var nudgeKeyFailure: String?
    /// Handshakes the channel's listener has seen fail since launch, as last read.
    private(set) var handshakesFailed = 0
    private var loop: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var signals: [DispatchSourceSignal] = []
    private var signalledAsleep = false
    private var subscribed = false
    private var answersAsked = false

    /// CloudKit when the bundle carries the iCloud entitlement, otherwise the
    /// testing package's in-memory store: an unsigned build runs, shows every
    /// screen and takes the lease against itself, and says which it is.
    init() {
        name = Host.current().localizedName ?? "Mac"
        launch = HubLaunch(environment: ProcessInfo.processInfo.environment, entitled: HubIdentity.hasCloudKitEntitlement)
        store = launch.store
        // The smoke-test controls reach the in-memory store alone (`HubLaunch`, and its suite).
        precondition(launch.controls == nil || store == .memory, "smoke-test controls on the real store")
        database = store == .cloudKit ? CloudKitRecordDatabase() : InMemoryRecordDatabase()
        // The first line the hub writes: which records it is about to touch.
        Self.log.notice("hub store \(self.store.rawValue, privacy: .public)")
        shared = SharedModel(defaults: .standard, database: database.answering(within: LeaseTiming.standard.patience))
        streams = Self.streamsNow
        mindOn = MindSwitch.persisted(key: launch.switchKey)
        if store == .cloudKit {
            mindRoot = MindHome.root
            mindConfiguration = MindHome.configuration()
        } else {
            // A mind over records that live in memory keeps a home of its own: its ledger names
            // turns no real log has. The controls name the `claude` it runs and its silence bound.
            mindRoot = MindHome.root(memory: true)
            var configuration = MindHome.configuration(work: mindRoot.appending(path: "home"),
                                                       config: mindRoot.appending(path: "claude"),
                                                       claude: launch.controls?.claude ?? NativeBrain.Configuration.defaultClaude)
            if let silence = launch.controls?.silence { configuration.silenceBound = silence }
            mindConfiguration = configuration
        }
        shelf = SessionShelf(folder: mindRoot.appending(path: "moved-session", directoryHint: .isDirectory))
        signInCommand = "CLAUDE_CONFIG_DIR='\(mindConfiguration.configDirectory?.path ?? "")' \(mindConfiguration.claude.path) auth login --claudeai"
        directory = DeviceDirectory(database: database)
        let log = TurnLog(database: database)
        pages = SurfacePages { [store] in
            let transcript = try? await log.read()
            let board = try? await Self.board(store: store)?.read()
            guard let transcript else {
                // A read that failed is a document that says so, never a
                // 404: the page treats 404 as "this screen is revoked" and
                // clears itself, and a hiccup must not do that.
                return SurfaceDocument(
                    house: nil,
                    transcript: .init(complete: false,
                                      notice: "The hub could not read the log just now.",
                                      turns: []),
                    board: .init(cards: []))
            }
            return SurfaceDocument(house: nil, transcript: transcript,
                                   notice: Self.notice(transcript: transcript, board: board),
                                   board: board ?? Board(revisions: []))
        }
    }

    /// The board is its own container, shared across the household's Apple
    /// IDs; an unsigned build has neither and serves an empty one.
    private nonisolated static func board(store: Store) async throws -> BoardStore? {
        guard store == .cloudKit else { return nil }
        return BoardStore(database: try await TopoBoard.database())
    }

    /// What the page shows above the turns. A read that could not be
    /// finished says so; so does a board that could not be read, because a
    /// noticeboard short by its tail looks complete.
    private nonisolated static func notice(transcript: Transcript, board: Board?) -> String? {
        if !transcript.isComplete { return "Some turns aren't here yet. What arrived is below." }
        if transcript.isForked { return "Two devices carried on from the same point. Both are below." }
        if board == nil { return "The hub could not read the board just now." }
        if let board, !board.isComplete { return "Some of the board isn't here yet." }
        return nil
    }

    func start() {
        guard loop == nil else { return }
        keychain.begin()
        watchSleep()
        listenForSignals()
        writeStatus()
        updates.start(launch: launch, environment: ProcessInfo.processInfo.environment) { [weak self] in await self?.rests() ?? true }
        loop = Task { await run() }
    }

    /// What another process can ask of a running hub by its pid. SIGUSR1: follow the switch in
    /// the defaults now rather than at the next refresh (`scripts/hub-mind.sh`; idempotent, never
    /// a flip). SIGTERM is heard from the hub's first line by `HubSingle`, which runs this hub's
    /// quit once it has started. On the in-memory store alone, SIGUSR2
    /// posts the workspace's will-sleep, then its did-wake, in turn, to the observers the real
    /// ones reach.
    private func listenForSignals() {
        signal(SIGUSR1, SIG_IGN)
        let follow = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        follow.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                Self.log.notice("mind: asked to follow the switch")
                Task { await self.followSwitch() }
            }
        }
        follow.resume()
        signals = [follow]
        guard launch.controls != nil else { return }
        signal(SIGUSR2, SIG_IGN)
        let sleep = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        sleep.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let name = self.signalledAsleep ? NSWorkspace.didWakeNotification : NSWorkspace.willSleepNotification
                self.signalledAsleep.toggle()
                NSWorkspace.shared.notificationCenter.post(name: name, object: nil)
            }
        }
        sleep.resume()
        signals.append(sleep)
    }

    /// The menu's switch. On takes the lease over and starts the mind; off stops renewing the
    /// lease at once, stops the loop and shuts the mind's process down, and the phone answers
    /// once the lease lapses. Kept in the defaults before it is applied.
    func setMind(_ on: Bool) {
        guard on != mindOn else { return }
        mindOn = on
        // Kept first, so a follow that runs meanwhile (the refresh, SIGUSR1) reads this and not
        // what it replaces. Before the mind is made the switch is only kept; it is followed once made.
        MindSwitch.keep(on, key: launch.switchKey)
        Self.log.notice("mind switched \(on ? "on" : "off", privacy: .public)")
        writeStatus()
        Task {
            await followSwitch()
            try? await directory.touch(device, at: Date(), signedIn: couldAnswer)
        }
    }

    private var couldAnswer: Bool { MindLogin.couldAnswer(on: mindOn, login: mind?.login) }

    /// Brings the mind to the switch the defaults hold, which a shell may have set: at launch once
    /// the mind is made, at every refresh, and at SIGUSR1.
    private func followSwitch() async {
        guard let mindSwitch else { return }
        let on = await mindSwitch.follow()
        if on != mindOn {
            Self.log.notice("mind switched \(on ? "on" : "off", privacy: .public) by the defaults")
            mindOn = on
        }
        if on { await subscribe() }
        writeStatus()
    }

    /// The status a shell reads (`HubStatus`, `scripts/hub-mind.sh status`). A write that fails is
    /// logged and left: the next change writes it again.
    private func writeStatus() {
        let status = HubStatus(pid: getpid(), store: store, on: mindOn, snapshot: mind, leaseHolder: leaseHolder?.rawValue,
                               nudgeKey: nudgeKeyState, handshakesFailed: nudgeKey == nil ? nil : handshakesFailed,
                               keychain: keychain.line)
        do {
            try status.write(in: mindRoot)
        } catch {
            Self.log.error("hub status not written: \(String(describing: error), privacy: .public)")
        }
    }

    /// A mind that stopped (signed out, could not start, stalled) starts again from its login.
    func tryMindAgain() {
        guard let hubMind else { return }
        Task { await hubMind.tryAgain() }
    }

    /// The link to the memory made, or moved to where the phone keeps it now, with nobody waiting.
    private func linkMemory() {
        guard mindOn, let memory else { return }
        Task {
            do { try await memory.vault() } catch { Self.log.notice("no memory linked: \(String(describing: error), privacy: .private)") }
        }
    }

    /// A push of the hub's subscription: the loop's next pass now.
    func pushed() {
        Perf.mark("hub.push.received")
        guard let hubMind else { return }
        Task { await hubMind.trigger(.push) }
    }

    /// Whether the mind has nothing of a turn in hand (`HubMind.rests`); true with no mind made.
    func rests() async -> Bool {
        guard let hubMind else { return true }
        return await hubMind.rests
    }

    /// Quit: an inbox source's command still running ends with its group, the mind's process
    /// ends and the lease is let go before the app does. The mind's stop waits for nothing of
    /// the inbox's (`HubMind.shutdown(stopping:)`).
    func quit() async {
        guard let hubMind else {
            await inbox?.stop()
            return
        }
        await hubMind.shutdown(stopping: inbox)
    }

    /// Sleep stops the mind's loop and lets the lease go before the Mac sleeps; a wake has it
    /// stand by. The sleep's work is waited for, a bounded moment, on the notification's own
    /// thread, so the lease is abandoned before the system goes on to sleep.
    private func watchSleep() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let mind = self?.hubMind else { return }
                Self.log.notice("mind: the Mac is going to sleep")
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    await mind.willSleep()
                    done.signal()
                }
                if done.wait(timeout: .now() + 2) == .timedOut {
                    Self.log.error("mind: sleep's stop was not done within 2 s")
                }
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let mind = self?.hubMind else { return }
                Self.log.notice("mind: the Mac woke")
                Task { await mind.didWake() }
            }
        })
    }

    /// The hub's push subscriptions, against the real store only, with the mind on, each judged
    /// apart so one refused does not keep the other from being saved. The turn's is asked for at
    /// each pass of the switch's loop until it is saved (the poll answers without it). The
    /// answers' is asked for once a launch, saved or not: a store whose schema has no
    /// `NoticeAnswer` refuses it at every ask, and the answers are read without it.
    private func subscribe() async {
        guard store == .cloudKit, mindOn else { return }
        if !subscribed { subscribed = await Self.subscribe(HubPush.subscription()) }
        // Asked again after the turn's await: the switch may have gone off while it ran.
        guard mindOn, !answersAsked else { return }
        answersAsked = true
        _ = await Self.subscribe(HubPush.answerSubscription())
    }

    private static func subscribe(_ subscription: CKSubscription) async -> Bool {
        let id = subscription.subscriptionID
        do {
            let outcome = try await HubPush.ensureSubscription(subscription)
            log.notice("push subscription \(id, privacy: .public) \(outcome.described, privacy: .public)")
            return true
        } catch {
            log.error("push subscription \(id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Brings the hub up, retrying with backoff until it is, then takes the
    /// lease and keeps the device list fresh for the life of the process. A
    /// CloudKit or network outage at launch is a delay, not a verdict.
    private func run() async {
        var delay: TimeInterval = 2
        while !Task.isCancelled {
            do {
                try await bringUp()
                break
            } catch {
                Self.log.error("hub start failed, retrying in \(delay)s: \(String(describing: error), privacy: .public)")
                status = .failed("\(error)")
                writeStatus()
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 60)
            }
        }
        status = .up
        while !Task.isCancelled {
            if let key = nudgeKey, key.publicEndpoint != portMapping.endpoint {
                nudgeKey = key.reached(at: portMapping.endpoint)
                nudgeKeySaved = false
                Self.log.notice("hub channel's public endpoint now \(self.portMapping.endpoint ?? "none", privacy: .public)")
            }
            await saveNudgeKey()
            shelf.clear(olderThan: SessionShelf.keptFor)
            await followSwitch()
            await refreshLease()
            // For the menu: the mind reads the record itself for each turn (`HubMind`).
            await shared.follow(by: device)
            handshakesFailed = await server?.handshakesFailed ?? 0
            writeStatus()
            await refreshDevices()
            await surfaces.refresh()
            // A screen this hub is on the roster of is a screen it serves a
            // page to, however it got there: the tap happened in the room.
            pages.reload()
            for surface in surfaces.surfaces where surfaces.isRegistered(device, with: surface) {
                pages.mint(for: surface.device, named: surface.name)
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// Ensures the zone, opens the probe listener, registers the device and
    /// makes the lease. Each step keeps what it made, so a retry after a
    /// failure picks up where it stopped.
    private func bringUp() async throws {
        if !identityRead {
            let items: HubIdentity.Items
            do {
                items = try await keychain.value()
            } catch {
                Self.log.error("hub identity unreadable: \(String(describing: error), privacy: .public)")
                throw error
            }
            device = items.device
            publicKey = items.publicKey
            pages.keychainRead(items.surfaceTokens)
            identityRead = true
            // The status said the read waits on the keychain until now.
            writeStatus()
        }
        if let ck = database as? CloudKitRecordDatabase { try await ck.ensureZone() }
        if server == nil {
            let key = NudgeKey.mint(hub: device)
            let server = try LeaseProbeServer(advertising: device, key: key, holds: { [weak self] holder, epoch in
                guard let self else { return false }
                return await self.holds(holder, epoch: epoch)
            }, nudged: { [weak self] holder, epoch, mark, stream in
                guard let self else { return false }
                return await self.nudged(holder, epoch: epoch, mark: mark, stream: stream)
            }, coming: { [weak self] holder, epoch, mark in
                guard let self else { return nil }
                return await self.headsUp(holder, epoch: epoch, mark: mark)
            }, stepped: { [weak self] holder, epoch, mark, id in
                guard let self else { return nil }
                return await self.stepped(holder, epoch: epoch, mark: mark, id: id)
            }, stepsAllowed: { Self.streamsNow }, sessions: .init(held: { [weak self] head in
                // Kept whether or not this Mac holds the lease, for when it takes the mind; not with
                // the mind off, when it never will.
                guard let self, await self.mindOn else { return nil }
                return self.shelf.held(of: head)
            }, keep: { [weak self] head, start, rest, results in
                guard let self, await self.mindOn else { return false }
                return self.shelf.keep(head, from: start, rest: rest, results: results)
            }, fetch: { [weak self] in await self?.brain?.handOver() }))
            port = try await server.start()
            nudgeKey = key.on(port: await server.securePort ?? 0)
            // The router's mapping before the key's first save, so a phone that reads this
            // launch's key has the public endpoint with it; a router that answers in 3 s or not at
            // all leaves it out until the run loop sees one.
            if let channel = nudgeKey?.port, channel != 0, portMapping.start(port: channel) {
                for _ in 0..<30 where portMapping.endpoint == nil { try? await Task.sleep(for: .milliseconds(100)) }
                nudgeKey = nudgeKey?.reached(at: portMapping.endpoint)
            }
            Self.log.notice("hub channel's public endpoint \(self.nudgeKey?.publicEndpoint ?? "none", privacy: .public)")
            self.server = server
            Self.log.notice("hub \(self.device.rawValue, privacy: .public) listening on \(self.port ?? 0), the nudge's channel on \(self.nudgeKey?.port ?? 0), store \(self.store.rawValue, privacy: .public)")
        }
        // The key's record before the mind is made, so a phone that finds this launch's lease
        // finds its key. A save that fails holds up nothing: the mind is made all the same, a
        // phone finds no key or the last launch's and sends no nudge, and the run loop saves it.
        await saveNudgeKey()
        let endpoints = HubIdentity.addresses().map { "\($0):\(port ?? 0)" }
        let record = try await directory.register(Device(
            id: device, name: name, kind: .mac, publicKey: publicKey,
            endpoints: endpoints, registeredAt: Date(), seenAt: Date(), signedIn: couldAnswer,
            build: BuildFacts.current[BuildFacts.buildVariable], commit: BuildFacts.current[BuildFacts.commitVariable]))
        pairingCode = PairingCode(record)
        if tools == nil, store == .cloudKit {
            let directory = directory
            let records = database
            // Every device registers itself, and "the phone" is the one last seen.
            let everyDevice: @Sendable () async -> [Device] = { (try? await directory.all()) ?? [] }
            let token = ToolService.newToken()
            // The Mac's own calendar and reminders, which an inbox source can read (`HubTools.skill`).
            // Making them asks for nothing: the first call of each raises macOS's prompt.
            let broker = PermissionBroker(mac: true)
            let eventKit = EventKitStore()
            // The person's widgets, written from this Mac's mind to the slots' `Surface` records,
            // and anything owed when the hub last ended sent again now.
            var widgets = try hubWidgets()
            let previews = (database as? any ZoneDatabase).map {
                HubPreviews(hub: device, database: $0, devices: everyDevice, work: mindConfiguration.workingDirectory, alertAfter: {
                    UserDefaults.standard.object(forKey: "call.alertAfter") as? Double ?? 6
                })
            }
            widgets.previews = previews
            let folder = mindConfiguration.workingDirectory.appending(path: HubMemory.folder(production: HubIdentity.isProduction), directoryHint: .notDirectory)
            // Bounded, since each ask waits for the one before.
            let memory = HubMemory(folder: folder, config: mindConfiguration.configDirectory ?? mindConfiguration.stateDirectory,
                                   store: MemoryStore(database: database.answering(within: 20)), device: device)
            let things = previews.map { [weak self] in
                HubThings(previews: $0, things: { try await memory.things() }, spoke: { [weak self] in await self?.hubMind?.spokeLast() })
            }
            let phoneCalls = DeviceTool(hub: device, database: database, devices: everyDevice, alertAfter: {
                UserDefaults.standard.object(forKey: "call.alertAfter") as? Double ?? 6
            }, previews: previews, things: things)
            let service = try ToolService(tools: HubToolTable.tools(
                thing: HubThingTool(memory: memory, onDevice: things),
                calendar: CalendarTool(store: eventKit, authorizer: EventKitAuthorizer(entity: .event, store: eventKit), broker: broker),
                reminders: RemindersTool(store: eventKit, authorizer: EventKitAuthorizer(entity: .reminder, store: eventKit), broker: broker),
                device: phoneCalls,
                // The person's Live Activities: started and previewed by a call to the phone, moved by posts.
                activity: HubActivityTool(hub: device, database: database, phone: { await phoneCalls.run(["iphone"] + $0) }),
                notify: AlertTool(hub: device, database: database),
                devices: DevicesTool(this: device, devices: { try await directory.all() }),
                inbox: InboxTool(hear: { [weak self] text in await self?.hubMind?.hear(text) ?? false }),
                widget: widgets,
                // The person's notes, read by a script the Notes app answers. Making the tool asks
                // for nothing: the first call's Apple event raises macOS's Automation prompt, and
                // the script is ended at its bound whether or not the person has answered.
                notes: NotesTool(store: ScriptedNotes(run: { environment in
                    let ran = await InboxService.shell(
                        ScriptedNotes.command, in: FileManager.default.temporaryDirectory,
                        environment: environment.merging(["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]) { given, _ in given },
                        bound: ScriptedNotes.bound)
                    return (ran.status, ran.output)
                })),
                // `op` on this Mac, with the token read from the keychain at each call; the hub has
                // no sign-out whose refused clear would stand (`refusal`).
                secret: SecretTool(store: connections.store, onePassword: RememberingOnePassword(inner: MacOnePassword()), refusal: { nil },
                                   requests: connections.secrets, connectIn: SecretTool.hub)
            ), token: token, bound: .seconds(190))
            let port = try await service.start()
            try HubTools.install(port: port, token: token, root: mindRoot,
                                 config: mindConfiguration.configDirectory ?? mindConfiguration.stateDirectory,
                                 memory: folder.path(percentEncoded: false))
            tools = service
            self.memory = memory
            linkMemory()
            Self.log.notice("hub tools on \(port)")
            Task { await widgets.writes.flush() }
            let watching = InboxService(
                root: mindRoot, directory: mindConfiguration.workingDirectory,
                environment: NativeBrain.environment(for: mindConfiguration),
                ready: { [weak self] in
                    guard let snapshot = await self?.hubMind?.snapshot() else { return false }
                    return snapshot.holds && snapshot.phase == .answering
                },
                deliver: { [weak self] text, nonce in await self?.hubMind?.hear(text, nonce: nonce) ?? false })
            await watching.start()
            inbox = watching
            if let zone = database as? any ZoneDatabase {
                let watcher = ActivityWatcher(hub: device, database: zone, holds: { [weak self] in
                    await self?.hubMind?.snapshot().holds ?? false
                })
                activityWatch = Task.detached { await watcher.run() }
            }
        }
        if hubMind == nil {
            makeMind(endpoint: endpoints.first)
            await sayAsALimb()
            await followSwitch()
            await presence.start()
            await presence.observe { [weak self] names in
                Task { @MainActor in self?.onLAN = names }
            }
            await surfaces.start()
            await pages.start()
        }
    }

    /// `topo widget` over the hub's copy of the person's slots, `Surfaces` in the mind's root, kept
    /// in step with the slots' `Surface` records and written to them as this Mac (`docs/widgets.md`,
    /// *The record*). On the CloudKit store alone, as every tool is.
    private func hubWidgets() throws -> HubWidgetTool {
        guard let zone = database as? CloudKitRecordDatabase else { throw CocoaError(.featureUnsupported) }
        let folder = mindRoot.appending(path: "Surfaces", directoryHint: .isDirectory)
        return HubWidgetTool.make(store: SurfaceStore(folder: folder), records: SurfaceRecords(database: zone),
                                  runner: device.rawValue, ensureZone: { try await zone.ensureZone() })
    }

    /// Saves this launch's key for the nudge's channel until a save lands, with the same key each
    /// time; a failure is logged by its kind, never with the key.
    private func saveNudgeKey() async {
        guard !nudgeKeySaved, let nudgeKey else { return }
        do {
            try await nudgeKey.save(to: database)
            nudgeKeySaved = true
            nudgeKeyFailure = nil
            Self.log.notice("hub nudge key saved")
        } catch {
            nudgeKeyFailure = NudgeKey.kind(of: error)
            Self.log.error("hub nudge key not saved (\(NudgeKey.kind(of: error), privacy: .public)), nudges go unanswered until it is")
        }
    }

    /// Whether this launch's key for the nudge's channel is saved, for the status and the menu:
    /// `saved`, `not saved` with the last failure's kind, or nil before the channel is made.
    var nudgeKeyState: String? {
        guard nudgeKey != nil else { return nil }
        if nudgeKeySaved { return "saved" }
        return "not saved" + (nudgeKeyFailure.map { " (\($0))" } ?? "")
    }

    /// How long one fetch of a turn's file is given (`TurnAttachment`).
    static let attachmentPatience: TimeInterval = 120

    /// The mind, made once the probe listener's endpoint is known; it claims nothing until it is
    /// turned on.
    private func makeMind(endpoint: String?) {
        var made = mindConfiguration
        // A file a turn names comes from the record the phone saved beside it, a request given
        // as long as a 20 MB file takes on a slow link.
        let files = database.answering(within: Self.attachmentPatience)
        made.attachments = { try await TurnAttachment.fetch($0, from: files) }
        if let zone = database as? any ZoneDatabase {
            // A record that will not go stays for the next reply to take away; nothing waits on it.
            made.attachmentsDone = { nonces in
                do {
                    try await zone.delete(nonces.map(TurnAttachment.recordID(nonce:)))
                    return true
                } catch {
                    Perf.mark("hub.attachment.kept")
                    return false
                }
            }
        }
        // The pictures this Mac's replies name, read from beneath the mind's working directory
        // and sent beside them; the hourly sweep lets them go past their retention.
        let pictures = (database as? any ZoneDatabase).map {
            ReplyPictures(root: made.workingDirectory, database: $0, zone: $0, device: device)
        }
        made.pictures = pictures
        made.shelf = shelf
        made.secrets = { [weak self, store = connections.store] in
            await HubSecrets.held(connections: store, tools: await self?.tools?.token)
        }
        if let pictures {
            pictureSweep?.cancel()
            pictureSweep = Task { await pictures.keepSweeping() }
        }
        let configuration = made
        let work = configuration.workingDirectory
        let config = configuration.configDirectory ?? configuration.stateDirectory
        let brain = NativeBrain(configuration)
        self.brain = brain
        let mind = HubMind(
            database: database, device: device, endpoint: endpoint, probe: HolderProbe(for: device),
            brain: brain,
            login: { await MindLogin.check(configuration) },
            prepare: { try MindHome.prepare(work: work, config: config) },
            fetch: ClaudeFetch.applies(claude: configuration.claude, memory: store == .memory) ? HubMind.Fetch(ClaudeFetch(claude: configuration.claude)) : nil,
            model: { UserDefaults.standard.string(forKey: HubModel.modelKey).flatMap(ClaudeModel.init(setting:)) ?? .default },
            readPatience: TurnTail.standardPatience,
            // The person may have moved the memory since the last turn.
            answering: { [weak self] in Task { @MainActor in self?.linkMemory() } },
            replied: { [database, device, store] reply in
                // The reply's opening, as a notification on the person's devices: a device with
                // Topo in front shows the reply itself and no banner (`ReplyPush`).
                guard store == .cloudKit, UserDefaults.standard.object(forKey: HubModel.replyPushKey) as? Bool ?? true,
                      !Inbox.isNothing(reply.text), let alert = RemoteAlert.reply(reply.text, from: device) else { return }
                do {
                    try await alert.save(to: database)
                    Perf.mark("hub.reply.alert.saved")
                } catch {
                    Perf.mark("hub.reply.alert.failed")
                }
            },
            pictures: pictures,
            observe: { [weak self] snapshot in
                Task { @MainActor in
                    guard let self else { return }
                    if self.mind?.phase != snapshot.phase || self.mind?.holds != snapshot.holds {
                        Self.log.notice("mind \(snapshot.phase.name, privacy: .public), holds the lease: \(snapshot.holds, privacy: .public)")
                    }
                    self.mind = snapshot
                    self.writeStatus()
                }
            })
        hubMind = mind
        mindSwitch = MindSwitch(mind: mind, key: launch.switchKey)
        Self.log.notice("mind made, \(self.mindOn ? "on" : "off", privacy: .public), home \(self.mindRoot.path, privacy: .public)")
    }

    /// On the in-memory store alone, `TOPO_HUB_LIMB_SAYS` is a limb's turn written to the log at
    /// launch, for the mind to answer in a run of the hub against nothing real.
    private func sayAsALimb() async {
        guard let words = launch.controls?.limbSays else { return }
        let log = TurnLog(database: database)
        do {
            let writer = try await log.writer(for: DeviceID("phone-memory00"))
            _ = try await writer.append(.person, words, continuing: try await log.read())
            Self.log.notice("memory store: a limb's turn written")
        } catch {
            Self.log.error("memory store: the limb's turn failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Reads the lease for the menu, and what the mind says of itself. Reads only.
    private func refreshLease() async {
        if let record = try? await database.fetch(Lease.recordID) { lease = Lease(record: record) }
        if let hubMind { mind = await hubMind.snapshot() }
    }

    func refreshDevices() async {
        try? await directory.touch(device, at: Date(), signedIn: couldAnswer)
        if let all = try? await directory.all() { devices = all }
        lanFailure = await presence.failure
    }

    /// A phone's nudge (`HubNudge`): the mind's pass now, answered when it has ended, with the
    /// reply streamed down the nudge's connection as it is written when the phone asked for it
    /// and while the switch is on: turned off, it stops a stream in progress at the next frame
    /// (`ReplyCast.gated`).
    private nonisolated func nudged(_ holder: DeviceID, epoch: Int64, mark: String,
                                    stream: (@Sendable (ReplyFrame) -> Void)?) async -> Bool {
        guard let mind = await hubMind else { return false }
        let gated = Self.streamsNow ? stream.map { ReplyCast.gated($0, while: { Self.streamsNow }) } : nil
        return await mind.nudge(holder: holder, epoch: epoch, mark: mark, stream: gated)
    }

    /// A phone's request for one tool call in full of a reply streamed to it (`HubMind.step`):
    /// answered only while "Stream replies to the phone" is on, the owner's choice of whether
    /// anything of a reply crosses the network this way.
    private nonisolated func stepped(_ holder: DeviceID, epoch: Int64, mark: String, id: String) async -> StepContent? {
        guard Self.streamsNow, let mind = await hubMind else { return nil }
        let step = await mind.step(holder: holder, epoch: epoch, mark: mark, id: id)
        // The switch turned off while the mind was asked answers nothing.
        return Self.streamsNow ? step : nil
    }

    /// A phone's heads-up that its turn is being saved (`HubNudge.Coming`): the mind's pass gets
    /// ready for it now, and the listener tells it the turn's ref or that none is coming.
    private nonisolated func headsUp(_ holder: DeviceID, epoch: Int64, mark: String) async -> LeaseProbeServer.ComingTicket? {
        guard let mind = await hubMind, let ticket = await mind.headsUp(holder: holder, epoch: epoch, mark: mark) else { return nil }
        return LeaseProbeServer.ComingTicket(saved: { ticket.saved($0) }, ended: { ticket.end() })
    }

    private nonisolated func holds(_ holder: DeviceID, epoch: Int64) async -> Bool {
        guard let mind = await hubMind else { return false }
        return await mind.holds(holder, epoch: epoch)
    }

    /// The address a screen on the house network reaches this Mac at.
    var lanAddress: String? { HubIdentity.addresses().first }

    /// Who holds the lease: this Mac while its mind does, otherwise the holder of the lease as
    /// last read while it is fresh.
    var leaseHolder: DeviceID? {
        if mind?.holds == true { return device }
        guard let lease, !lease.isExpired(at: Date()), lease.holder != device else { return nil }
        return lease.holder
    }
}

/// What this Mac is to the database: a stable device ID and a key pair,
/// made once and kept in the keychain. A keychain that cannot be read is an
/// error and never a reason to make either again: a new ID is another device
/// beside the lease's, and a new key another pairing code.
enum HubIdentity {
    static let service = "zone.hexagon.topo.hub"

    struct Unreadable: Error, CustomStringConvertible {
        let description: String
    }

    /// The hub's own items, read together off the main actor (`KeychainWait`): each may wait on the
    /// keychain's approval prompt, so none is read on the main actor.
    struct Items: Sendable {
        let device: DeviceID
        let publicKey: String
        /// The screens' tokens as the keychain holds them; nil for none kept.
        let surfaceTokens: Data?
    }

    @Sendable static func items() throws -> Items {
        Items(device: try deviceID(), publicKey: try publicKey(),
              surfaceTokens: try KeychainItem(service: service, account: "surface-tokens").read())
    }

    static func deviceID() throws -> DeviceID {
        let data = try KeychainItem(service: service, account: "device")
            .readOrMake { Data(("mac-" + UUID().uuidString.lowercased()).utf8) }
        guard let id = String(data: data, encoding: .utf8) else {
            throw Unreadable(description: "the hub's device ID in the keychain is not text")
        }
        return DeviceID(id)
    }

    static func privateKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        let raw = try KeychainItem(service: service, account: "key")
            .readOrMake { Curve25519.KeyAgreement.PrivateKey().rawRepresentation }
        do {
            return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
        } catch {
            throw Unreadable(description: "the hub's key in the keychain is not a key")
        }
    }

    static func publicKey() throws -> String { try privateKey().publicKey.rawRepresentation.base64EncodedString() }

    /// Whether this build is signed for the production records. A build that names no environment is
    /// a development one.
    static var isProduction: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-environment" as CFString, nil) as? String == "Production"
    }

    static var hasCloudKitEntitlement: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) != nil
    }

    /// The Mac's IPv4 addresses on interfaces that are up, Wi-Fi and wired first.
    static func addresses() -> [String] {
        var out: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return out }
        defer { freeifaddrs(list) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (Int32(ifa.ifa_flags) & IFF_UP) != 0, (Int32(ifa.ifa_flags) & IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let name = String(cString: ifa.ifa_name)
                let address = String(cString: host)
                if name.hasPrefix("en") { out.insert(address, at: 0) } else { out.append(address) }
            }
        }
        return out
    }
}
