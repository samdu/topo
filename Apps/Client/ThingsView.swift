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

    @State private var showsArchived = false
    @State private var refused = false
    /// The one the person is asked about before it is deleted.
    @State private var deleting: Thing?
    /// Why it was not.
    @State private var undeleted: String?
    @Environment(\.thingRecords) private var records
    @Environment(ThingWork.self) private var work: ThingWork?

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
            let archived = things.filter(\.archived)
            List {
                ForEach(things.filter { !$0.archived }, content: row)
                if !archived.isEmpty {
                    Section {
                        DisclosureGroup("Archived", isExpanded: $showsArchived) { ForEach(archived, content: row) }
                            .accessibilityIdentifier("things-archived")
                    }
                }
            }
            .accessibilityIdentifier(Self.shelf)
            .followsWork(work)
            .confirmationDialog("Delete \(deleting?.title ?? "")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                                titleVisibility: .visible, presenting: deleting) { thing in
                Button("Delete", role: .destructive) { Task { undeleted = await records.delete(thing.slug) } }
                if !thing.archived { Button("Archive instead") { change { await records.place(thing.slug, nil, true) } } }
            } message: { _ in
                Text(records.hidesElsewhere
                     ? "This takes it and its keys off all your devices, and Topo can't bring it back. Its page, its pictures and the record of the work on it are erased here. Your other devices keep a hidden copy of them."
                     : "This erases it from all your devices: its page, its pictures, its keys and the record of the work on it. Topo can't bring it back.")
            }
            .alert("It wasn't deleted", isPresented: Binding { undeleted != nil } set: { if !$0 { undeleted = nil } }, presenting: undeleted) { _ in } message: { why in
                Text(why.prefix(1).uppercased() + why.dropFirst() + ".")
            }
            .alert("That didn't work", isPresented: $refused) {} message: { Text("It couldn't be kept in the memory. If trying again doesn't help, ask Topo to do it, who is told why.") }
        }
    }

    private func row(_ thing: Thing) -> some View {
        NavigationLink(value: thing.slug) {
            Label {
                TimelineView(.everyMinute) { time in
                    let state = work?.state(of: thing.slug, at: time.date), agent = work?.agent(of: thing.slug)
                    HStack {
                        VStack(alignment: .leading) {
                            Text(thing.title)
                            if let trouble = thing.trouble {
                                Text("Can't be shown: \(trouble)").font(.caption).foregroundStyle(.secondary)
                            }
                            if let state, let agent {
                                Text(ThingWorkWords.line(state, agent, now: time.date)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        if thing.pinned || state != nil { Spacer(minLength: 0) }
                        if thing.pinned {
                            Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Pinned")
                        }
                        if state != nil { HalfTopo(pose: work?.pose(of: thing.slug) ?? .idle, model: agent?.model).accessibilityHidden(true) }
                    }
                }
            } icon: {
                // A name that is no symbol draws nothing, so the plain mark is under it.
                Image(systemName: UIImage(systemName: thing.symbol) == nil ? "square.dashed" : thing.symbol)
            }
        }
        .swipeActions(edge: .leading) { pin(thing).tint(Theme.primary) }
        // No full swipe: what is nearest the edge is the one that cannot be undone.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            delete(thing).tint(.red)
            archive(thing)
        }
        .contextMenu {
            pin(thing)
            archive(thing)
            delete(thing)
        }
        .accessibilityIdentifier("thing-\(thing.slug)")
    }

    private func pin(_ thing: Thing) -> some View {
        Button(thing.pinned ? "Unpin" : "Pin", systemImage: thing.pinned ? "pin.slash" : "pin") {
            change { await records.place(thing.slug, !thing.pinned, nil) }
        }
    }

    private func archive(_ thing: Thing) -> some View {
        Button(thing.archived ? "Put back" : "Archive", systemImage: thing.archived ? "tray.and.arrow.up" : "archivebox") {
            change { await records.place(thing.slug, nil, !thing.archived) }
        }
    }

    /// Not the destructive role, which takes the row off the list before the person has answered.
    private func delete(_ thing: Thing) -> some View {
        Button("Delete", systemImage: "trash") { deleting = thing }
    }

    private func change(_ work: @escaping @MainActor () async -> Bool) {
        Task { if await !work() { refused = true } }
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
