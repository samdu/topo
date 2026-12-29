import Foundation
import TopoAuth
import TopoLink

/// Where the hub keeps its surface tokens: the keychain, because a token is
/// a credential. The rules about minting and revoking are `SurfaceTokens`
/// itself, and what a store that cannot be read or written does is
/// `SurfaceTokenKeeper`, both in `TopoLink`, where they are tested.
extension SurfaceTokenKeeper {
    /// The keychain's tokens, answered first with the bytes the hub's read off the main actor took
    /// (`HubIdentity.items`) and from the keychain after.
    static func keychain(first: Data?) -> SurfaceTokenKeeper {
        let item = KeychainItem(service: HubIdentity.service, account: "surface-tokens")
        var first: Data?? = .some(first)
        return SurfaceTokenKeeper(read: {
            if let given = first {
                first = nil
                return given
            }
            return try item.read()
        }, write: { try item.write($0) })
    }

    /// No tokens until the hub's keychain read has answered: a read on the main actor could wait on
    /// the keychain's prompt with the menu frozen.
    static func waiting() -> SurfaceTokenKeeper {
        SurfaceTokenKeeper(read: { throw Waiting() }, write: { _ in throw Waiting() })
    }

    struct Waiting: Error, CustomStringConvertible {
        var description: String { "waiting on the keychain" }
    }
}
