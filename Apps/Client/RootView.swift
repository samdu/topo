import SwiftUI
import TopoAuth

/// An iPhone or iPad signed in to Claude shows the chat, and so does one that is not when the
/// person has Topo on another device, which answers what is said here. Only one with nobody to
/// answer it shows the sign-in instead (`Arrival`). The watch and TV never sign in.
struct RootView: View {
    #if os(iOS)
    @Environment(SignIn.self) private var signIn
    @Environment(Arrival.self) private var arrival
    @Environment(\.scenePhase) private var scenePhase
    #endif

    var body: some View {
        #if os(iOS)
        @Bindable var arrival = arrival
        let signedIn = signIn.phase == .signedIn
        Group {
            if signedIn || arrival.others == true {
                // The chat asks the first-run question itself once the log has been read and holds
                // nothing (`FirstRun.asks`): a returning person's log has turns, and nothing here
                // knows that before the read. A login's beginning and end each begin the chat
                // again, since its answering loop ends with the login. With no login there is no
                // guest's home to draw a picture from.
                if signedIn {
                    ThingsBeside { ChatView() }.id(true)
                } else {
                    ThingsBeside { ChatView() }.environment(\.turnImageFiles, nil).id(false)
                }
            } else if arrival.others == nil {
                DecidingView(trouble: arrival.trouble)
            } else {
                SignInView().environment(\.turnImageFiles, nil)
            }
        }
        .sheet(isPresented: $arrival.signingIn) {
            NavigationStack {
                SignInView().toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Not now") { signIn.cancel(); arrival.signingIn = false }
                    }
                }
            }
        }
        .onChange(of: signedIn) { _, now in if now { arrival.signingIn = false } }
        // Another device may have come or gone since this was last known, and a read that failed
        // is asked again, whatever is on screen meanwhile.
        .task(id: [signedIn, scenePhase == .active]) {
            guard scenePhase == .active else { return }
            await arrival.keepLooking(unless: { if case .approving = signIn.phase { true } else { false } })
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
/// First launch, before the records have said whether the person has another device. `RootView`
/// reads again while iCloud is out of reach, and this says so.
struct DecidingView: View {
    var trouble: String?

    var body: some View {
        VStack(spacing: 12) {
            OctopusMark().frame(width: 64, height: 64)
            ProgressView()
            Text(trouble == nil ? "Checking iCloud for your other devices…" : "Couldn't check iCloud: \(trouble!)")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}
#endif
