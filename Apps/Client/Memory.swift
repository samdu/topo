#if os(iOS)
import Foundation
import Observation
import TopoAuth
import TopoCore
import UIKit

/// The memory as this device has it: a folder of markdown the person, Obsidian and the mind read and
/// write as plain files.
///
/// The folder has two homes, and `home` says which. `<Documents>/Vault` is the one every device has
/// from the first launch: Files shows it under On My iPhone › Topo, and it is mirrored both ways
/// against the store. The other is a folder in iCloud Drive the person picked, which every device of
/// theirs and Obsidian open: it is the only copy, iCloud Drive carries it, and nothing of it goes to
/// the store or comes from it.
///
/// One pass at a time: a request arriving during one is served by one more after it, since two over
/// one folder would each read what the other was halfway through writing. Every cue is the same call:
/// the foreground, each pass of the answering loop, a reply landing, a silent push saying a revision
/// was written.
///
/// It needs no Claude login, since the memory is the person's and what reaches it is their Apple
/// Account. A sign-out here is the one thing that ends it: the folder in this app's container and
/// the grant of a picked one go, and a mark kept until the next sign-in stops every cue after it. A
/// pass in flight then is cancelled, stops at the last thing it did, and the folder goes once it has.
@MainActor
@Observable
final class Memory {
    /// The folder in the app's own container. Fixed, because Files, the person and any editor
    /// they use all know it by where it is. It is the home until the person picks another, and
    /// the one a move comes back to.
    let localDirectory: URL

    /// Where the vault folder is, as this launch resolves it.
    enum Home: Equatable {
        /// `<Documents>/Vault`, in the app's own container.
        case local
        /// A folder in iCloud Drive: `picked` is the URL the person granted, which every access
        /// is started and stopped on, and `folder` is the vault under it — the same URL for a
        /// vault folder, and `Obsidian/<the mind's name>` beneath it for a pick of iCloud Drive
        /// itself.
        case iCloudDrive(picked: URL, folder: URL)
        /// A bookmark is kept and does not resolve, or resolves somewhere that is no longer a
        /// folder Obsidian opens: the folder gone, iCloud Drive turned off, the grant no longer
        /// honoured. No pass runs until the person picks again or comes back to this phone.
        case lost(String)

        /// The folder the mirror runs against, or nil when there is none to run against.
        var folder: URL? {
            switch self {
            case .local: nil
            case .iCloudDrive(_, let folder): folder
            case .lost: nil
            }
        }

        /// The URL the grant is on, which is never a child of it.
        var scope: URL? {
            if case .iCloudDrive(let picked, _) = self { return picked }
            return nil
        }
    }

    /// Where the vault folder is. Read from the bookmark, which is the home: no bookmark is this
    /// phone's own folder, one that resolves is iCloud Drive, one that does not is `lost`.
    private(set) var home: Home = .local

    /// What the last move did, and what it left behind. A source that would not empty after the
    /// commit is reported here and never rolled back, since the home has moved.
    private(set) var stranded: Stranded?
    /// A move in flight, or one getting ready to begin, and the last one to fail. The settings screen
    /// reads both.
    var isMoving: Bool { moving || preparing }
    private var moving = false
    private var preparing = false
    private(set) var moveError: String?
    /// What the last warm-up of an iCloud Drive folder asked for and got.
    private(set) var lastDownloads: VaultDownloads.Report?

    struct Stranded: Equatable {
        /// The app's own folder, the only one a move empties: other devices work in one in iCloud Drive.
        var folder: URL
        /// Files the move carried and could not take away — never a name it skipped on purpose,
        /// which was the person's and is not the memory's to remove.
        var names: [String]
    }

    /// Whether the person signed out of Claude here and has not signed in since. Kept across launches.
    private(set) var signedOut: Bool
    /// The folder in iCloud Drive the person's other devices keep the memory in, while this one is
    /// not in it.
    private(set) var elsewhere: VaultPlace?
    /// The person's other devices that could hold the memory, asked for while it is on this one alone.
    private(set) var others: [String] = []
    /// The offers the person has answered, each once.
    private var answered: Set<String>
    /// What was kept of two devices' edits of one file at once, by this launch.
    private(set) var conflicts: [VaultPath] = []

    /// The look the vault's own `look.json` makes, read after every pass that reached the end of
    /// itself, and the compiled look until one says otherwise. The app hands it to the
    /// environment, so a document the mind wrote is drawn from the next sync with no relaunch.
    private(set) var look = Look()
    /// What that read found, for the diagnostics `look` row: the file's state and every field it
    /// named and did not get.
    private(set) var lookReading = LookDocument.Reading(look: Look())
    /// The places the vault's own `places.json` names, read where and when the look is, for
    /// `topo location`; none until a pass has read one.
    private(set) var places = PlacesDocument.Reading()

    /// The Things under `things/` (`docs/things.md`), read on both sides of each sync, so a pass
    /// iCloud does not answer still draws what this phone holds.
    private(set) var things: [Thing] = []
    /// What the Things' pages saved and the folder does not hold yet, by its `data.json`.
    private var keeps: [VaultPath: Keep] = [:]
    /// The write of them in flight, one at a time, and how many have landed.
    private var keeping: Task<Void, Never>?
    private var landed = 0
    /// The sync that carries them to the store, when one is on its way.
    private var carrying: Task<Void, Never>?

    private struct Keep {
        /// Which it is: a write that lands is told by this whether its save is still the one
        /// waiting, since a login that ended let go of it and the next may have one of its own. The
        /// login's epoch moves before a sign-out has let go of anything, and a save written then
        /// is still in the file.
        let id = UUID()
        /// What the file must still hold: the text the first of these saves was made from.
        var base: String?
        /// The newest save.
        var text: String
        var at = Date()
        /// Who is waiting to hear, in the order they saved.
        var answers: [(Kept) -> Void]
    }

    /// What became of a page's save.
    enum Kept: Equatable {
        /// It is in the file.
        case kept
        /// It was made from something older than what is there, which is this (nil: nothing).
        case stands(String?)
        /// There is no such Thing here any more.
        case gone
    }

    /// What the last sync did, for the diagnostics screen.
    private(set) var lastReport: VaultMirror.Report?
    /// When a sync last finished without an error.
    private(set) var lastSync: Date?
    /// The last sync to fail, and what it said. A failure is left here and retried on the next
    /// cue; the mirror refuses to act on a partial read, so nothing was half-applied.
    private(set) var lastError: Failure?
    /// How many passes have run, and how many callers have asked for one. A test reads both to
    /// see that requests coalesce: three asks over one pass leave `requests` at three and
    /// `passes` at two.
    private(set) var passes = 0
    private(set) var requests = 0

    struct Failure: Equatable {
        var at: Date
        var message: String
    }

