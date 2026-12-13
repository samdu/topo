#if os(iOS)
import Foundation
import Observation

/// The words the ear is rescored towards: the names and jargon this person's recogniser breaks
/// on. Empty until the person adds something, because Topo is one mind per person and no list
/// of anyone else's words is theirs.
///
/// Kept in this device's defaults. The CloudKit vault is where a list every limb shares would
/// live, but the client does not read the vault yet, so the list stays on the device that
/// listens: the only one that rescores anything.
///
/// The store is the list, how readily it is matched (`NameMatch`) and their persistence; the ear
/// registers for `changed` and rebuilds the spotter's session on every edit, so an added word or a
/// moved gate works from the next press. The gate is also `topo voice`'s, which writes the defaults
/// from the tool service, so the store follows the defaults rather than its own setters alone.
@MainActor
@Observable
final class Vocabulary {
    static let key = "vocabulary"

    private(set) var terms: [String]
    /// The gate the list is matched through, as the defaults hold it.
    private(set) var match: NameMatch
    private let defaults: UserDefaults
    /// Called after every edit, with the list already saved. The ear's.
    @ObservationIgnored var changed: (() -> Void)?
    @ObservationIgnored private var following: Following?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        terms = defaults.stringArray(forKey: Self.key) ?? []
        match = NameMatch.read(defaults)
        // Posted on the thread that wrote, which for `topo voice` is the tool service's; the
        // main queue brings it here. Any key's write posts it, so `reread` says nothing unless the
        // gate itself moved.
        following = Following(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reread() }
        })
    }

    /// The bar a heard word must clear to be written as a vocabulary word, judged as the
    /// rescorer would take it; a value it would not take is refused and changes nothing.
    func setSimilarity(_ value: Double) {
        guard let value = NameMatch.judged(value) else { return }
        defaults.set(value, forKey: NameMatch.similarityKey)
        reread()
    }

    /// Whether a word Parakeet heard clearly gets no boost toward a vocabulary word only somewhat like it.
    func setKeepsHeard(_ on: Bool) {
        defaults.set(on, forKey: NameMatch.keepsHeardKey)
        reread()
    }

    /// One word from the editor's field, trimmed. Under the rescorer's own length gate it would
    /// be ignored, and a spelling already present, in any case, is a no-op; both are refused.
    @discardableResult
    func add(_ term: String) -> Bool {
        let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.accepts(word), !contains(word) else { return false }
        terms.append(word)
        save()
        return true
    }

    func remove(atOffsets offsets: IndexSet) {
        terms.remove(atOffsets: offsets)
        save()
    }

    /// Whether the editor's field holds something `add` would take: the rescorer's
    /// `minTermLength`, so a word it would ignore is never saved.
    static func accepts(_ term: String) -> Bool {
        term.trimmingCharacters(in: .whitespacesAndNewlines).count >= Ear.minTermLength
    }

    private func contains(_ word: String) -> Bool {
        terms.contains { $0.caseInsensitiveCompare(word) == .orderedSame }
    }

    private func save() {
        defaults.set(terms, forKey: Self.key)
        changed?()
    }

    /// The gate as the defaults now hold it, told to the ear only when it moved.
    private func reread() {
        let now = NameMatch.read(defaults)
        guard now != match else { return }
        match = now
        changed?()
    }

    /// The observation's token, removed with the store.
    private final class Following {
        let token: NSObjectProtocol
        init(_ token: NSObjectProtocol) { self.token = token }
        deinit { NotificationCenter.default.removeObserver(token) }
    }
}

/// How readily the rescorer writes a vocabulary word in place of what Parakeet heard: two
/// knobs of FluidAudio's that bear on a swap, the person's to move from Vocabulary in the settings
/// sheet or through `topo voice`.
///
/// `similarity` is the bar a heard span must clear, as like the vocabulary word in spelling
/// (FluidAudio's similarity is edit distance), before the word replaces it. It is the context's
/// bar, which FluidAudio's word- and term-centric passes read; on a list of 10 terms or fewer its
/// spotter-rescue pass runs too, and takes its floors from `spotterRescueMinSimilarity` (0.30, one word) and
/// `spotterRescueMultiWordMinSimilarity` (0.50, several) and not from this, so on such a list the bar does not move them. Daphne's sweep (160 configurations over Sam's own recordings) found 0.65
/// the gate that zeroed invented words over its list, so it is the standard; a longer list of
/// names sits under the same bar, and the slider is there for the list a person has.
///
/// `keepsHeard` is FluidAudio's confident-word bias gate: a span Parakeet heard at 0.99 or better
/// gets no context bonus toward a vocabulary word under 0.80 like it, so such a word replaces the
/// span only if it wins on the CTC evidence alone, and fewer replacements happen. On unless turned off. The sweep measured the
/// rescorer without it; it is on because a name swapped over a clearly heard word is the failure a
/// longer list of names brings.
struct NameMatch: Sendable, Equatable {
    var similarity: Double
    var keepsHeard: Bool

    static let similarityKey = "nameMatchSimilarity"
    static let keepsHeardKey = "nameMatchKeepsHeard"
    static let standardSimilarity = 0.65
    static let range = 0.5...0.9
    /// The slider's step.
    static let step = 0.05
    static let standard = NameMatch(similarity: standardSimilarity, keepsHeard: true)

    /// The gate as kept, the standard for a phone never asked and for anything kept that is not
    /// a value the rescorer would take.
    static func read(_ defaults: UserDefaults = .standard) -> NameMatch {
        var similarity = standardSimilarity
        // A Boolean kept there is an `NSNumber` too, and is no bar.
        if let kept = defaults.object(forKey: similarityKey) as? NSNumber,
           CFGetTypeID(kept) != CFBooleanGetTypeID(), let judged = judged(kept.doubleValue) {
            similarity = judged
        }
        let keepsHeard = defaults.object(forKey: keepsHeardKey) as? Bool ?? true
        return NameMatch(similarity: similarity, keepsHeard: keepsHeard)
    }

    /// A bar the rescorer can take, to a hundredth, or nil. The range is judged on the value as
    /// given, so 0.496 is refused rather than rounded in; only a slider's drift past the last place
    /// (`drift`) is let through to be rounded.
    static func judged(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite,
              raw >= range.lowerBound - drift, raw <= range.upperBound + drift else { return nil }
        return (raw * 100).rounded() / 100
    }

    /// How far a slider's sums of `step` stray from the value they mean.
    static let drift = 1e-9

    static func said(_ value: Double) -> String { String(format: "%.2f", value) }
}
#endif
