#if os(iOS)
import SwiftUI

/// A key a Thing's page needs and the person has not given: what it is for and where it goes, and
/// everything waiting on the answer. It is answered once.
@MainActor
final class ThingQuestion: Identifiable {
    let slug: String
    let title: String
    let reach: ThingReach
    var ended: (String?) -> Void = { _ in }
    private let keys: ThingKeys
    private var waiting: [CheckedContinuation<String?, Never>] = []
    private var answered = false

    init(slug: String, title: String, reach: ThingReach, keys: ThingKeys) {
        (self.slug, self.title, self.reach, self.keys) = (slug, title, reach, keys)
    }

    func wait(_ one: CheckedContinuation<String?, Never>) {
        if answered { one.resume(returning: nil) } else { waiting.append(one) }
    }

    /// Keeps the key for this Thing at this address, then answers with it.
    func give(_ key: String) throws {
        guard !answered else { return }
        try keys.set(key, of: slug, for: reach.address)
        answer(key)
    }

    func answer(_ key: String?) {
        guard !answered else { return }
        answered = true
        waiting.forEach { $0.resume(returning: key) }
        waiting = []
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
                Section {
                    SecureField(question.reach.key?.name ?? "Key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("thing-key")
                } header: {
                    Text("Use your \(question.reach.key?.name ?? "key") for \(question.title)?").textCase(nil)
                } footer: {
                    Text(trouble ?? "It is sent only to \(question.reach.address.text), and kept in your iCloud Keychain. Topo can't read it.")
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
    /// A key was taken away or is to be asked for again.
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
                                } else {
                                    Text("Asks for your \(key.name)").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } footer: {
                    Text(trouble ?? "\(thing.title) can reach these addresses and no others.")
                }
            }
            .navigationTitle("Connects to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear(perform: read)
    }

    private func read() {
        held = Set(thing.reaches.map(\.address).filter { (try? keys.key(of: thing.slug, for: $0)) != nil })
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
