import Foundation
import Security
import TopoAuth
import TopoCore
import TopoTools

/// Every key and token this Mac holds, for the conversation it hands to a phone to have none of them
/// in it (`NativeBrain.handOver`): the connections', the Things' that synced here, the tool
/// service's, and each value its mind was answered by `topo secret` (`AnsweredSecrets`).
enum HubSecrets {
    /// Nil when one cannot be read, and then no conversation is handed over.
    static func held(connections: any ConnectionStore, tools: String?) async -> [String]? {
        do {
            // Security's calls block.
            return try await Task.detached {
                try ConnectionService.allCases.compactMap { try connections.load($0)?.token } + things() + AnsweredSecrets.shared.held()
            }.value + [tools].compactMap(\.self)
        } catch {
            Perf.mark("hub.session.secrets unread")
            return nil
        }
    }

    /// The keys the person's Things have, where the phone's `ThingKeys` syncs them to. A build not
    /// entitled to that group can have none of them.
    private static func things() throws -> [String] {
        let store = KeychainConnectionStore()
        var found: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: "\(store.service).things",
                                          kSecAttrAccessGroup: store.syncGroup, kSecAttrSynchronizable: kSecAttrSynchronizableAny,
                                          kSecUseDataProtectionKeychain: true, kSecMatchLimit: kSecMatchLimitAll,
                                          kSecReturnData: true] as CFDictionary, &found)
        if status == errSecItemNotFound || status == errSecMissingEntitlement { return [] }
        guard status == errSecSuccess, let items = found as? [Data] else { throw KeychainItem.Error(status: status) }
        return items.map { String(decoding: $0, as: UTF8.self) }
    }
}
