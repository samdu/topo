import SwiftUI
import TopoAuth

/// The client's role is decided at first launch from the CloudKit records (`RoleSelector`): a
/// phone or pad becomes primary and shows sign-in when nothing is primary yet, and a viewer
/// otherwise. The watch and TV are always viewers.
struct RootView: View {
    #if os(iOS)
    @Environment(SignIn.self) private var signIn
    @Environment(Harness.self) private var harness
    @Environment(Memory.self) private var memory
    @Environment(Connections.self) private var connections
    #endif
    #if os(iOS)
    @Environment(RoleSelector.self) private var roleSelector
    #endif

    var body: some View {
        #if os(iOS)
        switch roleSelector.role {
        case nil:
            DecidingView(trouble: roleSelector.trouble) { await roleSelector.decide() }
        case .viewer:
            // A viewer holds no login and keeps nothing waiting. One found here (the keychain
            // outlives a delete of the app while the lease or the role record names another
            // device or says viewer; a demotion decided at launch leaves an outbox on disk)
            // puts what was waiting into the log as a limb's turns and drops the login.
            // A viewer holds no login, so it draws no picture from a home a login left behind.
            ViewerRootView().environment(\.turnImageFiles, nil).task {
                #if DEBUG
                // A debug launch that sends takes primary as the viewer's control does, before
                // the arrival would drop the login it was launched with (`DebugRun.takePrimary`).
                if await DebugRun.takePrimary(roleSelector, adopt: { harness.adopt($0) }) { return }
                #endif
                await ViewerArrival(moveEpoch: { LoginLife.shared.moveEpoch() },
                                    forgetShares: { ShareStore.shared()?.close() },
                                    holdsLogin: { signIn.phase == .signedIn || harness.hasWaiting },
                                    demoteHarness: { await harness.demote() },
                                    forgetMemory: { memory.forget() },
                                    loginStands: { LoginLife.shared.standing },
                                    runTeardowns: { LoginLife.shared.runTeardowns() },
                                    forgetSurfaces: { SurfaceReloader.shared.forget(SurfaceStore.shared(), because: .viewerArrival) },
                                    forgetConnections: { connections.forget() },
                                    forgetLogin: { signIn.signOut(unfinished: connections.unforgotten) }).act()
            }
        case .primary:
            // Signed in, it is the chat, which asks the first-run question itself once the log
            // has been read and holds nothing (`FirstRun.asks`): a returning person's log has
            // turns, and nothing here knows that before the read.
            if signIn.phase != .signedIn {
                SignInView().environment(\.turnImageFiles, nil)
            } else {
                ThingsBeside { ChatView() }
            }
        }
        #elseif os(watchOS)
        WatchRootView()
        #elseif os(tvOS)
        TVRootView()
        #else
        ViewerPlaceholder()
        #endif
    }
}

/// What a viewer shows: only a "connected to" line.
struct ViewerPlaceholder: View {
    var body: some View {
        VStack(spacing: 12) {
            OctopusMark().frame(width: 64, height: 64)
            Text("Waiting to pair").font(.headline)
            Text("Sign in on your iPhone and this device will follow.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}

#if os(iOS)
/// First launch, before the records have said what this device is. Reads again on its own
/// while iCloud is out of reach, and says so.
struct DecidingView: View {
    var trouble: String?
    var decide: () async -> Void

    var body: some View {
        VStack(spacing: 12) {
            OctopusMark().frame(width: 64, height: 64)
            ProgressView()
            Text(trouble == nil ? "Checking iCloud for your other devices…" : "Couldn't check iCloud: \(trouble!)")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .task {
            while !Task.isCancelled {
                await decide()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}
#endif
