#if os(iOS)
import SwiftUI
import TopoCore

/// A key a Thing's page needs and the person has not given: what it is for and where it goes, and
/// everything waiting on the answer. It is answered once.
@MainActor
final class ThingQuestion: Identifiable {
    let slug: String
    let title: String
    let reach: ThingReach
    var ended: (String?) -> Void = { _ in }
    private let keys: ThingKeys
    private var waiting: [UUID: CheckedContinuation<String?, Never>] = [:]
    private var answered = false
    private var given: String?

    init(slug: String, title: String, reach: ThingReach, keys: ThingKeys) {
        (self.slug, self.reach, self.keys) = (slug, reach, keys)
        // Topo's words beside a question the app asks, so they are one short line.
        let line = title.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
        self.title = line.count > 40 ? line.prefix(39) + "…" : line
    }

    func wait(_ one: CheckedContinuation<String?, Never>, as id: UUID) {
        if answered { one.resume(returning: given) } else { waiting[id] = one }
    }

    /// Lets go of a request the page has called off. The question stands, since the person may be
    /// part way through giving the key, and one given is kept for the next request.
    func leave(_ id: UUID) { waiting.removeValue(forKey: id)?.resume(returning: nil) }

    /// Keeps the key for this Thing at this address, then answers with it.
    func give(_ key: String) throws {
        guard !answered else { return }
        try keys.set(key, of: slug, for: reach.address)
        answer(key)
    }

    func answer(_ key: String?) {
        guard !answered else { return }
        (answered, given) = (true, key)
        waiting.values.forEach { $0.resume(returning: key) }
        waiting = [:]
        ended(key)
    }
}

/// Asks for one key. The address is the app's to say, from what the request goes to; the rest is
/// Topo's words for it.
struct ThingKeySheet: View {
    var question: ThingQuestion
    @State private var key = ""
    @State private var trouble: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Sent only to") { Text(question.reach.address.text).accessibilityIdentifier("thing-key-address") }
                Section {
                    SecureField(question.reach.key?.name ?? "Key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("thing-key")
                } header: {
                    Text("Use your \(question.reach.key?.name ?? "key") for \(question.title)?").textCase(nil)
                } footer: {
                    Text(trouble ?? "It is kept in your iCloud Keychain, and Topo can't read it.")
                }
            }
            .navigationTitle("Key needed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not now") { question.answer(nil) } }
                ToolbarItem(placement: .confirmationAction) { Button("Use it", action: give).disabled(trimmed.isEmpty) }
            }
        }
        .presentationDetents([.medium, .large])
        .onDisappear { question.answer(nil) }
    }

    /// On one line, as a header is: a paste may have wrapped it.
    private var trimmed: String { key.components(separatedBy: .controlCharacters.union(.newlines)).joined().trimmingCharacters(in: .whitespaces) }

    private func give() {
        do {
            try question.give(trimmed)
        } catch {
            trouble = "It could not be kept in the keychain, so it was not used."
        }
    }
}

/// What a Thing connects to, in plain words, and the keys it has been given.
struct ThingConnections: View {
    var thing: Thing
    var keys = ThingKeys.keychain
    /// A key was taken away.
    var changed: () -> Void
    @State private var held: Set<ThingAddress> = []
    @State private var trouble: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(thing.reaches, id: \.address) { reach in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(reach.purpose)
                            Text(reach.address.text).font(.footnote).foregroundStyle(.secondary)
                            if let key = reach.key {
                                if held.contains(reach.address) {
                                    Button("Remove your \(key.name)", role: .destructive) { remove(reach.address) }.font(.footnote)
                                } else if trouble == nil {
                                    Text("Asks for your \(key.name)").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } footer: {
                    Text(trouble ?? "\(thing.title) gets what it shows from here. A key goes only to the address it is under.")
                }
            }
            .navigationTitle("Connects to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear(perform: read)
    }

    private func read() {
        do {
            held = try Set(thing.reaches.filter { $0.key != nil }.map(\.address).filter { try keys.key(of: thing.slug, for: $0) != nil })
        } catch {
            trouble = "The keys could not be read from the keychain."
        }
    }

    private func remove(_ address: ThingAddress) {
        do {
            try keys.set(nil, of: thing.slug, for: address)
            read()
            changed()
        } catch {
            trouble = "The key could not be removed from the keychain."
        }
    }
}
#endif
