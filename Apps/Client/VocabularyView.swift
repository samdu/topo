#if os(iOS)
import SwiftUI

/// The ear's word list, edited in place: a name it keeps mangling goes in here and works from
/// the next press. Below it, how readily the list is matched (`NameMatch`), for a list whose names
/// turn up in place of ordinary words, or are missed. Opened from the settings sheet.
struct VocabularyView: View {
    /// The slider's and the toggle's identifiers, for the UI suite.
    static let nameMatch = "vocabulary-name-match"
    static let keepHeard = "vocabulary-keep-heard"

    @Environment(VoiceInput.self) private var voice
    @Environment(\.dismiss) private var dismiss
    /// The field's draft, until Add spends it.
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(voice.ear.vocabulary.terms, id: \.self) { term in
                        Text(term).font(.system(.body, design: .monospaced))
                    }
                    .onDelete { voice.ear.vocabulary.remove(atOffsets: $0) }
                    HStack {
                        TextField("Add a word", text: $draft)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .disabled(!Vocabulary.accepts(draft))
                    }
                } footer: {
                    Text("Names and words the recogniser gets wrong, spelt the way you want them written. One applies from the next press; swipe to remove it. Spelling only, no sound-alikes: the matcher finds those itself. Kept on this device.")
                }
                Section {
                    let match = voice.ear.vocabulary.match
                    LabeledContent("Name match", value: NameMatch.said(match.similarity))
                    Slider(
                        value: Binding(get: { match.similarity }, set: { voice.ear.vocabulary.setSimilarity($0) }),
                        in: NameMatch.range, step: NameMatch.step)
                        .accessibilityIdentifier(VocabularyView.nameMatch)
                        .accessibilityLabel("Name match")
                    Toggle("Keep words heard clearly", isOn: Binding(
                        get: { match.keepsHeard }, set: { voice.ear.vocabulary.setKeepsHeard($0) }))
                        .accessibilityIdentifier(VocabularyView.keepHeard)
                } footer: {
                    Text("How alike in spelling a heard word must be to one of these before it is written as that word. On a list of 10 words or fewer, a second pass also runs that it does not govern. Lower it if a name keeps being missed; raise it if names turn up in place of ordinary words. Keep words heard clearly gives a word the recogniser was sure of no boost toward a name spelt only somewhat like it, so the name has to win on what was heard alone. \(NameMatch.said(NameMatch.standardSimilarity)) and on unless changed. Applies from the next press. Kept on this device.")
                }
            }
            .navigationTitle("Vocabulary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func add() {
        if voice.ear.vocabulary.add(draft) { draft = "" }
    }
}
#endif
