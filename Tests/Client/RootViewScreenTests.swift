import CloudKit
import TopoCore
import XCTest

@testable import Topo

/// What the root shows on a launch: a kept role is the viewer, the sign-in or the chat, and an open
/// role is never the chat, and never a screen with no way on once an attempt to decide has failed.
final class RootViewScreenTests: XCTestCase {
    private let offline = RouteTrouble.offline("iPhone")

    /// A kept role is the viewer, the sign-in or the chat, whatever the trouble says.
    func testAKeptRoleIsUnchanged() {
        for trouble in [nil, offline] {
            XCTAssertEqual(RootView.Screen.of(role: .viewer, undecided: trouble, signedIn: true), .viewer)
            XCTAssertEqual(RootView.Screen.of(role: .viewer, undecided: trouble, signedIn: false), .viewer)
            XCTAssertEqual(RootView.Screen.of(role: .primary, undecided: trouble, signedIn: true), .chat)
            XCTAssertEqual(RootView.Screen.of(role: .primary, undecided: trouble, signedIn: false), .signIn)
        }
    }

    /// Until an attempt has run out or failed, the checking screen, signed in or not.
    func testAnOpenRoleWithNothingWrongYetIsChecking() {
        XCTAssertEqual(RootView.Screen.of(role: nil, undecided: nil, signedIn: false), .deciding)
        XCTAssertEqual(RootView.Screen.of(role: nil, undecided: nil, signedIn: true), .deciding)
    }

    /// Once one has, the sign-in screen with its button held and the trouble said; with a login
    /// the keychain kept, the waiting screen. Never the chat while the role is open.
    func testAnOpenRoleWithTroubleIsTheHeldSignInNeverTheChat() {
        for trouble in [offline, .notAnswering] {
            XCTAssertEqual(RootView.Screen.of(role: nil, undecided: trouble, signedIn: false), .signInHeld(trouble))
            XCTAssertEqual(RootView.Screen.of(role: nil, undecided: trouble, signedIn: true), .waiting(trouble))
        }
    }

    /// The sign-in is one screen held or not, so a role kept under it does not make it again.
    func testTheSignInIsOneScreenHeldOrNot() {
        XCTAssertEqual(RootView.Screen.of(role: .primary, undecided: nil, signedIn: false).signIn, .some(nil))
        XCTAssertEqual(RootView.Screen.of(role: nil, undecided: offline, signedIn: false).signIn, .some(offline))
        XCTAssertNil(RootView.Screen.of(role: nil, undecided: offline, signedIn: true).signIn)
        XCTAssertNil(RootView.Screen.of(role: .primary, undecided: nil, signedIn: true).signIn)
    }

    /// A failure of the records on the phone is not told to wait for iCloud.
    func testAJournalFailureIsNotToldToWaitForICloud() {
        let failed = RouteTrouble(kind: .failed, words: "Topo couldn't read or write the conversation it keeps on this phone.")
        XCTAssertFalse(RootView.Screen.heldWords(failed).contains("iCloud"), RootView.Screen.heldWords(failed))
        XCTAssertFalse(RootView.Screen.waitingWords(failed).contains("iCloud"), RootView.Screen.waitingWords(failed))
    }

    /// The held screen's words say what is the matter and what the button waits for.
    func testTheHeldWordsSayWhyAndWhatToDo() {
        let words = RootView.Screen.heldWords(offline)
        XCTAssertTrue(words.contains("Airplane Mode"), words)
        XCTAssertTrue(words.contains("sign in with Claude once iCloud answers"), words)
        XCTAssertTrue(RootView.Screen.waitingWords(.notAnswering).contains("Topo starts as soon as iCloud answers"))
    }

    /// The one classifier the phone and the hub share.
    func testTheTroubleIsToldApartByKind() {
        let netDown = RecordDatabaseError.unavailable(underlying: CKError(.networkUnavailable))
        XCTAssertEqual(RouteTrouble.of(netDown, offline: false).kind, .offline)
        XCTAssertEqual(RouteTrouble.of(nil, ranOut: true, offline: true).kind, .offline)
        XCTAssertEqual(RouteTrouble.of(nil, ranOut: true, offline: false).kind, .notAnswering)
        XCTAssertEqual(RouteTrouble.of(RecordDatabaseError.unavailable(underlying: CKError(.serviceUnavailable)), offline: false).kind,
                       .notAnswering)
        XCTAssertEqual(RouteTrouble.of(RecordDatabaseError.rejected(underlying: CKError(.notAuthenticated)), offline: false).kind,
                       .noAccount)
        XCTAssertEqual(RouteTrouble.of(RecordDatabaseError.rejected(underlying: CKError(.permissionFailure)), offline: false).kind,
                       .failed)
        XCTAssertEqual(RouteTrouble.of(RecordDatabaseError.unavailable(underlying: CKError(.networkFailure)), offline: false).kind,
                       .notAnswering)
        XCTAssertEqual(RouteTrouble.of(netDown, offline: false, device: "Mac").words,
                       "This Mac is offline, so Topo can't reach iCloud. Check its Wi-Fi or network connection; Topo carries on by itself once it's back.")
    }
}
