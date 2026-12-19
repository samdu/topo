import AppIntents
import SwiftUI
import WidgetKit

/// The widget extension: one kind, `TopoSurface`, which draws one of the mind's slots — the one
/// the person picked when they placed it — or the app's default where none is picked, the slot is
/// gone, or its `until` has passed. It reads the app group and nothing else: never the tool
/// service, the guest or the network.
#if os(watchOS)
/// The watch's extension, `TopoWatchWidgets`: the placeable `TopoSurface` for the face's
/// complications, and `TopoMoment`, which the Smart Stack shows unplaced when a slot says it
/// matters. It reads the watch's group, which the watch app fills from the slots' records, and
/// fetches nothing.
@main
struct TopoWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        TopoSurfaceWidget()
        if #available(watchOS 26, *) { TopoMomentWidget() }
    }
}

/// `TopoMoment`: the Smart Stack's own card for a slot, shown when a context the slot's `relevant`
/// names holds, whether or not the person placed anything. The mind decides both what the card is
/// (the slot's `accessoryRectangular` tree) and when it comes up.
@available(watchOS 26, *)
struct TopoMomentWidget: Widget {
    static let kind = "TopoMoment"

    var body: some WidgetConfiguration {
        RelevanceConfiguration(kind: Self.kind, provider: MomentProvider()) { entry in
            SurfaceEntryView(entry: entry)
        }
        .configurationDisplayName("Topo")
        .description("What Topo thinks matters now.")
    }
}
#else
@main
struct TopoWidgetBundle: WidgetBundle {
    var body: some Widget {
        TopoSurfaceWidget()
        TopoActivityWidget()
        TopoAlarmWidget()
        TopoButtonControl()
        TopoToggleControl()
    }
}
#endif

struct TopoSurfaceWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: SurfaceStore.kind, intent: SurfaceConfiguration.self, provider: SurfaceProvider()) { entry in
            SurfaceEntryView(entry: entry)
        }
        .configurationDisplayName("Topo")
        .description("A widget Topo made for you, or what Topo last said.")
        .supportedFamilies(SurfacePresentation.families)
    }
}

/// An entry as the extension draws it: `SurfacePresentation`, with WidgetKit's own calls round it
/// and no layout of its own (`scripts/tests/widget-extension-layout-test.sh`).
struct SurfaceEntryView: View {
    let entry: SurfaceEntry

    var body: some View {
        SurfacePresentation(surface: entry.surface)
            .widgetURL(Self.url(entry.surface))
            .containerBackground(for: .widget) { SurfacePresentation.containerColor(entry.surface) }
    }

    /// The whole widget's link: its document's `tap`, where it has one a link can carry.
    static func url(_ surface: Surface) -> URL? {
        guard case .drawn(_, let context, _, let tap) = surface else { return nil }
        return tap.flatMap { url($0, context) }
    }

    static func url(_ action: WidgetAction, _ context: WidgetContext) -> URL? {
        switch action {
        case .open: WidgetURL.open
        case .turn: WidgetURL.cue(slot: context.slot, control: WidgetDocument.wholeTap, revision: context.revision)
        case .run, .request, .url: nil
        }
    }
}
