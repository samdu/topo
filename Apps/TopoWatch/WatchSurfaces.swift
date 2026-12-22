import Foundation
import TopoCore
import WatchKit
import WidgetKit

/// The watch's copy of the mind's slots: every `Surface` record, whoever saved it, kept by the
/// follower the phone shares (`SurfaceCache`, `Apps/Shared/SurfaceFollower.swift`) at the record's
/// revision.
typealias WatchSurfaceCache = SurfaceCache

/// When the watch fetches (`SurfaceFetches`): while the app is open (its 20 s refresh), on the
/// `Surface` push, and on a background refresh it asks for 30 minutes on: at launch, as a refresh
/// begins, and as the app leaves the screen, since watchOS ignores a refresh that comes due while
/// the app is in front (`TopoWatchApp`).
typealias WatchSurfaceSync = SurfaceFetches

extension SurfaceFetches {
    static let shared = SurfaceFetches(
        fetch: {
            guard let store = SurfaceStore.shared() else { return }
            await SurfaceCache(records: SurfaceRecords(database: TopoCloudKit.database()), store: store,
                               relisted: { WidgetCenter.shared.invalidateConfigurationRecommendations() }).fetch()
        },
        schedule: { date in
            WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: date, userInfo: nil) { @Sendable error in
                guard let error else { return }
                TopoLog(.cloud).notice("surfaces: no background refresh scheduled (\(CloudLog.code(error)))")
            }
        })
}

/// The watch's own `_default`, from the log it already reads: Topo, the last reply's time and
/// "Ask Topo", and no word of a reply on any family, since a watch face is read by whoever sees
/// the wrist and the watch has no setting to redact by. Rewritten when the newest reply changes.
@MainActor
final class WatchDefaultSurface {
    let store: @MainActor () -> SurfaceStore?
    let changed: @MainActor () -> Void
    private var written: TurnRef?
    private var wroteEmpty = false

    init(store: @escaping @MainActor () -> SurfaceStore? = { SurfaceStore.shared() },
         changed: @escaping @MainActor () -> Void = { WidgetCenter.shared.reloadAllTimelines() }) {
        self.store = store
        self.changed = changed
    }

    /// The log as last read: the default follows its newest reply, once per reply.
    func follow(_ turns: [Turn]) {
        let reply = turns.last(where: { $0.role == .assistant })
        if let reply {
            guard reply.ref != written else { return }
        } else {
            guard written == nil, !wroteEmpty else { return }
        }
        guard let store = store(), (try? store.writeDefault(Self.document(reply))) != nil else { return }
        written = reply?.ref
        wroteEmpty = reply == nil
        changed()
    }

    /// The default for `reply`, built as JSON and read through the reader like any document.
    static func document(_ reply: Turn?) -> WidgetDocument {
        let when: [String: Any]? = reply.map {
            ["kind": "text", "text": "", "date": WidgetReader.dates.string(from: $0.at), "dateStyle": "relative",
             "style": "caption", "colour": "textMuted"]
        }
        let topo: [String: Any] = ["kind": "topo", "pose": "idle"]
        let families: [String: Any] = [
            "accessoryCircular": topo,
            "accessoryCorner": topo,
            "accessoryRectangular": ["kind": "hstack", "spacing": 6, "children": [
                topo,
                ["kind": "vstack", "alignment": "leading", "children": [["kind": "text", "text": "Ask Topo", "style": "headline"]]
                    + [when].compactMap { $0 }],
            ]],
            "accessoryInline": ["kind": "hstack", "children": [
                ["kind": "glyph", "symbol": "bubble.left.fill"],
                when ?? ["kind": "text", "text": "Ask Topo"],
            ]],
        ]
        let object: [String: Any] = ["version": WidgetDocument.version, "families": families, "tap": ["kind": "open"]]
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return WidgetDocument() }
        return WidgetDocument.read(String(decoding: data, as: UTF8.self)).document
    }
}

/// The cues a watch `turn` control recorded in the watch's group, sent through the transcript
/// under the nonce `WatchCueIntent` minted with each. The words are the cached document's at the
/// cue's revision; a cue whose revision the cache no longer holds, or whose control is not a
/// turn there, is dropped with no record. A cue goes only once its nonce is on the line or in the
/// log, and `TranscriptStore.send(_:nonce:)` queues nothing for a nonce already there, so a drain
/// run twice, or after a crash, is one turn. It waits for a read of the log, without which the
/// store cannot know what the log holds.
@MainActor
final class WatchCues {
    let transcript: TranscriptStore
    let store: @MainActor () -> SurfaceStore?
    private var running: Task<Void, Never>?
    private var again = false

    init(transcript: TranscriptStore, store: @escaping @MainActor () -> SurfaceStore? = { SurfaceStore.shared() }) {
        self.transcript = transcript
        self.store = store
    }

    /// A `topo://` URL a widget opened: a whole widget's `tap`. `topo://cue?…` is kept as a cue,
    /// under a nonce minted here, only when the cached document is at its revision and holds a
    /// turn by its control, then drained; `topo://open` drains what is there. Any page may open
    /// one, and it carries no words.
    func open(_ url: URL) async {
        if let cue = WidgetURL.cue(from: url), let store = store(),
           let document = store.read(slot: cue.slot)?.document, document.revision == cue.revision,
           document.turn(slot: cue.slot, control: cue.id, turningOn: cue.turningOn) != nil {
            try? store.appendCue(cue)
        }
        await drain()
    }

    func drain() async {
        if let running {
            again = true
            await running.value
            return
        }
        let task = Task { @MainActor in
            repeat {
                again = false
                await pass()
            } while again
            running = nil
        }
        running = task
        await task.value
    }

    private func pass() async {
        guard let store = store(), !store.cues().isEmpty else { return }
        if !transcript.hasRead { await transcript.refresh() }
        guard transcript.hasRead else { return }
        for cue in store.cues() {
            guard let document = store.read(slot: cue.slot)?.document, document.revision == cue.revision,
                  let words = document.turn(slot: cue.slot, control: cue.id, turningOn: cue.turningOn) else {
                try? store.removeCue(nonce: cue.nonce)
                continue
            }
            if await transcript.send(words, nonce: cue.nonce) {
                try? store.removeCue(nonce: cue.nonce)
            }
        }
    }
}
