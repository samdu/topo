@preconcurrency import CloudKit
import Foundation
import Network
import os
import TopoCore
#if canImport(UIKit)
import UIKit
#endif

/// Why a read of the records did not answer, as a kind the screen and the hub's menu can say in
/// words: the device is offline, iCloud is not answering, the device has no iCloud account, or
/// the read failed. One classifier, so the phone's first launch and the hub's start say the same
/// thing of the same failure.
struct RouteTrouble: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// No network path, or CloudKit said the network is unavailable.
        case offline
        /// A read that ran out, or iCloud unavailable for another reason, with a network path.
        case notAnswering
        /// CloudKit's `notAuthenticated`: the device is not signed in to iCloud.
        case noAccount
        /// A refusal or the journal on this device: the error's own words.
        case failed
    }

    let kind: Kind
    /// What the person reads: what is the matter and what they can do.
    let words: String

    /// The kind of a read's failure. `ranOut` is a read whose bound ran out, which is never a
    /// read that failed; `offline` is whether the device has no network path now.
    static func of(_ error: (any Error)?, ranOut: Bool = false, offline: Bool,
                   device: String = RouteTrouble.device) -> RouteTrouble {
        guard !ranOut, let error else { return offline ? .offline(device) : .notAnswering }
        if LocalRecordDatabase.isJournalFailure(error) {
            return RouteTrouble(kind: .failed, words: TranscriptWords.journal)
        }
        if TopoCloudKit.meansNoAccount(error) {
            return RouteTrouble(kind: .noAccount,
                                words: "This \(device) isn't signed in to iCloud. Sign in to iCloud in Settings, and Topo carries on by itself.")
        }
        if case RecordDatabaseError.unavailable(let underlying) = error {
            if offline || meansNoNetwork(underlying) { return .offline(device) }
            return .notAnswering
        }
        if case RecordDatabaseError.rejected = error {
            return RouteTrouble(kind: .failed,
                                words: "iCloud refused to let Topo read its records. Check that this \(device) is signed in to iCloud in Settings.")
        }
        return RouteTrouble(kind: .failed, words: "Topo couldn't read its records: \((error as NSError).localizedDescription)")
    }

    static func offline(_ device: String) -> RouteTrouble {
        let remedy = device == "Mac" ? "Check its Wi-Fi or network connection" : "Turn off Airplane Mode or join Wi-Fi"
        return RouteTrouble(kind: .offline,
                            words: "This \(device) is offline, so Topo can't reach iCloud. \(remedy); Topo carries on by itself once it's back.")
    }

    static let notAnswering = RouteTrouble(kind: .notAnswering,
                                           words: "iCloud isn't answering yet. Topo keeps asking and carries on by itself.")

    /// CloudKit's own word that the network is not there, `networkUnavailable`, or the URL
    /// loading system's not-connected. Not `networkFailure`, which is a network that is there with
    /// CloudKit out of reach on it: iCloud not answering.
    static func meansNoNetwork(_ error: any Error) -> Bool {
        if let ck = error as? CKError { return ck.code == .networkUnavailable }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && [NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed].contains(ns.code)
    }

    /// What the device is called in the words.
    static var device: String {
        #if os(macOS)
        "Mac"
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "device"
        #endif
    }
}

/// Whether the device has a network path now, from `NWPathMonitor`, the platform's own word. One
/// monitor for the process, started at launch (`start()`); until its first update it says there
/// is a path, so a launch never says offline on a guess.
/// Unchecked: the monitor is set up once in `init` and touched by nothing after but its own queue.
final class NetworkPath: @unchecked Sendable {
    static let shared = NetworkPath()

    private let monitor = NWPathMonitor()
    private let satisfied = OSAllocatedUnfairLock(initialState: true)

    private init() {
        monitor.pathUpdateHandler = { [satisfied] path in
            satisfied.withLock { $0 = path.status == .satisfied }
        }
        monitor.start(queue: DispatchQueue(label: "zone.hexagon.topo.network-path"))
    }

    /// Starts the monitor, so its first update is in before the first read that asks.
    static func start() { _ = shared }

    /// True when the device has no network path.
    var offline: Bool { !satisfied.withLock { $0 } }
}

/// The journal's words, shared by `TranscriptStore` and the first launch's trouble.
enum TranscriptWords {
    static let journal = "Topo couldn't read or write the conversation it keeps on this phone. Restart Topo; if it says this again, the phone may be out of space."
}
