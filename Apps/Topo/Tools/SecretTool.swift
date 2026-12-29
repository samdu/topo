import Foundation
import TopoAuth
import TopoTools

/// `topo secret` on the phone (`TopoTools`' `SecretTool`, which the hub serves too): `op` in the
/// guest, refused while a clear the keychain refused at a sign-out stands, and connected in
/// Settings.
extension SecretTool {
    /// `leftBehind`: a clear refused at a sign-out, a takeover or a demotion; while it stands the
    /// token is an earlier login's, and `op` is not run with it. `requests`: where a request waits
    /// on no clear of the token and a clear ends it (`Connections.secrets`).
    init(store: any ConnectionStore, onePassword: any OnePasswordRunning, leftBehind: ConnectionsLeftBehind = ConnectionsLeftBehind(),
         requests: SecretRequests = SecretRequests()) {
        self.init(store: store, onePassword: onePassword, refusal: { leftBehind.words }, requests: requests, connectIn: SecretTool.phone)
    }
}
