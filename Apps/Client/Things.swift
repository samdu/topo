import Foundation
import Observation
import TopoCore

/// Which Thing is open, and what is in front where only one of the two fits.
@MainActor @Observable
final class ThingsDesk {
    static let shared = ThingsDesk()
    private static let key = "things.open"
    private static let sideKey = "things.chatFirst"
    private static let sharesKey = "things.chatShares"

    /// The slug of the one open, kept across launches; nil is the shelf.
    var open: String? {
        didSet { defaults.set(open, forKey: Self.key) }
    }
    /// Side by side, the chat is on the left. Kept on this device, whoever is signed in.
    var chatFirst: Bool {
        didSet { defaults.set(chatFirst, forKey: Self.sideKey) }
    }
    /// The chat's part of the screen beside the Things and under them, by `ThingsPlan.key`; one not
    /// there is the crease, or the middle. Kept on this device, whoever is signed in.
    var shares: [String: Double] {
        didSet { defaults.set(shares, forKey: Self.sharesKey) }
    }
    /// The chat's field has the keyboard, as its composer says.
    var chatIsWritten = false
    /// Where only one fits, a closed phone: the Things rather than the chat. A launch is the chat.
    var inFront = false
    /// Where both fit: the chat has the whole screen. A launch has both.
    var putAway = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, login: LoginLife = .shared) {
        self.defaults = defaults
        open = defaults.string(forKey: Self.key)
        chatFirst = defaults.object(forKey: Self.sideKey) as? Bool ?? true
        shares = defaults.dictionary(forKey: Self.sharesKey) as? [String: Double] ?? [:]
        login.onEnd { [weak self] in self?.clear() }
    }

    func show(_ slug: String?) {
        open = slug
        bringForward()
    }

    func bringForward() {
        inFront = true
        putAway = false
    }

    /// Back to the chat: over the Things where one fits, across the whole screen where both do.
    func toChat(both: Bool) {
        if both { putAway = true } else { inFront = false }
    }

    private func clear() {
        open = nil
        inFront = false
        putAway = false
    }
}