    private let store: MemoryStore
    private let device: DeviceID
    private let defaults: UserDefaults?
    private let devices: @Sendable () async throws -> [Device]
    private let versions: @Sendable (URL) -> [ConflictVersion]
    private let bookmarks: any VaultBookmarkStore
    private let ubiquityRoot: URL?
    private let isUbiquitous: @Sendable (URL) -> Bool
    private let warm: @Sendable (URL) async -> VaultDownloads.Report
    /// The same for a folder about to be moved into or out of, whose every file has to be here.
    private let fetch: @Sendable (URL) async -> VaultDownloads.Report
    private let ensureZone: @Sendable () async throws -> Void
    private let now: @Sendable () -> Date
    private var mirror: VaultMirror?
    /// The folder the mirror and the presenter were made for. A home that has moved is a mirror
    /// and a presenter made again, since both are about one folder.
    private var mirrorFolder: URL?
    private var presenter: VaultPresenter?
    /// Set while a move is running: every cue answers with no pass, because the folder the pass
    /// would run against is the one being carried.
    private var paused = false
    /// Who is waiting for the move in flight. A sign-out during a move has to wait it out before
    /// it takes anything away: its cleanup clears the bookmark and removes the folder, and doing
    /// either between the copy and the commit is a move committing a home the sign-out has just
    /// dropped.
    private var moveWaiters: [CheckedContinuation<Void, Never>] = []
    /// The other writer into the folder, the guest's turns, which a move holds off while it
    /// carries the folder (`MemoryTurns`, which `TopoApp` sets).
    weak var writer: (any VaultWriter)?
    private var zoneReady = false
    private var running: Task<Void, Never>?
    /// A pass a sign-out cancelled, still winding down. Nothing new touches the folder until
    /// it has stopped: a sign-in landing in that moment would otherwise have its first sync
    /// running beside the old one, over the same folder.
    private var stopping: Task<Void, Never>?
    private var queued = false
    /// Advanced by a sign-out and by every pass that begins, so anything left over from before
    /// — a report whose database call has only now returned, a sign-out's folder cleanup that
    /// waited for it — can tell that it is no longer the newest thing to have happened. The
    /// mirror's own cancellation is what stops a stale pass writing to disk; this is what stops
    /// it writing to the screen, and stops one login's cleanup taking away the next one's
    /// folder.
    private var generation = 0
    /// The place this launch has said the folder is in, when the record was last asked, and whether
    /// the person has chosen a place that is not said yet (`sayPlace`).
    private var placeSaid: VaultPlace?
    private var placeAsked = Date.distantPast
    private var placeChosen: Bool { didSet { defaults?.set(placeChosen, forKey: Self.chosenKey) } }
    /// The setting as this device last heard it, which is what a choice made here is made over.
    private var placeSeen: VaultPlace? { didSet { defaults?.set(placeSeen?.url, forKey: Self.seenKey) } }
    /// Advanced as the home moves and at a sign-out, so an answer about the one before is dropped.
    private var homes = 0
    /// Whether the memory is set to Topo's own storage while this device is in a folder.
    private var follows = false
    /// Offers to join put off until the next launch: the setting stands, so it is asked again.
    private var putOff: Set<String> = []
    @ObservationIgnored private var placing: Task<Void, Never>?
    /// The folder whose cut-off writes have been taken away by this launch.
    private var swept: URL?
    /// Why it could not be said, for the diagnostics row: a Mac then goes on working in the old folder.
    private var placeError: String?
    /// Where the guest's agents are, on a device that has a guest, and when what they wrote was
    /// last kept.
    @ObservationIgnored var agents: ThingAgents? { didSet { work.agents = agents } }
    /// Which Things have an agent at work, and which had one.
    @ObservationIgnored let work = ThingWork()
    @ObservationIgnored private var agentsKept = Date.distantPast
    /// The keys the Things were given, on a device that has them, for a deleted one's to go too.
    @ObservationIgnored var keys: ThingKeys?
    /// The names of the deleted Things, as the folder tells of them. Those this device has taken the keys
    /// and the guest's transcripts of are kept across launches.
    @ObservationIgnored private var deletions: Set<String> = []
    @ObservationIgnored var defaults: UserDefaults = .standard
    private static let tidiedKey = "things.deletionsTidied"
    /// The login the memory is held under: a retry of the old copy's removal that lands after
    /// it ended keeps nothing (`removeStranded`).
    private let login: LoginLife
    /// What `removeStranded` runs over the old copy; a test parks it to put a sign-out under it.
    @ObservationIgnored var emptyAgain: @Sendable (URL, [String]) async throws -> [String] = {
        try await VaultMigration.emptyAgain($0, of: $1)
    }

    init(directory: URL, store: MemoryStore, device: DeviceID = DeviceIdentity.current,
         defaults: UserDefaults? = nil,
         devices: @escaping @Sendable () async throws -> [Device] = { [] },
         versions: @escaping @Sendable (URL) -> [ConflictVersion] = ConflictVersion.unresolved,
         bookmarks: any VaultBookmarkStore = KeychainBookmarkStore(),
         ubiquityRoot: URL? = VaultHome.ubiquityRoot(),
         isUbiquitous: @escaping @Sendable (URL) -> Bool = VaultHome.isUbiquitous,
         warm: @escaping @Sendable (URL) async -> VaultDownloads.Report = { await VaultDownloads.warm($0) },
         fetch: @escaping @Sendable (URL) async -> VaultDownloads.Report = { await VaultDownloads.warm($0, timeout: .seconds(60), baseline: true) },
         ensureZone: @escaping @Sendable () async throws -> Void = { try await TopoCloudKit.ensureZone() },
         now: @escaping @Sendable () -> Date = { Date() }, login: LoginLife = .shared) {
        self.localDirectory = directory
        self.store = store
        self.device = device
        self.defaults = defaults
        self.devices = devices
        self.versions = versions
        self.fetch = fetch
        // Kept across launches: until it is said, the other devices are still in the place before.
        placeChosen = defaults?.bool(forKey: Self.chosenKey) ?? false
        signedOut = defaults?.bool(forKey: Self.signedOutKey) ?? false
        placeSeen = defaults?.string(forKey: Self.seenKey).flatMap(VaultPlace.init(url:))
        // The second is the one offer an earlier build made.
        answered = Set(defaults?.stringArray(forKey: Self.answeredKey) ?? [])
            .union(defaults?.bool(forKey: "memoryOfferAnswered") == true ? [Offer.obsidian.key] : [])
        self.bookmarks = bookmarks
        self.ubiquityRoot = ubiquityRoot
        self.isUbiquitous = isUbiquitous
        self.warm = warm
        self.ensureZone = ensureZone
        self.now = now
        self.login = login
        home = readHome()
        login.onEnd { [weak self] in self?.letGoOfThings() }
    }

    /// The app's memory: the folder Files shows or the one the person picked, over the same
    /// record database the harness uses (`AppRecords` in the app) and under the same device identity.
    static func standard(database: any RecordDatabase, ensureZone: @escaping @Sendable () async throws -> Void) -> Memory {
        Memory(directory: Memory.standardDirectory, store: MemoryStore(database: database), defaults: .standard,
               devices: { try await DeviceDirectory(database: database).all() }, ensureZone: ensureZone)
    }

    private static let signedOutKey = "memorySignedOut"
    private static let answeredKey = "memoryOffersAnswered"
    private static let chosenKey = "memoryPlaceChosen"
    private static let seenKey = "memoryPlaceSeen"

