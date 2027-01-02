#if os(iOS)
import SwiftUI
import TopoCore

/// The shelf of Things, and the one open over it.
struct ThingsView: View {
    var things: [Thing]
    @Bindable var desk: ThingsDesk
    var keep: (_ text: String, _ read: String?, _ slug: String, _ answer: @escaping (Memory.Kept) -> Void) -> Void
    var toChat: () -> Void
    /// The chat's buttons, where this bar holds them (`ChatControls`).
    var chat: ChatControls?

    static let shelf = "things-shelf"
    static let toChat = "things-chat"

    var body: some View {
        NavigationStack(path: path) {
            shelf
                .navigationTitle("Things")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { bar }
                .navigationDestination(for: String.self) { slug in
                    page(slug)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { bar }
                }
        }
        .tint(Theme.primary)
    }

    private var path: Binding<[String]> {
        Binding { desk.open.map { [$0] } ?? [] } set: { desk.open = $0.last }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        toChatItem
        if let chat { chat.items }
    }

    private var toChatItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Show chat", systemImage: "bubble.left", action: toChat).accessibilityIdentifier(Self.toChat)
        }
    }

    @ViewBuilder private var shelf: some View {
        if things.isEmpty {
            ContentUnavailableView("Nothing here yet", systemImage: "square.grid.2x2",
                                   description: Text("Ask Topo to make you a Thing: a packing list, a tracker, a page you like to keep an eye on."))
        } else {
            List(things) { thing in
                NavigationLink(value: thing.slug) {
                    Label {
                        VStack(alignment: .leading) {
                            Text(thing.title)
                            if let trouble = thing.trouble {
                                Text("Can't be shown: \(trouble)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        // A name that is no symbol draws nothing, so the plain mark is under it.
                        Image(systemName: UIImage(systemName: thing.symbol) == nil ? "square.dashed" : thing.symbol)
                    }
                }
            }
            .accessibilityIdentifier(Self.shelf)
        }
    }

    @ViewBuilder private func page(_ slug: String) -> some View {
        if let thing = things.first(where: { $0.slug == slug }) {
            if let trouble = thing.trouble {
                ContentUnavailableView("\(thing.title) can't be shown", systemImage: "exclamationmark.triangle",
                                       description: Text("Topo can mend it: \(trouble)."))
                    .navigationTitle(thing.title)
            } else {
                ThingPage(thing: thing, keep: { keep($0, $1, slug, $2) })
                    // A Thing is its own page, never the last one's web view, and one that has
                    // turned from a live page to its own or back needs a web view of that kind.
                    .id("\(slug) \(thing.address == nil)")
                    .navigationTitle(thing.title)
            }
        } else {
            // The memory has not been read yet, or the Thing is gone from it.
            ContentUnavailableView("Not in the memory", systemImage: "square.dashed",
                                   description: Text("This Thing has gone, or has not synced to this device yet."))
        }
    }
}
#endif
