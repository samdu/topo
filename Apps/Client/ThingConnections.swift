#if os(iOS)
import TopoCore
import SwiftUI
import TopoCore

/// A key a Thing's page needs and the person has not given: what it is for and where it goes, and
/// everything waiting on the answer. It is answered once.
@MainActor
final class ThingQuestion: Identifiable {
    let slug: String
    let title: String
    let reach: ThingReach
    /// What the key is called in 1Password, for one that is there.
    let names: ThingSecrets.Named?
    var ended: (String?) -> Void = { _ in }
    private let keys: ThingKeys
    private var waiting: [UUID: CheckedContinuation<String?, Never>] = [:]
    private var answered = false
    private var given: String?

    init(slug: String, title: String, reach: ThingReach, names: ThingSecrets.Named? = nil, keys: ThingKeys) {
        (self.slug, self.reach, self.names, self.keys) = (slug, reach, names, keys)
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

    /// Keeps the key for this Thing at this address, or the reference of one in 1Password, then answers with it.
    func give(_ key: String) throws {
        guard !answered else { return }
        // What is kept for one in 1Password is its reference, so a pasted one would allow it unasked.
        guard key == reach.key?.item || !ThingReach.Key.isItem(key) else { throw ThingRefusal(words: "that says where 1Password has the key and is not the key") }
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
                    if let names = question.names {
                        LabeledContent("Item", value: names.item).accessibilityIdentifier("thing-key-item")
                        LabeledContent("Field", value: names.field)
                        LabeledContent("Vault", value: names.vault)
                    } else {
                        SecureField(question.reach.key?.name ?? "Key", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("thing-key")
                    }
                } header: {
                    Text(item == nil ? "Use your \(question.reach.key?.name ?? "key") for \(question.title)?"
                         : "Use this from 1Password for \(question.title)?").textCase(nil)
                } footer: {
                    Text(trouble ?? (item == nil ? "It is kept in your iCloud Keychain, and Topo can't read it."
                                     : "It is read from 1Password when \(question.title) needs it, and held only while Topo is open. You are asked this once."))
                }
            }
            .navigationTitle("Key needed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not now") { question.answer(nil) } }
                ToolbarItem(placement: .confirmationAction) { Button(item == nil ? "Use it" : "Allow", action: give).disabled(item == nil && trimmed.isEmpty)
                        .accessibilityIdentifier("thing-key-give") }
            }
        }
        .presentationDetents([.medium, .large])
        .onDisappear { question.answer(nil) }
    }

    /// Where 1Password has it, for one the person does not paste.
    private var item: String? { question.reach.key?.item }

    /// On one line, as a header is: a paste may have wrapped it.
    private var trimmed: String { key.components(separatedBy: .controlCharacters.union(.newlines)).joined().trimmingCharacters(in: .whitespaces) }

    private func give() {
        do {
            try question.give(item ?? trimmed)
        } catch let refusal as ThingRefusal {
            trouble = refusal.words.prefix(1).uppercased() + refusal.words.dropFirst() + "."
        } catch {
            trouble = "Your answer could not be kept in the keychain, so the key was not used."
        }
    }
}

/// What a Thing connects to, in plain words, and the keys it has been given: a section of its
/// details.
struct ThingConnections: View {
    var thing: Thing
    var keys = ThingKeys.keychain
    /// A key was taken away.
    var changed: () -> Void
    /// The addresses with anything kept, and those whose key in 1Password is allowed.
    @State private var held: Set<ThingAddress> = []
    @State private var allowed: Set<ThingAddress> = []
    @State private var trouble: String?
    var body: some View {
        Section {
            ForEach(thing.reaches, id: \.address) { reach in
                VStack(alignment: .leading, spacing: 4) {
                    Text(reach.purpose)
                    Text(reach.address.text).font(.footnote).foregroundStyle(.secondary)
                    if let key = reach.key {
                        if held.contains(reach.address) {
                            Button(!allowed.contains(reach.address) ? "Remove your \(key.name)" : "Stop using your \(key.name) from 1Password", role: .destructive) { remove(reach.address) }.font(.footnote)
                        } else if trouble == nil {
                            Text(key.item == nil ? "Asks for your \(key.name)" : "Asks to use your \(key.name) from 1Password").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Connects to")
        } footer: {
            Text(trouble ?? "\(thing.title) can use other addresses too. A key goes only to the address it is under.")
        }
        .onAppear(perform: read)
    }

    private func read() {
        do {
            held = try Set(thing.reaches.filter { try $0.key != nil && keys.key(of: thing.slug, for: $0.address) != nil }.map(\.address))
            allowed = try Set(thing.reaches.filter { try $0.key?.item != nil && keys.has($0, of: thing.slug) }.map(\.address))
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