    static var standardDirectory: URL {
        let documents = (try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true))
            ?? URL.documentsDirectory
        return documents.appending(path: "Vault", directoryHint: .isDirectory)
    }

    /// Brings the folder and the store into step, and returns once a pass that began no earlier
    /// than this call has finished. One at a time: a call arriving during a pass asks for one
    /// more after it, and however many arrive they ask for the same one.
    func sync() async {
        let asked = generation
        // A move has the folder open under a coordinated write of its own, and the home is about
        // to be somewhere else, so there is nothing here for a pass to run against.
        guard !paused else { return }
        guard !signedOut else {
            // A cue can reach a phone after a sign-out, and nothing of the memory belongs on one. A
            // folder a sign-out did not get to the end of goes here instead of filling up.
            await removeFolder()
            return
        }
        requests += 1
        // Whatever a sign-out cancelled is still stopping; wait it out rather than start a
        // second sync over one folder.
        while let winding = stopping {
            await winding.value
            if stopping == winding { stopping = nil }
        }
        // That wait is as long as the pass it waits for, and a sign-out can happen twice in
        // it: one that found no pass to cancel left its cleanup to whatever woke next. So the
        // door is checked again here, after every wait and before anything is made.
        guard !signedOut else {
            await removeFolder()
            return
        }
        guard !paused else { return }
        guard generation == asked else {
            // Something moved under this request while it waited. A sign-out's own cleanup
            // owns the folder now; a pass another cue began answers this request too, and is
            // asked for one more after it — and waited for, since this call answers only when
            // a pass no earlier than it has finished.
            if let running {
                queued = true
                await running.value
            }
            return
        }
        if let running {
            queued = true
            await running.value
            return
        }
        let task = Task { @MainActor in await self.drain() }
        running = task
        await task.value
    }

    private func drain() async {
        repeat {
            queued = false
            await onePass()
        } while queued
        running = nil
    }

    private func onePass() async {
        passes += 1
        // A pass beginning is this device's memory in use, which changes hands
        // as much as a sign-out does: a cleanup left over from before this pass takes nothing
        // away, and a report from before it reaches nothing.
        generation += 1
        let mine = generation
        // Read afresh every pass: the home moves, and a bookmark that resolved at launch is one
        // iCloud Drive can have stopped honouring since.
        home = readHome()
        if case .lost(let why) = home {
            // Nothing runs against a folder that cannot be reached. Not an empty one either: a
            // pass against the local folder here would fill this phone with a memory the person
            // asked to keep somewhere else.
            lastError = Failure(at: now(), message: "the memory's folder cannot be reached: \(why)")
            sayPlaceBeside()
            return
        }
        let folder = home.folder ?? localDirectory
        // The grant is on the folder the person picked, never on a child of it, and it is held
        // for the whole pass: the mirror opens, reads and writes files inside it throughout.
        // A false answer is not read as a refusal — it is also what a URL that needs no scope
        // says — so what a grant that has really gone costs is the read failing below, which is
        // where it is reported.
        let scoped = home.scope?.startAccessingSecurityScopedResource() == true
        defer { if scoped, let scope = home.scope { scope.stopAccessingSecurityScopedResource() } }
        do {
            let mirror = vault(at: folder)
            // Before the store is asked for anything: a Thing works with no network.
            await writeKeeps()
            await readThings(from: mirror, generation: mine)
            if home.scope != nil {
                // The record is iCloud's to answer, and nothing in the folder waits for it.
                sayPlaceBeside()
                // Never made here: one that is not there has not arrived, or was deleted on another
                // device, and an empty one in its place would be the memory gone.
                guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { throw SharedFolder.missing }
                if swept != folder {
                    try await mirror.sweep()
                    swept = folder
                }
                // What iCloud Drive has taken off this device, or has something newer of, is asked
                // for before it is read; what has not arrived by the bound is left for the next pass.
                let downloads = await warm(folder)
                guard mine == generation else { return }
                lastDownloads = downloads.isEmpty ? nil : downloads
                lastReport = nil
            } else {
                if !zoneReady {
                    try await ensureZone()
                    zoneReady = true
                }
                // Before the sync, which can fail for as long as a record is damaged. A choice is
                // said after one instead: the other devices leave the folder as they hear it, and
                // fill from the store, which has to hold what the folder held.
                if !placeChosen { await sayPlace() }
                lastDownloads = nil
                let report = try await mirror.sync()
                guard mine == generation else { return }
                lastReport = report
                if placeChosen { await sayPlace() }
                guard mine == generation else { return }
            }
            lastSync = now()
            lastError = nil
            // After the sync and not during it: the document is a file of the vault's like any
            // other, so it is read through the mirror's own coordination, and a second coordinated
            // access of this folder taken while the sync still holds one is two accessors of it
            // from one process. The grant, where there is one, is the pass's and still held.
            await readLook(from: mirror, generation: mine)
            await readPlaces(from: mirror, generation: mine)
            await writeKeeps(settled: true)
            await readThings(from: mirror, generation: mine)
            if let agents, mine == generation, now().timeIntervalSince(agentsKept) >= ThingAgents.quiet {
                agentsKept = now()
                let refused = await agents.keep(for: Set(things.map(\.slug)).subtracting(deletions), in: mirror, now: now())
                if !refused.isEmpty { TopoLog(.cloud).notice("agents not kept: \(refused.joined(separator: "; "))") }
                var kept: [String: ThingAgent] = [:]
                for thing in things { kept[thing.slug] = try? await mirror.agents(of: thing.slug).first }
                guard mine == generation else { return }
                if work.kept != kept { work.kept = kept }
            }
            // Last, so a version that cannot be read holds back nothing above.
            if home.scope != nil, mine == generation {
                let settled = try await mirror.settleConflicts(versions)
                guard mine == generation else { return }
                conflicts += settled.kept
                if let left = settled.complaint { lastError = Failure(at: now(), message: left) }
            }
        } catch is CancellationError {
            // Sign-out, or the screen going. The pass stopped at the last thing it did and
            // did nothing after it, and nobody is waiting on what it was going to do, so
            // there is nothing here to tell anyone.
        } catch {
            guard mine == generation else { return }
            lastError = Failure(at: now(), message: Self.describe(error))
        }
    }

    enum SharedFolder: Error { case missing }

    /// Says where the memory is when the person has chosen it here, and otherwise hears what is set for
    /// all their devices (`MemoryStore.setPlace`): at each move, once a launch and at most once a
    /// minute after. One that cannot be said is said by a later pass, and costs this one nothing.
    private func sayPlace() async {
        let place: VaultPlace? = switch home {
        case .local: .phone
        case .iCloudDrive(_, let folder): VaultHome.place(of: folder, ubiquityRoot: ubiquityRoot)
        case .lost: nil
        }
        let at = now()
        guard placeChosen || place != placeSaid || at.timeIntervalSince(placeAsked) >= 60 else { return }
        placeAsked = at
        let mine = homes, chosen = placeChosen
        do {
            if !zoneReady {
                try await ensureZone()
                zoneReady = true
            }
            let stands = if let place { try await store.setPlace(place, by: device, chosen: chosen, over: chosen ? placeSeen : nil) } else { try await store.place() }
            var beside: [Device] = []
            if place == .phone, stands == .phone { beside = try await devices() }
            let back = try await place == nil && stands == .phone ? store.isInTopoByChoice() : place != .phone && stands == .phone
            guard mine == homes else { return }
            (placeSaid, placeError, placeChosen, placeSeen) = (place, nil, false, stands)
            elsewhere = stands == .phone || stands == place ? nil : stands
            follows = back
            // A watch and a television hold no memory, and a device not opened for a month is one put away.
            others = beside.filter { $0.id != device && [.mac, .phone, .pad].contains($0.kind) && at.timeIntervalSince($0.seenAt) < 30 * 86400 }.map(\.name)
        } catch {
            guard mine == homes else { return }
            placeError = Self.describe(error)
        }
    }

    /// The same with nobody waiting for iCloud's answer.
    private func sayPlaceBeside() {
        guard placing == nil else { return }
        placing = Task {
            await sayPlace()
            placing = nil
            await follow()
        }
    }

    /// Goes back to Topo's own storage as the person chose on another device, with what this one has of
    /// the folder: something can have been written there after that device took its copy.
    private func follow() async {
        guard follows, !placeChosen, !signedOut, !isMoving else { return }
        await comeHome(choosing: false)
    }

    /// The look the vault holds, read where every other file of it is read: inside the mirror's
    /// coordination, from the folder this pass ran against, whichever home that is. A file that
    /// cannot be read at all is the compiled look with the reason on the diagnostics row, never a
    /// half-read one — the mirror refuses a partial read in either direction, and a look is no
    /// different.
    ///
    /// A pass that has been superseded writes nothing: the read is a round trip through a
    /// coordination somebody else can hold for as long as they like, and a sign-out in that
    /// window is a login this look does not belong to.
    private func readLook(from mirror: VaultMirror, generation mine: Int) async {
        guard let path = VaultPath(LookDocument.name) else { return }
        let reading: LookDocument.Reading
        do {
            switch try await mirror.contents(at: path) {
            case .text(let text): reading = LookDocument.read(text)
            case .missing: reading = LookDocument.read(nil)
            case .blocked(let why): reading = LookDocument.Reading(look: Look(), state: .unreadable(why))
            }
        } catch is CancellationError {
            return
        } catch {
            reading = LookDocument.Reading(look: Look(), state: .unreadable("could not be read: \(error)"))
        }
        guard mine == generation else { return }
        lookReading = reading
        look = reading.look
    }

    /// The places the vault holds, read as the look is: through the mirror's coordination, after
    /// the pass, and written by no pass that has been superseded. A file that cannot be read is no
    /// places and the reason.
    private func readPlaces(from mirror: VaultMirror, generation mine: Int) async {
        guard let path = VaultPath(PlacesDocument.name) else { return }
        let reading: PlacesDocument.Reading
        do {
            switch try await mirror.contents(at: path) {
            case .text(let text): reading = PlacesDocument.read(text)
            case .missing: reading = PlacesDocument.read(nil)
            case .blocked(let why): reading = PlacesDocument.Reading(unreadable: why)
            }
        } catch is CancellationError {
            return
        } catch {
            reading = PlacesDocument.Reading(unreadable: "could not be read: \(error)")
        }
        guard mine == generation else { return }
        places = reading
    }

    /// Keeps what a Thing's page saved, when `read`, the text the page made it from (nil: nothing
    /// was there), is still what the Thing holds. It is drawn from at once and written at once,
    /// whatever a pass is waiting on, and `answer` is called when it is in the file or never will
    /// be: a save the folder cannot take yet waits for the next pass.
    func keep(_ text: String, over read: String?, for slug: String, answer: @escaping (Kept) -> Void) {
        guard !signedOut, let at = things.firstIndex(where: { $0.slug == slug }),
              let path = VaultPath("\(Thing.folder)/\(slug)/\(Thing.data)") else { return answer(.gone) }
        let holds = things[at].files[Thing.data]
        guard holds == read else {
            TopoLog(.tools).notice("a Thing's save was refused: it was made from \(read == nil ? "nothing read" : "an older version")")
            return answer(.stands(holds))
        }
        if var pending = keeps[path] {
            (pending.text, pending.at) = (text, Date())
            pending.answers.append(answer)
            keeps[path] = pending
        } else {
            // One that changes nothing is held against the file like any other: the snapshot can be
            // behind an edit the page has to be handed.
            keeps[path] = Keep(base: read, text: text, answers: [answer])
        }
        things[at].files[Thing.data] = text
        // In its place on the shelf now, and not a moment after the person is back there.
        things[at].changed = Date()
        things.sort(by: Thing.isBefore)
        Task {
            await writeKeeps()
            carryKeeps()
        }
    }

    /// Writes what the pages saved, once any write in flight is done. `settled` is after a sync
    /// that reached its end, when a file that is not there is one somebody took away; before one
    /// it may be a home the memory has only just moved to.
    private func writeKeeps(settled: Bool = false) async {
        while let out = keeping { await wrote(out) }
        guard !keeps.isEmpty else { return }
        let task = Task { await drainKeeps(settled: settled) }
        keeping = task
        await wrote(task)
    }

    /// Waits out a write and clears it. Whoever is waiting clears it, or one that resumed first
    /// would find a finished write still standing.
    private func wrote(_ write: Task<Void, Never>) async {
        await write.value
        if keeping == write { keeping = nil }
    }

    /// Each save is written only while its file still holds what the page had read: an edit that
    /// landed meanwhile, the mind's or another device's, stands, and the page is handed it.
    private func drainKeeps(settled: Bool) async {
        var waiting: Set<VaultPath> = []
        while let (path, keep) = keeps.first(where: { !waiting.contains($0.key) }) {
            // A folder being carried, or one that cannot be reached, takes nothing: the pass that
            // follows either writes these.
            guard !paused, !signedOut else { return }
            if case .lost = home { return }
            let scoped = home.scope?.startAccessingSecurityScopedResource() == true
            let scope = home.scope
            let outcome = try? await vault(at: home.folder ?? localDirectory).replace(path, expecting: keep.base, with: keep.text)
            if scoped { scope?.stopAccessingSecurityScopedResource() }
            guard var now = keeps[path], now.id == keep.id else { return }
            switch outcome {
            case .written:
                landed += 1
                let heard = now.answers.prefix(keep.answers.count)
                now.answers.removeFirst(heard.count)
                now.base = keep.text
                // One saved during the write stands, over what this wrote.
                keeps[path] = now.answers.isEmpty ? nil : now
                for answer in heard { answer(.kept) }
            case .changed(let current) where current != nil || settled:
                landed += 1
                keeps[path] = nil
                if let at = things.firstIndex(where: { path.components[1] == $0.slug }) { things[at].files[Thing.data] = current }
                TopoLog(.tools).notice("a Thing's save was not written: its file \(current == nil ? "is gone" : "changed")")
                for answer in now.answers { answer(.stands(current)) }
            default:
                waiting.insert(path)
            }
        }
    }

    /// Syncs once for however many saves a moment brings, and only when no pass is running: a pass
    /// asked for during one is run before anybody waiting on that one is let go, so a page that
    /// keeps saving would hold up a turn.
    private func carryKeeps() {
        guard carrying == nil else { return }
        carrying = Task {
            try? await Task.sleep(for: .seconds(1))
            while let running { await running.value }
            carrying = nil
            await sync()
        }
    }

    /// Lets go of the Things and of what their pages are waiting to hear, and answers the write
    /// that was out, which has been told to stop and which the next login's first save waits for.
    @discardableResult
    private func letGoOfThings() -> Task<Void, Never>? {
        let out = keeping
        out?.cancel()
        things = []
        work.forget()
        let answers = keeps.values.flatMap(\.answers)
        keeps = [:]
        for answer in answers { answer(.gone) }
        return out
    }

    /// The Things the vault holds, read as the look is, by no pass that has been superseded. A
    /// read that fails leaves the ones already drawn, and a file that is there and cannot be read,
    /// one iCloud Drive has taken off this device, leaves what was read of it before.
    private func readThings(from mirror: VaultMirror, generation mine: Int) async {
        guard let folder = VaultPath(Thing.folder) else { return }
        var texts: [VaultPath: String], unreadable: Set<VaultPath>, others: [VaultPath: String], changed: [VaultPath: Date], before: Int
        repeat {
            // A save that landed while this read was out is newer than what it read.
            before = landed
            guard let read = try? await mirror.texts(under: folder), mine == generation, !signedOut else { return }
            (texts, unreadable, others, changed) = read
        } while before != landed
        for thing in things {
            for (name, text) in thing.files {
                // One that is no text now is not read as the text it was.
                guard let path = VaultPath("\(Thing.folder)/\(thing.slug)/\(name)"), unreadable.contains(path), others[path] == nil else { continue }
                texts[path] = text
            }
            for (name, stamp) in thing.others {
                guard let path = VaultPath("\(Thing.folder)/\(thing.slug)/\(name)"), unreadable.contains(path), others[path] == nil else { continue }
                others[path] = stamp
            }
        }
        for slug in deletions {
            guard let path = ThingDeletion.path(of: slug), unreadable.contains(path), others[path] == nil else { continue }
            texts[path] = ThingDeletion.text
        }
        // And one still on its way is newer than both.
        for (path, keep) in keeps where texts.keys.contains(where: { $0.components.starts(with: path.components.dropLast()) }) {
            texts[path] = keep.text
            // Its place on the shelf goes with it.
            changed[path] = max(changed[path] ?? .distantPast, keep.at)
        }
        let read = Thing.read(texts, unreadable: unreadable, others: others, changed: changed)
        if read != things { things = read }
        deletions = ThingDeletion.read(texts)
        await tidyDeletions()
    }

    /// Deletes a Thing for good, and says why it was not; nil is done. It is off the shelf at once, with no
    /// network too. One deleted already is deleted again, with what has come back under its name unseen.
    func deleteThing(_ slug: String) async -> String? {
        guard things.contains(where: { $0.slug == slug }) || deletions.contains(slug) else { return "there is no Thing named \(slug)" }
        guard Thing.isSlug(slug) else { return "its folder's name is no Thing's, so it can only be deleted in Files" }
        // Its next write would be the start of another Thing.
        guard await !work.isAtWork(on: slug) else { return "an agent is at work on it; stop that first, or wait until it is done" }
        let out = things.filter { $0.slug == slug }
        things.removeAll { $0.slug == slug }
        // A read that is out has it still, and so has one that began while it went.
        landed += 1
        guard await writing({ try await $0.deleteThing(slug) }) == true else {
            if !signedOut, !things.contains(where: { $0.slug == slug }) { things = (things + out).sorted(by: Thing.isBefore) }
            return "the memory's folder cannot be written to now"
        }
        landed += 1
        // A read that ended while it went put it back.
        things.removeAll { $0.slug == slug }
        // A page's saves go with it: one made since finds no Thing.
        for path in keeps.keys where path.components.dropLast() == ["\(Thing.folder)", slug] {
            for answer in keeps.removeValue(forKey: path)?.answers ?? [] { answer(.gone) }
        }
        deletions.insert(slug)
        retidy(slug)
        await tidyDeletions()
        carryKeeps()
        return nil
    }

    /// Takes the keys and the guest's transcripts of each deleted Thing, once; what is refused is tried at
    /// the next pass.
    private func tidyDeletions() async {
        for slug in deletions where !(defaults.stringArray(forKey: Self.tidiedKey) ?? []).contains(slug) {
            work.forget(slug)
            var isLeft = false
            do { try keys?.take(of: slug) } catch {
                isLeft = true
                TopoLog(.tools).notice("a deleted Thing's keys were not all taken: \(error)")
            }
            do { if let agents { try await Task.detached { try agents.forget(slug) }.value } } catch {
                isLeft = true
                TopoLog(.tools).notice("a deleted Thing's transcripts were not all taken: \(error)")
            }
            if !isLeft { defaults.set((defaults.stringArray(forKey: Self.tidiedKey) ?? []).filter { deletions.contains($0) } + [slug], forKey: Self.tidiedKey) }
        }
    }

    /// One under a deleted name was deleted in its turn.
    private func retidy(_ slug: String) {
        defaults.set((defaults.stringArray(forKey: Self.tidiedKey) ?? []).filter { $0 != slug }, forKey: Self.tidiedKey)
    }

    /// Pins a Thing or puts it away, or takes either back, and says whether it was kept. It is on
    /// the shelf at once, and a sync carries it as it does a page's save.
    func place(_ slug: String, pinned: Bool? = nil, archived: Bool? = nil) async -> Bool {
        guard let path = VaultPath("\(Thing.folder)/\(slug)/\(Thing.shelf)") else { return false }
        // Another device's, come in meanwhile, is taken and written over once.
        for _ in 0..<2 {
            guard let thing = things.first(where: { $0.slug == slug }) else { return false }
            let holds = thing.files[Thing.shelf]
            // A page can have a file of that name that is its own.
            guard holds == nil || Thing.place(from: holds) != nil else { return false }
            let text = Thing.placed(pinned: pinned ?? thing.pinned, archived: archived ?? thing.archived)
            let outcome = await writing { try await $0.replace(path, expecting: holds, with: text) }
            let stands: String?
            switch outcome {
            case .written: stands = text
            case .changed(let current): stands = current
            default: return false
            }
            landed += 1
            guard let at = things.firstIndex(where: { $0.slug == slug }) else { return outcome == .written }
            things[at].files[Thing.shelf] = stands
            (things[at].pinned, things[at].archived) = Thing.place(from: stands) ?? (false, false)
            things.sort(by: Thing.isBefore)
            if outcome == .written {
                carryKeeps()
                return true
            }
        }
        return false
    }

    /// A write of the app's own to the memory's folder, in turn with the pages' saves, so that a
    /// move of the folder and a login's end wait for it as for them. The end of the login it was
    /// asked under calls it off; asked with none, as the memory can be, it has no login's end to fear.
    private func writing<T: Sendable>(_ write: @escaping @Sendable (VaultMirror) async throws -> T) async -> T? {
        let asked = login.epoch, under = asked.isCurrent
        while let out = keeping { await wrote(out) }
        guard !under || asked.isCurrent else { return nil }
        let done = Written<T>()
        let task = Task { done.value = await reading(write) }
        keeping = task
        await wrote(task)
        return done.value
    }

    private final class Written<T> { var value: T? }

    /// The agents whose transcripts a Thing holds, newest first; nil when the folder is out of reach.
    func agents(of slug: String) async -> [ThingAgent]? {
        await reading { try await $0.agents(of: slug) }
    }

    /// One of a Thing's files as it is, for its page.
    func file(_ name: String, of slug: String) async -> Data? {
        guard let path = VaultPath("\(Thing.folder)/\(slug)/\(name)") else { return nil }
        return await reading { try await $0.data(at: path, most: Thing.otherBytes) } ?? nil
    }

    func transcript(of agent: ThingAgent) async -> Data? {
        await reading { try await $0.transcript(of: agent) } ?? nil
    }

    private func reading<T: Sendable>(_ read: @Sendable (VaultMirror) async throws -> T) async -> T? {
        guard !paused else { return nil }
        let home = readHome()
        if case .lost = home { return nil }
        guard !signedOut else { return nil }
        let scoped = home.scope?.startAccessingSecurityScopedResource() == true
        defer { if scoped, let scope = home.scope { scope.stopAccessingSecurityScopedResource() } }
        return try? await read(vault(at: home.folder ?? localDirectory))
    }

    /// The mirror for a folder, made the first time that folder is the home, and the presenter
    /// held for as long as it is. An open-in-place folder asks its owner to stand as a presenter
    /// of it, which is how another app's coordinated write is announced to this process rather
    /// than landing underneath it.
    ///
    /// A home that has moved is a different folder, so both are made again: a mirror carries the
    /// baseline of the folder it was made for, and a presenter names one path.
    private func vault(at folder: URL) -> VaultMirror {
        if let mirror, mirrorFolder == folder { return mirror }
        dropPresenter()
        let presenter = VaultPresenter(url: folder)
        NSFileCoordinator.addFilePresenter(presenter)
        self.presenter = presenter
        let mirror = VaultMirror(directory: folder, store: store, device: device)
        self.mirror = mirror
        mirrorFolder = folder
        return mirror
    }

    private func dropPresenter() {
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            self.presenter = nil
        }
    }

    /// Sign-out. The mirror stops, the folder goes, and what the screen was showing about the
    /// memory goes with it.
    func forget() {
        signedOut = true
        defaults?.set(true, forKey: Self.signedOutKey)
        // The grant goes, so the next sign-in is asked for the folder again.
        answered = answered.filter { $0 == Offer.obsidian.key }
        defaults?.set(answered.sorted(), forKey: Self.answeredKey)
        homes += 1
        (elsewhere, others, conflicts, placeChosen, follows) = (nil, [], [], false, false)
        putOff = []
        generation += 1
        let generation = self.generation
        let running = self.running
        running?.cancel()
        self.running = nil
        // A sign-out with no pass of its own to stop still has one to wait out when an
        // earlier sign-out's is still stopping: taking that away would leave every request
        // parked behind it free to run as this sign-out's cleanup makes the folder go.
        let winding = running ?? stopping
        queued = false
        mirror = nil
        mirrorFolder = nil
        zoneReady = false
        placeSaid = nil
        placeError = nil
        placeAsked = .distantPast
        lastReport = nil
        lastSync = nil
        lastError = nil
        lastDownloads = nil
        stranded = nil
        moveError = nil
        // The look is the vault's, so it goes with the vault: a phone that is signed out draws
        // the compiled look and not the one the account it let go of was wearing.
        look = Look()
        lookReading = LookDocument.Reading(look: Look())
        places = PlacesDocument.Reading()
        let saving = letGoOfThings()
        dropPresenter()
        // After the pass in flight has stopped, never during it: a folder taken away mid-write
        // is one a half-finished pass puts back. And only while this is still the newest thing
        // that happened — a later sign-out has a cleanup of its own, and a pass begun under a
        // new login owns the folder now, so taking it away here would be one login deleting
        // the next one's memory.
        //
        // The cleanup is what everything else waits for, not the pass it waits for itself:
        // taking the folder away is a coordinated write with a wait of its own, and a request
        // let through in the middle of it would make the folder this is still deleting.
        stopping = Task { @MainActor [weak self] in
            _ = await winding?.value
            await saving?.value
            await self?.awaitMove()
            guard let self, self.generation == generation else { return }
            await self.removeFolder()
        }
    }

    /// A sign-in here, or a launch that finds one: the memory is kept again.
    func signedIn() {
        guard signedOut else { return }
        signedOut = false
        defaults?.set(false, forKey: Self.signedOutKey)
    }

    private func removeFolder() async {
        // The capability goes with the login: a signed-out phone keeps no handle on the person's
        // files. What it does not do is take away a folder in their own iCloud Drive — that is
        // their memory, in their iCloud, where a Mac of theirs opens it, and deleting it would be
        // this app throwing away the thing it was asked to keep. What goes is the copy in this
        // app's own container.
        try? bookmarks.clear()
        home = .local
        // A login found gone rather than ended here has let go of nothing yet.
        await letGoOfThings()?.value
        do {
            try await VaultMirror.removeFolder(at: localDirectory)
            lastError = nil
        } catch {
            // A folder that would not go is a phone that signed out and still holds the
            // person's memory. Nothing is shown for it there and then — a signed-out phone
            // shows the sign-in screen, which has no diagnostics — so it is recorded here: the
            // next cue that finds no login tries the removal again, and until one succeeds the
            // failure is what the diagnostics memory row says on the next sign-in.
            lastError = Failure(at: now(), message: Self.describe(error))
        }
    }

    // MARK: Where the vault lives

    /// The home as the kept bookmark resolves it, now. No bookmark is this phone's own folder; a
    /// bookmark that will not resolve, or resolves somewhere Obsidian does not open a vault, is
    /// `lost` and stops every pass.
    ///
    /// The folder under a pick is derived rather than kept, by the rule that judged the pick: the
    /// bookmark is to what the person granted, and a grant of iCloud Drive itself is a vault at
    /// `Obsidian/<the mind's name>` under it.
    private func readHome() -> Home {
        let kept: Data?
        do {
            kept = try bookmarks.load()
        } catch {
            return .lost("the keychain refused the bookmark: \(error)")
        }
        guard let kept else { return .local }
        let resolved: VaultHome.Resolved
        do {
            resolved = try VaultHome.resolve(kept)
        } catch {
            return .lost("\(error)")
        }
        let started = resolved.url.startAccessingSecurityScopedResource()
        defer { if started { resolved.url.stopAccessingSecurityScopedResource() } }
        if resolved.stale {
            // A stale bookmark still resolves; what it asks for is to be made again from the URL
            // it resolved to, which keeps the grant across whatever moved the folder. A remake
            // that fails costs nothing this pass — the resolved URL is good — and is tried again
            // on the next one.
            if let fresh = try? VaultHome.remake(resolved.url) { try? bookmarks.save(fresh) }
        }
        switch VaultHome.judge(resolved.url, ubiquityRoot: ubiquityRoot, isUbiquitous: isUbiquitous) {
        case .success(let pick):
            return .iCloudDrive(picked: resolved.url,
                                folder: VaultHome.folder(for: pick, picked: resolved.url))
        case .failure(let refusal):
            return .lost(refusal.reason)
        }
    }

    /// How the settings row and the diagnostics row name the home.
    var homeSummary: String {
        switch home {
        case .local: "On this \(Self.thisDevice)"
        case .iCloudDrive(_, let folder): VaultHome.describe(folder, ubiquityRoot: ubiquityRoot)
        case .lost(let why): "lost: \(why)"
        }
    }

    static let thisDevice = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"

    /// What the card above the composer asks. Not now is for good, but for `join`: the memory is set
    /// to that folder for every device, so this one asks again at its next launch.
    enum Offer: Equatable {
        /// The memory is set to this folder in iCloud Drive, and this device has not been given it.
        case join(VaultPlace)
        /// They have Topo on these too, and the memory is on this device alone.
        case share([String])
        /// A vault with more than a handful in it, on the one device they have.
        case obsidian

        var key: String {
            switch self {
            case .join(let place): "join \(place)"
            case .share: "share"
            case .obsidian: "obsidian"
            }
        }
    }

    static let offerThreshold = 5

    var offer: Offer? {
        guard !signedOut, !isMoving else { return nil }
        let offer: Offer
        if let elsewhere { offer = .join(elsewhere) }
        else if case .local = home, !others.isEmpty { offer = .share(others) }
        else if case .local = home, (lastReport?.files ?? 0) > Self.offerThreshold { offer = .obsidian }
        else { return nil }
        return answered.contains(offer.key) || putOff.contains(offer.key) ? nil : offer
    }

    func answer(_ offer: Offer) {
        // Asked about iCloud Drive once, they are not asked again for a lesser reason.
        answered.insert(Offer.obsidian.key)
        if case .join = offer { putOff.insert(offer.key) } else { answered.insert(offer.key) }
        defaults?.set(answered.sorted(), forKey: Self.answeredKey)
    }

    /// The folder the memory is set to, where `picked` is another: keeping it there changes the
    /// setting for every device, which takes the person's word.
    func parts(_ picked: URL) async -> VaultPlace? {
        let started = picked.startAccessingSecurityScopedResource()
        defer { if started { picked.stopAccessingSecurityScopedResource() } }
        guard case .success(let pick) = VaultHome.judge(picked, ubiquityRoot: ubiquityRoot, isUbiquitous: isUbiquitous) else { return nil }
        let place = VaultHome.place(of: VaultHome.folder(for: pick, picked: picked), ubiquityRoot: ubiquityRoot)
        let said = (try? await store.place()) ?? elsewhere
        if let said { placeSeen = said }
        guard let said, said != .phone, said != place else { return nil }
        return said
    }

    /// Moves the memory into a folder the person picked. Answers the reason it did not, or nil.
    ///
    /// The judgement comes first and changes nothing: the picker offers local storage and every
    /// installed provider beside iCloud Drive, and a folder that is not one Obsidian opens is
    /// refused with the home where it was.
    @discardableResult
    func keepInICloudDrive(_ picked: URL) async -> String? {
        let started = picked.startAccessingSecurityScopedResource()
        defer { if started { picked.stopAccessingSecurityScopedResource() } }
        let pick: VaultHome.Pick
        switch VaultHome.judge(picked, ubiquityRoot: ubiquityRoot, isUbiquitous: isUbiquitous) {
        case .success(let accepted): pick = accepted
        case .failure(let refusal):
            moveError = refusal.reason
            return refusal.reason
        }
        let bookmark: Data
        do {
            bookmark = try VaultHome.bookmark(for: picked)
        } catch {
            moveError = "the folder could not be kept: \(error)"
            return moveError
        }
        let destination = VaultHome.folder(for: pick, picked: picked)
        guard !isMoving else { return "a move is already running" }
        preparing = true
        defer { preparing = false }
        let began = homes
        // From wherever the memory is now, which is not always this phone: picking a second
        // folder while the memory already lives in a first one is a move between them, and one
        // that read the source off `localDirectory` would carry an empty folder and leave the
        // memory in the first.
        switch home {
        case .local:
            // Level with the store first, so that what another device wrote before it joined that
            // folder is not carried into it as this one's own.
            await sync()
            let level = lastError == nil && lastReport != nil
            if let away = await missing(from: destination, joining: true) { return refuse(away) }
            guard began == homes else { return refuse("the memory was signed out of here") }
            return await move(from: localDirectory, to: destination, emptying: true, level: level) { [bookmarks] in
                try bookmarks.save(bookmark)
            }
        case .iCloudDrive(let from, let folder):
            guard folder != destination else { return nil }
            let started = from.startAccessingSecurityScopedResource()
            defer { if started { from.stopAccessingSecurityScopedResource() } }
            // One that has gone has nothing to carry, as a lost one has not.
            guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return await take(bookmark, of: destination) }
            for folder in [folder, destination] {
                if let away = await missing(from: folder, joining: folder == destination) { return refuse(away) }
            }
            guard began == homes else { return refuse("the memory was signed out of here") }
            return await move(from: folder, to: destination, emptying: false) { [bookmarks] in
                try bookmarks.save(bookmark)
            }
        case .lost:
            // Nothing is carried out of a folder that cannot be reached: the memory is in the one
            // the person has just picked, or it is not there to be had.
            return await take(bookmark, of: destination)
        }
    }

    /// Makes a folder that holds the memory already the home, with nothing carried into it.
    private func take(_ bookmark: Data, of folder: URL) async -> String? {
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
            return refuse("there is no \(folder.lastPathComponent) folder there")
        }
        return await settle(choosing: true) { [bookmarks] in try bookmarks.save(bookmark) }
    }

    /// Changes the home with nothing carried. The guest's turns and the pass in flight are in the
    /// folder before, as in a move, and are waited out.
    private func settle(choosing: Bool = false, commit: () throws -> Void) async -> String? {
        let began = homes, pass = running
        paused = true
        await writer?.pause()
        queued = false
        await pass?.value
        await keeping?.value
        var refused: String?
        if began != homes { refused = refuse("the memory was signed out of here") } else {
            do {
                try commit()
                moveError = nil
                rehome()
                placeChosen = choosing
            } catch { refused = refuse("the keychain would not take the change: \(error)") }
        }
        paused = false
        writer?.resume()
        if let refused { return refused }
        await sync()
        return nil
    }

    private func refuse(_ why: String) -> String {
        moveError = why
        return why
    }

    /// Why a folder in iCloud Drive cannot be moved into or out of yet, once every file of it that is
    /// not on this device has been asked for: a file nobody here has seen is one nothing may be
    /// written over, or left behind.
    private func missing(from folder: URL, joining: Bool) async -> String? {
        let report = await fetch(folder)
        if !report.isEmpty, report.arrived.count < report.asked.count {
            return "iCloud has not brought all of that folder to this \(Self.thisDevice) yet (\(report.asked.count - report.arrived.count) to come). Leave Topo open and try again in a minute"
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        if names.isEmpty, !joining || elsewhere != nil && VaultHome.place(of: folder, ubiquityRoot: ubiquityRoot) == elsewhere {
            return "that folder is empty on this \(Self.thisDevice), and your memory is set to it. It may still be on its way; try again in a minute"
        }
        return nil
    }

    /// Lets go of what was held of the home before, once the bookmark says another.
    private func rehome() {
        homes += 1
        stranded = nil
        mirror = nil
        mirrorFolder = nil
        dropPresenter()
        home = readHome()
        (elsewhere, others, conflicts, placeAsked, follows) = (nil, [], [], .distantPast, false)
        lastReport = nil
        lastSync = nil
        lastError = nil
        lastDownloads = nil
    }

    /// Brings a copy of the memory back into the app's own container, with the baseline, from which
    /// the mirror goes on, and sets that for every device: each goes back to Topo's own storage once
    /// this one's copy is in the store (`follow`). The folder in iCloud Drive keeps what it holds.
    @discardableResult
    func keepOnThisPhone() async -> String? { await comeHome(choosing: true) }

    /// `choosing` is the person's choice here, which sets it for every device; without it this one
    /// device goes back.
    @discardableResult
    private func comeHome(choosing: Bool) async -> String? {
        switch home {
        case .local:
            // Set to a folder this device has not been given, which can be one that is gone for good.
            guard choosing, elsewhere != nil, !isMoving else { return nil }
            placeChosen = true
            await sync()
            return nil
        case .iCloudDrive(let picked, let folder):
            let started = picked.startAccessingSecurityScopedResource()
            defer { if started { picked.stopAccessingSecurityScopedResource() } }
            guard !isMoving else { return "a move is already running" }
            preparing = true
            defer { preparing = false }
            let began = homes
            // One that has gone has nothing to carry, and is no reason to change every device's.
            guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
                return await settle { [bookmarks] in try bookmarks.clear() }
            }
            if let away = await missing(from: folder, joining: false) { return refuse(away) }
            guard began == homes else { return refuse("the memory was signed out of here") }
            return await move(from: folder, to: localDirectory, emptying: false, level: true, choosing: choosing) { [bookmarks] in
                try bookmarks.clear()
            }
        case .lost:
            // A lost home is the one way back that carries nothing: there is no folder to read,
            // which is what lost means. Dropping the bookmark is the whole of it, and the pass
            // that follows fills this phone's folder from the store, which has the memory as it was
            // when it went to iCloud Drive. Whatever is in the folder that could not be reached is
            // there still, and the record goes on saying so.
            guard !isMoving else { return "a move is already running" }
            preparing = true
            defer { preparing = false }
            return await settle { [bookmarks] in try bookmarks.clear() }
        }
    }

    /// The move, either way. The mirror is stopped and every cue answers with no pass until it is
    /// over, the writer is held off from before the first file is read until the home has moved or
    /// the move has failed, the folders are carried under one coordinated write, and the commit is
    /// `commit` — the one write that says where the vault is.
    ///
    /// `emptying` takes what was carried out of the source, which only the app's own folder is.
    private func move(from source: URL, to destination: URL, emptying: Bool, level: Bool = false, choosing: Bool = true,
                      commit: @escaping @Sendable () throws -> Void) async -> String? {
        guard !moving else { return "a move is already running" }
        // An earlier sign-out's cleanup, before this begins: one during it waits for this to end, so
        // nothing after here may wait for it.
        let began = homes
        while let winding = stopping {
            await winding.value
            if stopping == winding { stopping = nil }
        }
        guard began == homes else { return refuse("the memory was signed out of here") }
        let pass = running
        moving = true
        paused = true
        moveError = nil
        defer { endMove() }
        // A guest turn writes through a mount of the folder the home names when the turn is sent,
        // so one still running when the copy began would write into a folder the move is leaving
        // behind: it is waited out, and none is sent until the home has moved.
        let writer = self.writer
        await writer?.pause()
        // The pass in flight is waited out rather than cancelled: it is halfway through writing
        // the folder this move is about to carry, and a cancelled one leaves the baseline saying
        // less than the folder holds.
        queued = false
        await pass?.value
        // And so is a page's save: one after it waits for the folder to have moved.
        await keeping?.value
        // The presenter names the folder it was made for, and this process is about to hold a
        // coordinated write over that folder from a queue of the migration's own.
        dropPresenter()
        mirror = nil
        mirrorFolder = nil
        do {
            let outcome = try await VaultMigration.move(from: source, to: destination,
                                                        device: device, at: now(),
                                                        level: level, leaving: VaultHome.place(of: source, ubiquityRoot: ubiquityRoot),
                                                        entering: VaultHome.place(of: destination, ubiquityRoot: ubiquityRoot),
                                                        emptying: emptying, commit: commit)
            // Signed out of meanwhile: the grant goes, as the cleanup waiting for this takes it, and
            // nothing was chosen for the next sign-in to say.
            let stands = began == homes
            if !stands { try? bookmarks.clear() }
            // What the last pass said was about the old folder; the sync below fills it in again.
            rehome()
            writer?.resume()
            stranded = outcome.left.isEmpty ? nil : Stranded(folder: source, names: outcome.left)
            placeChosen = choosing && stands
            // The home has moved, so the pass at the end of this runs in it, and a sign-out's cleanup
            // waits no longer.
            endMove()
        } catch {
            // Before the commit, so the home is where it was and the source is untouched; the
            // destination holds whatever partial copy was made, which the next attempt writes
            // over file by file.
            home = readHome()
            writer?.resume()
            moveError = Self.describeMove(error)
            return moveError
        }
        // At once and not at the next pass: until it is said, a Mac's mind writes into the old folder.
        // After one that is still saying the old place, which would otherwise be the last word. The
        // way back is said by the pass, once the store has what the folder held.
        await placing?.value
        if home.scope != nil { await sayPlace() }
        await sync()
        return nil
    }

    /// Tries again to take away what the move carried and could not. Never a rollback: the home
    /// moved at the commit, and this is only the old copy going.
    ///
    /// The same cleanup the move ran, name by name.
    func removeStranded() async {
        guard let stranded, !isMoving else { return }
        let epoch = login.epoch
        do {
            let left = try await emptyAgain(stranded.folder, stranded.names)
            // A sign-out since cleared the row; what the retry found was the last login's.
            guard epoch.isCurrent else { return }
            if left.isEmpty {
                self.stranded = nil
                moveError = nil
            } else {
                self.stranded = Stranded(folder: stranded.folder, names: left)
                moveError = "\(left.count) of the old copy would still not go"
            }
        } catch {
            guard epoch.isCurrent else { return }
            moveError = Self.describe(error)
        }
    }

    private func endMove() {
        guard moving else { return }
        moving = false
        paused = false
        let waiting = moveWaiters
        moveWaiters = []
        for waiter in waiting { waiter.resume() }
    }

    /// Waits out a move in flight. A sign-out's cleanup clears the bookmark and takes the folder
    /// away, and either between a move's copy and its commit is a move committing a home the
    /// sign-out has just dropped.
    private func awaitMove() async {
        guard moving else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            moveWaiters.append(continuation)
        }
    }

    private static func describeMove(_ error: any Error) -> String {
        switch error {
        case VaultTransfer.Failure.unreadable(let path):
            "\(path) could not be read, so the memory stayed where it was"
        case VaultTransfer.Failure.notArrived(let path):
            "iCloud has not brought \(path) here yet, so the memory stayed where it was; try again in a minute"
        case VaultTransfer.Failure.unwritable(let path):
            "\(path) could not be written into the new folder, so the memory stayed where it was"
        case VaultTransfer.Failure.unverified(let path):
            "\(path) did not arrive whole, so the memory stayed where it was"
        case VaultTransfer.Failure.obstructed(let path, .folderInTheNewHome):
            "\(path) is a folder in the new home where the memory has a file, so the memory stayed where it was"
        case VaultTransfer.Failure.obstructed(let path, .fileInTheNewHome):
            "\(path) is a file in the new home where the memory has a folder, so the memory stayed where it was"
        default:
            "the move stopped and the memory stayed where it was: \(error)"
        }
    }

    /// What the diagnostics screen shows on the `memory` row.
    var summary: String {
        var parts: [String] = [homeSummary]
        if let lastSync {
            parts.append("\(home.scope == nil ? "synced" : "read") \(Self.clock(lastSync))")
        } else {
            parts.append(lastError == nil ? "not synced yet" : "never synced")
        }
        if let report = lastReport {
            parts.append("written \(report.written.count), removed \(report.removed.count), "
                + "pushed \(report.pushed.count), deleted \(report.deleted.count), "
                + "skipped \(report.skipped.count)")
            // A count alone says a file of the person's is not syncing and nothing about which
            // or why, which is a device run that has to be repeated to learn anything.
            for name in report.skipped.prefix(3) {
                parts.append("skipped \(name): \(report.reasons[name] ?? "no reason recorded")")
            }
        }
        if let downloads = lastDownloads?.summary {
            parts.append(downloads)
        }
        if let stranded {
            parts.append("the old copy is still on this \(Self.thisDevice) (\(stranded.names.count))")
        }
        if let moveError {
            parts.append("move: \(moveError)")
        }
        if let placeError {
            parts.append("the other devices are not told where this is: \(placeError)")
        }
        if let elsewhere {
            parts.append("it is set to \(elsewhere.name), which this device has not been given")
        }
        if !conflicts.isEmpty {
            parts.append("kept \(conflicts.count) edited on two devices at once: \(conflicts.suffix(3).map(\.string).joined(separator: ", "))")
        }
        if let lastError {
            parts.append("failed \(Self.clock(lastError.at)): \(lastError.message)")
        }
        return parts.joined(separator: "; ")
    }

    private static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case SharedFolder.missing:
            return "the folder is not in iCloud Drive on this \(thisDevice): it was deleted, or has not arrived yet"
        case MemoryError.incompleteVault(let missing, let unreadable):
            let parts = missing.map(\.description).sorted() + unreadable.map(\.name).sorted()
            return "the store is missing revisions (\(parts.joined(separator: ", "))); it syncs again next pass"
        default:
            return "\(error)"
        }
    }
}

