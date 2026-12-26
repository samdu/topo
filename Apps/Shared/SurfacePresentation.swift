#if os(iOS) || os(watchOS)
import SwiftUI
import WidgetKit

/// A widget's drawn body as the extensions present it: the slot's tree through `WidgetNodeView`, or
/// the signed-out mark. The phone's and the watch's `TopoSurface` and the watch's `TopoMoment` draw
/// this and add only WidgetKit's own calls round it (the widget's URL, the container's background,
/// whose colour is `containerColor`), so anything else that draws a surface through it draws what
/// the widget does (docs/widgets.md, *The presentation*; `scripts/tests/widget-extension-layout-test.sh`).
struct SurfacePresentation: View {
    let surface: Surface

    var body: some View {
        switch surface {
        case .drawn(let node, let context, _, _):
            WidgetNodeView(node: node, context: context)
        case .signedOut:
            VStack(spacing: 6) {
                OctopusMark().frame(maxWidth: 44, maxHeight: 44)
                Text(Self.signedOut).font(.caption).multilineTextAlignment(.center)
            }
        }
    }

    /// What a widget says with nothing to draw: on the phone, no login; on the watch, an app never
    /// opened to fetch anything.
    #if os(watchOS)
    static let signedOut = "Open Topo"
    #else
    static let signedOut = "Sign in on your phone"
    #endif

    /// What the widget's container is filled with: the document's tint where it gave one, the
    /// surface colour otherwise.
    static func containerColor(_ surface: Surface) -> Color {
        if case .drawn(_, _, let tint, _) = surface, let tint { return tint.color }
        return Theme.surface
    }

    /// The families `TopoSurface` is offered in. The extra large is offered by an iPad alone: an
    /// iPhone's gallery passes over it.
    #if os(watchOS)
    static let families: [WidgetFamily] = [.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner]
    #else
    static let families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
                                           .accessoryCircular, .accessoryRectangular, .accessoryInline]
    #endif
}
#endif
