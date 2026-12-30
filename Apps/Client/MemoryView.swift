#if os(iOS)
import SwiftUI
import TopoCore
import UniformTypeIdentifiers

/// The Memory section: where the vault folder is, and the one control that moves it. It is what
/// the settings sheet's Memory section opens, and what the offer card above the composer opens
/// when the person chooses a folder.
struct MemoryView: View {
    @Environment(Memory.self) private var memory
    @Environment(\.dismiss) private var dismiss
    /// A folder picked that is not the one the memory is set to, and that one.
    @State private var parting: (picked: URL, from: VaultPlace)?
    @State private var picking = false
    @State private var confirmingComeHome = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(memory.homeSummary)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .foregroundStyle(isLost ? .red : .primary)
                    if isLost {
                        Text("Pick the folder again, or go on without it. "
                             + "Topo has no memory here until one of those.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let elsewhere = memory.elsewhere {
                        Text("Your memory and Things are set to \(elsewhere.name). iOS needs you to choose "
                             + "that folder once on this \(Memory.thisDevice).")
                            .font(.footnote)
                    }
                } header: {
                    Text("Where the memory lives")
                }

                Section {
                    Button(memory.elsewhere == nil ? "Keep memory in iCloud Drive…" : "Choose the folder…") { picking = true }
                        .disabled(memory.isMoving)
                    if memory.home.folder != nil || isLost || memory.elsewhere != nil {
                        Button(isLost ? "Go on without the folder" : "Keep memory in Topo") {
                            confirmingComeHome = true
                        }
                        .disabled(memory.isMoving)
                    }
                    if memory.isMoving {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Moving the memory…").font(.footnote)
                        }
                    }
                } footer: {
                    Text("This is one setting for all your devices. In iCloud Drive, Obsidian opens the "
                         + "memory too, each iPhone and iPad asks for the folder once, and Topo keeps no "
                         + "history of edits.")
                }

                if let error = memory.moveError {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    } header: {
                        Text("The last move")
                    }
                }

                if let stranded = memory.stranded {
                    Section {
                        Text("The old copy is still on this \(Memory.thisDevice).")
                            .font(.footnote)
                        Text(stranded.names.prefix(10).joined(separator: ", "))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                        Button("Remove the old copy", role: .destructive) {
                            Task { await memory.removeStranded() }
                        }
                    } header: {
                        Text("Left behind")
                    } footer: {
                        Text("The memory has moved; this is only the old folder going.")
                    }
                }
            }
            .navigationTitle("Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $picking) {
                FolderPicker(startingAt: memory.elsewhere.flatMap { VaultHome.folder(at: $0) } ?? VaultHome.obsidianDirectory()) { url in
                    guard let url else { return }
                    // The card has been answered either way once the picker has been through.
                    if let offer = memory.offer { memory.answer(offer) }
                    Task {
                        if let from = await memory.parts(url) { parting = (url, from) } else { await memory.keepInICloudDrive(url) }
                    }
                }
            }
            .confirmationDialog("Use a different folder?", isPresented: Binding(get: { parting != nil }, set: { if !$0 { parting = nil } }),
                                titleVisibility: .visible, presenting: parting) { parting in
                Button("Use \(parting.picked.lastPathComponent)") { Task { await memory.keepInICloudDrive(parting.picked) } }
                Button("Cancel", role: .cancel) {}
            } message: { parting in
                Text("Your memory is set to \(parting.from.name). This changes it for all your devices: your Mac "
                     + "moves to the folder you chose, and each iPhone and iPad asks for it once.")
            }
            .confirmationDialog(isLost ? "Go on without the folder?" : "Keep memory in Topo?", isPresented: $confirmingComeHome,
                                titleVisibility: .visible) {
                Button(isLost ? "Go on without it" : "Keep memory in Topo") { Task { await memory.keepOnThisPhone() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                // A lost home has no folder to read, so nothing is carried out of it, and the store
                // has the memory as it was before it went there.
                Text(isLost
                     ? "On this \(Memory.thisDevice) alone, Topo starts from your memory as it was before "
                        + "it moved to iCloud Drive, and goes on asking for the folder. Your other "
                        + "devices stay in it."
                     : "This changes it for all your devices: each goes back to Topo's own storage and "
                        + "syncs through your iCloud. The folder in iCloud Drive stays as it is, and "
                        + "nothing written there later reaches Topo.")
            }
        }
    }

    private var isLost: Bool {
        if case .lost = memory.home { return true }
        return false
    }
}

/// The card above the composer, for each thing it asks (`Memory.Offer`).
struct MemoryOfferCard: View {
    var offer: Memory.Offer
    var choose: () -> Void
    var notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(words).font(.footnote)
            HStack(spacing: 12) {
                Button("Choose folder", action: choose).buttonStyle(.borderedProminent)
                Button("Not now", action: notNow).buttonStyle(.bordered)
            }
            .font(.footnote)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial)
    }

    private var words: String {
        switch offer {
        case .join(let place):
            "Your memory and Things are set to \(place.name). Choose that folder once to have them on this \(Memory.thisDevice)."
        case .share(let others):
            "You have Topo on \(ListFormatter.localizedString(byJoining: others)) too. Keep your memory and Things in iCloud Drive and every device has them."
        case .obsidian:
            "Your memory can live in iCloud Drive, where Obsidian opens it"
        }
    }
}

/// `UIDocumentPickerViewController` in `.open` mode for a folder, which is the whole of the
/// permission story: what the person picks is what this app may reach, and no entitlement of ours
/// asks for iCloud Drive or for Obsidian's container. `startingAt` is a hint the picker takes or
/// leaves.
struct FolderPicker: UIViewControllerRepresentable {
    var startingAt: URL?
    var picked: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.directoryURL = startingAt
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(picked: picked) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let picked: (URL?) -> Void

        init(picked: @escaping (URL?) -> Void) { self.picked = picked }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            picked(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            picked(nil)
        }
    }
}
#endif
