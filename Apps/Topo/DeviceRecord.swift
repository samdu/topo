import Foundation
import TopoCore
import UIKit

/// This iPhone's or iPad's own `Device` record: what tells the person's other devices that it is
/// there, its kind, and when Topo was last opened on it. Written at each launch and, for an app
/// that stays up, at a foreground a day or more after the last. It carries no key and no address:
/// nothing pairs with a phone by it.
@MainActor
enum DeviceRecord {
    private static var written: Date?
    static let interval: TimeInterval = 24 * 3600

    static func keep(database: any RecordDatabase = AppRecords.database(), device: DeviceID = DeviceIdentity.current,
                     ensureZone: @escaping @Sendable () async throws -> Void = AppRecords.ensureZone, now: Date = Date()) async {
        if let written, now.timeIntervalSince(written) < interval { return }
        written = now
        do {
            try await ensureZone()
            _ = try await DeviceDirectory(database: database).register(
                Device(id: device, name: UIDevice.current.name, kind: UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone,
                       publicKey: "", registeredAt: now, seenAt: now))
        } catch {
            // The next foreground tries again.
            written = nil
        }
    }
}
