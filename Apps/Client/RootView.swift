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
        let screen = Screen.of(role: roleSelector.role, undecided: roleSelector.undecided,
                               signedIn: signIn.phase == .signedIn)
        ZStack {
            if let held = screen.signIn {
                // One sign-in screen, held or not, so the role being kept under it lets go of the
                // button without making the screen again. Held, the role is open and iCloud has
                // not answered: the line says what is the matter, and the button waits for a role,
                // so a sign-in never completes before the decision (`RoleSelector.decide()`,
                // a login as evidence).
                SignInView(held: held != nil).environment(\.turnImageFiles, nil)
                    .safeAreaInset(edge: .top) {
                        if let held { RouteNotice(words: Screen.heldWords(held)) }
                    }
            } else {
                switch screen {
                case .deciding:
                    DecidingView(words: nil)
                case .waiting(let trouble):
                    DecidingView(words: Screen.waitingWords(trouble))
                case .viewer:
                    viewer
                case .chat:
                    // Signed in, it is the chat, which asks the first-run question itself once the
                    // log has been read and holds nothing (`FirstRun.asks`): a returning person's
                    // log has turns, and nothing here knows that before the read.
                    ChatView()
                case .signIn, .signInHeld:
                    EmptyView()
                }
            }
        }
        // The decision is asked behind whichever screen shows while the role is open, so a first
        // launch with no route goes on by itself once iCloud answers. A kept role never runs it.
        // On the stack, whose identity does not change with the screen, so it is not begun again
        // as the screen changes.
        .task(id: roleSelector.role == nil) {
            if roleSelector.role == nil { await roleSelector.keepDeciding() }
        }
        #elseif os(watchOS)
        WatchRootView()
        #elseif os(tvOS)
        TVRootView()
        #else
        ViewerPlaceholder()
        #endif
    }

    #if os(iOS)
    /// A viewer holds no login and keeps nothing waiting. One found here (the keychain outlives a
    /// delete of the app while the lease or the role record names another device or says viewer;
    /// a demotion decided at launch leaves an outbox on disk) puts what was waiting into the log
    /// as a limb's turns and drops the login. A viewer holds no login, so it draws no picture from
    /// a home a login left behind.
    private var viewer: some View {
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
                                runTeardowns: { LoginLife.shared.runTeardowns() },
                                forgetSurfaces: { SurfaceReloader.shared.forget(SurfaceStore.shared(), because: .viewerArrival) },
                                forgetConnections: { connections.forget() },
                                forgetLogin: { signIn.signOut(unfinished: connections.unforgotten) }).act()
        }
    }
    #endif

    /// What the root shows, from the role, why it is still open, and whether this device holds a
    /// login. A kept role is the viewer, the sign-in or the chat; an open one
    /// is the checking screen until an attempt to decide has run out or failed, and then the
    /// sign-in held, or, with a login the keychain kept, the waiting screen. Never the chat while
    /// the role is open.
    enum Screen: Equatable {
        case deciding
        case signInHeld(RouteTrouble)
        case waiting(RouteTrouble)
        case viewer
        case signIn
        case chat

        /// The sign-in screen, held (the trouble it is held for) or not (nil); nil for any other.
        var signIn: RouteTrouble?? {
            switch self {
            case .signIn: return .some(nil)
            case .signInHeld(let trouble): return .some(trouble)
            default: return nil
            }
        }

        static func of(role: RoleSelector.Role?, undecided: RouteTrouble?, signedIn: Bool) -> Screen {
            switch role {
            case .viewer?: return .viewer
            case .primary?: return signedIn ? .chat : .signIn
            case nil:
                guard let undecided else { return .deciding }
                return signedIn ? .waiting(undecided) : .signInHeld(undecided)
            }
        }

        /// The line over the held sign-in: what is the matter, and when the button will work.
        static func heldWords(_ trouble: RouteTrouble) -> String {
            "\(trouble.words) You can sign in with Claude once \(awaited(trouble))."
        }

        /// The waiting screen's words, for a login the keychain kept.
        static func waitingWords(_ trouble: RouteTrouble) -> String {
            "\(trouble.words) Topo starts as soon as \(awaited(trouble))."
        }

        /// What the screen waits for: iCloud, or, for a failure of the records on this phone,
        /// which iCloud has no part in, the records.
        private static func awaited(_ trouble: RouteTrouble) -> String {
            trouble.kind == .failed ? "Topo can read its records" : "iCloud answers"
        }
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
/// First launch, before the records have said what this device is: checking iCloud, or, with a
/// login the keychain kept, waiting for it with the words saying why. The decision is asked
/// behind it by the root (`RoleSelector.keepDeciding`), not here.
struct DecidingView: View {
    @Environment(\.look) private var look
    var words: String?

    var body: some View {
        VStack(spacing: look.launch.spacing) {
            OctopusMark().frame(width: look.launch.markSize, height: look.launch.markSize)
            ProgressView()
            Text(words ?? "Checking iCloud for your other devices…")
                .font(look.launch.font)
                .foregroundStyle(look.launch.ink)
                .multilineTextAlignment(.center)
                .frame(maxWidth: look.launch.maximumWidth)
        }
        .padding(look.launch.padding)
    }
}

/// What is the matter on a first launch whose role is still open, and what the person can do,
/// over the held sign-in.
struct RouteNotice: View {
    @Environment(\.look) private var look
    var words: String

    var body: some View {
        Text(words)
            .font(look.launch.font)
            .foregroundStyle(look.launch.ink)
            .multilineTextAlignment(.center)
            .frame(maxWidth: look.launch.maximumWidth)
            .padding(look.launch.padding)
            .accessibilityIdentifier("route-notice")
    }
}
#endif
