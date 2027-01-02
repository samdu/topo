import Foundation
import TopoAuth
import TopoCore
import TopoTools
import UIKit

/// This iPhone's or iPad's own `Device` record: what tells the person's other devices that it is
/// there, its kind, the build it runs, whether it is signed in to Claude, and when Topo was last opened on it. Written
/// at each launch, when a login begins or ends, and, for an app that stays up, at a foreground a
/// day or more after the last. A login's end is told by its teardown (`follow`), which runs before
/// the cache says signed out, so it is given the answer. It carries no key and no address:
/// nothing pairs with a phone by it.
@MainActor
enum DeviceRecord {
    private static var written: (at: Date, signedIn: Bool)?
    static let interval: TimeInterval = 24 * 3600

    static func follow(_ login: LoginLife, database: any RecordDatabase = AppRecords.database(), device: DeviceID = DeviceIdentity.current,
                       ensureZone: @escaping @Sendable () async throws -> Void = AppRecords.ensureZone) {
        login.onEnd(awaiting: { await keep(database: database, device: device, ensureZone: ensureZone, signedIn: { false }) })
    }

    static func keep(database: any RecordDatabase = AppRecords.database(), device: DeviceID = DeviceIdentity.current,
                     ensureZone: @escaping @Sendable () async throws -> Void = AppRecords.ensureZone,
                     signedIn: @escaping @MainActor () -> Bool = { LoginCache.standard.isSignedIn }, now: Date = Date()) async {
        let says = signedIn()
        if let written, written.signedIn == says, now.timeIntervalSince(written.at) < interval { return }
        written = (now, says)
        do {
            try await ensureZone()
            _ = try await DeviceDirectory(database: database).register(
                Device(id: device, name: UIDevice.current.name, kind: UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone,
                       publicKey: "", registeredAt: now, seenAt: now, signedIn: says,
                       build: BuildFacts.current[BuildFacts.buildVariable], commit: BuildFacts.current[BuildFacts.commitVariable]))
        } catch {
            // The next foreground tries again.
            written = nil
            return
        }
        // The login changed while this was on its way, and this may have landed over what was
        // written of the change.
        if signedIn() != says {
            written = nil
            await keep(database: database, device: device, ensureZone: ensureZone, signedIn: signedIn, now: now)
        }
    }
}