/// The app's standing interest in the vault folder, which is what an open-in-place document
/// folder asks of the app that owns it: while this is registered, a coordinated read or write by
/// another app is arbitrated against this process rather than racing it.
///
/// It answers no callbacks. Nothing here watches the folder — a watch on the root would miss a
/// save inside a subfolder anyway, and the foreground and the answering loop are what say when
/// to look.
final class VaultPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue

    init(url: URL) {
        presentedItemURL = url
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        presentedItemOperationQueue = queue
    }
}

/// Who a silent push about a revision wakes.
///
/// `PushWake`'s shape, with a different owner. A turn is answered by the screen that is
/// answering, so that handler stands exactly as long as the answering loop does; the memory is kept
/// whatever screen is showing and whether or not anybody is signed in to Claude, so this one stands
/// from launch. After a sign-out a push only finds that there is nothing to keep.
@MainActor
enum MemoryWake {
    static var handler: (@MainActor () async -> Void)?

    static func install(_ handler: @escaping @MainActor () async -> Void) {
        self.handler = handler
    }

    static func remove() {
        handler = nil
    }

    /// The sign-in's phase, at launch and as it changes: a sign-in is what ends a sign-out.
    static func follow(signedIn: Bool, memory: Memory) {
        if signedIn { memory.signedIn() }
        install { [memory] in await memory.sync() }
    }
}

/// Something besides the mirror that writes into the memory's folder: the guest's turns. A move
/// holds it off for as long as it carries the folder.
@MainActor
protocol VaultWriter: AnyObject {
    /// Returns once nothing it began can still write, and begins nothing more until `resume()`.
    func pause() async
    func resume()
}
#endif
