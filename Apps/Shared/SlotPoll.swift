// A widget slot's poll, fetched by the phone's widget extension as WidgetKit asks it for the
// slot's timeline (`SurfaceProvider`), and by nothing else: the hub and the watch fetch none.
#if os(iOS)
import Foundation

/// Fetches a slot's `poll` and keeps what it answers in the slot's store (`SurfaceStore`'s
/// `_polls.json`), which `SurfaceProvider` draws from.
///
/// - A fetch is made only while the slot polls the URL and one is due (`SurfaceStore.markPoll`):
///   none was made of the URL, the poll changed since the last, or the last was `every` minutes
///   ago or more. The try is marked before the request, so an
///   extension stopped mid-fetch is not made to fetch again at every ask, and two placed widgets
///   on one slot, or one slot's families, make one fetch between them. Asks for one slot in one
///   process while its fetch is out wait for that fetch (`Flights`).
/// - A 2xx is read by the reader `topo widget set` uses, as a polled document
///   (`WidgetDocument.read(_:from:polled:)`), and kept whole with its notes, only while its try is
///   still the slot's last and the slot still polls that URL (`SurfaceStore.keepPolled`).
/// - Anything else, an answer that is not a 2xx, no answer by the deadline, no network, a body past
///   the reader's budget or compressed, a redirect, a document the reader cannot take, keeps the
///   last document fetched as it is and records only why (`SurfaceStore.endPoll`). Nothing a
///   fetch fails with takes the drawing away: the slot draws the last good document, or its
///   set one where none was fetched.
///
/// The URL, the body and why a fetch failed are said nowhere but the slot's listing.
struct SlotPoll: Sendable {
    let store: SurfaceStore
    /// The fetch a slot's poll makes: the whole within `WidgetPoll.deadline`, no more than the
    /// reader's budget, and plain.
    static let request = URLFetch(deadline: WidgetPoll.deadline, cap: WidgetDocument.byteLimit, plain: true)
    var fetch: @Sendable (URL) async -> Result<Data, URLFetch.Failure> = { await SlotPoll.request.get($0) }
    var now: @Sendable () -> Date = { Date() }
    var flights: Flights = .shared

    /// Fetches `poll` for `slot` when a fetch is due, and keeps what it answers; returns once it
    /// has, or at once when none is due.
    func refresh(slot: String, poll: WidgetPoll) async {
        await flights.run("\(slot) \(poll.url)") { await attempt(slot: slot, poll: poll) }
    }

    private func attempt(slot: String, poll: WidgetPoll) async {
        let attempted = now()
        guard (try? store.markPoll(slot: slot, url: poll.url, every: poll.every, at: attempted)) == true else { return }
        guard let url = URL(string: poll.url) else { return }
        let why: String
        switch await fetch(url) {
        case .failure(let failure):
            why = failure.words
        case .success(let body):
            let reading = WidgetDocument.read(String(decoding: body, as: UTF8.self), polled: true)
            switch reading.state {
            case .read:
                if (try? store.keepPolled(reading.document, notes: reading.notes + reading.advice.map { "advice: \($0)" }, slot: slot, url: poll.url, attempted: attempted)) == true {
                    return
                }
                why = "the document could not be kept"
            case .unreadable(let unreadable):
                why = "the document \(unreadable)"
            }
        }
        try? store.endPoll(slot: slot, url: poll.url, attempted: attempted, result: why)
    }

    /// The fetches out in this process, by slot and URL: an ask while one is out waits for it.
    actor Flights {
        static let shared = Flights()
        private var out: [String: Task<Void, Never>] = [:]

        func run(_ key: String, _ body: @escaping @Sendable () async -> Void) async {
            if let flight = out[key] {
                await flight.value
                return
            }
            let flight = Task { await body() }
            out[key] = flight
            await flight.value
            out[key] = nil
        }
    }
}
#endif
