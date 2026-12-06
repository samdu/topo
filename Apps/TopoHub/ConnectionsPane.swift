import AppKit
import SwiftUI
import TopoMind

/// The menu's Connections (`HubConnections`, `docs/hub.md`, *Connections on the hub*): GitHub and
/// 1Password as this Mac's keychain holds them, read again each time the pane opens, since iCloud
/// Keychain says nothing as a token arrives from the phone. GitHub is connected on the phone and
/// reaches this Mac by sync; 1Password can be pasted here too.
struct ConnectionsPane: View {
    @Environment(HubModel.self) private var hub
    @State private var pasted = ""

    private var connections: HubConnections { hub.connections }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            github
            onePassword
        }
        .padding(.top, 4)
        .onAppear { connections.refresh() }
    }

    private var github: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("GitHub").font(.subheadline.weight(.semibold))
                Spacer()
                switch connections.github {
                case .connected, .failed:
                    Button("Disconnect…") {
                        if Self.confirm("Disconnect GitHub?", "Topo forgets the token on this Mac and on your other devices it synced to through iCloud Keychain. GitHub keeps the authorization until you revoke it at github.com/settings/applications.") {
                            connections.disconnectGitHub()
                        }
                    }
                    .controlSize(.small)
                case .disconnected:
                    EmptyView()
                }
            }
            switch connections.github {
            case .connected(let login):
                Text("Connected as \(login), through your iCloud Keychain.").font(.caption).foregroundStyle(.secondary)
            case .disconnected:
                Text("Not connected. Connect GitHub on your iPhone in Topo's Settings › Connections; it reaches this Mac through iCloud Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            case .failed(let words):
                Text(words).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var onePassword: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("1Password").font(.subheadline.weight(.semibold))
                Spacer()
                switch connections.onePassword {
                case .connected, .failed:
                    Button("Disconnect…") {
                        if Self.confirm("Disconnect 1Password?", "Topo forgets the service-account token on this Mac and on your other devices it synced to through iCloud Keychain. Revoke the service account in 1Password too: a copy of its token taken while it was connected keeps working until you do.") {
                            connections.disconnectOnePassword()
                        }
                    }
                    .controlSize(.small)
                case .verifying:
                    Button("Cancel") { connections.cancelOnePassword() }.controlSize(.small)
                case .disconnected:
                    EmptyView()
                }
            }
            switch connections.onePassword {
            case .connected(let vaults):
                Text("Reads \(vaults) when you ask, through a service account kept in your iCloud Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            case .verifying:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking the token with 1Password…").font(.caption).foregroundStyle(.secondary)
                }
            case .disconnected, .failed:
                if case .failed(let words) = connections.onePassword {
                    Text(words).font(.caption).foregroundStyle(.red)
                }
                Text("Make a service account for the one vault Topo may read, read-only, and paste its token here.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    SecureField("ops_…", text: $pasted)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(check)
                    Button("Check", action: check)
                        .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Link("Create a service account", destination: HubConnections.onePasswordServiceAccounts).font(.caption)
            }
        }
    }

    /// Hands the paste over and forgets it here: the field never holds a token past its check.
    private func check() {
        let token = pasted
        pasted = ""
        connections.connectOnePassword(pasted: token)
    }

    /// A Disconnect's confirmation, as the system's alert over the menu.
    @MainActor private static func confirm(_ title: String, _ message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Disconnect").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
