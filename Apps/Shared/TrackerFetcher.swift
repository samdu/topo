// The phone's, and the hub's, which fetches a tracker while the phone's Topo is suspended (`ActivityWatcher`).
#if os(iOS) || os(macOS)
import Foundation

/// Fetches a tracker's JSON from where `poll` names, through `URLFetch`: one request on an
/// ephemeral session under an absolute deadline, no redirect followed, the body read no further
/// than the cap. The URL, the body and why a fetch failed go nowhere: not a log line, not an answer.
protocol TrackerFetcher: Sendable {
    /// The body of a 2xx within the cap, or nil.
    func fetch(_ url: URL) async -> Data?
}

struct URLTrackerFetcher: TrackerFetcher {
    static let deadline: Duration = .seconds(10)
    static let cap = 64 * 1024

    var deadline = URLTrackerFetcher.deadline
    var cap = URLTrackerFetcher.cap

    func fetch(_ url: URL) async -> Data? {
        try? await URLFetch(deadline: deadline, cap: cap).get(url).get()
    }
}
#endif
