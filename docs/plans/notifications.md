# Notifications with buttons and detail

This plan is for #967: a notification on the phone, shown on the watch too, with up to four buttons and a longer body. Its buttons act directly. A button records an answer for whoever asked, sends a `request`, or runs one `topo` call. The phone's mind and the hub's can both send one, and whoever asked learns the answer without the person opening anything.

**The proposal in one line:**

- Every notice uses one category, `topo.notice`.
- Its buttons are set per notification where it is drawn: on the phone by a notification content extension, and on the watch by the watch app's notification controller.
- Every button is a background action, so a tap on the watch is handled on the phone, not on the watch.
- A tap creates the notice's one answer record in CloudKit.
- The device that sent the notice does what the button says: the phone, or the hub on the home network.

## Global Constraints

- **The owner's word, 2026-12-14** (relayed to this item): "notifications with action buttons and expandable detail, on the phone and mirrored to the watch ... The buttons act directly (request, run, or a reply to the asking agent), never a turn to Topo by default."
- **#967, *Done when*:** "the PM's "start the sprint?" can be sent as a notification, answered [OK] from the watch, and the PM learns the answer without [the owner] opening anything."
- **#967's comment, the core primitive:**
    - "a small set of options, usually two to four, and a modest crumb of context that fits a watch screen (a line or two)"
    - "a decision has an id, can be withdrawn or superseded by the asker, and an unanswered one can expire to a default the asker names"
    - "the asker can wait on it or be told when it lands"
- **CLAUDE.md, *Invariants*:**
    - "CloudKit is truth, sockets are speed."
    - A feature that holds work under a login "registers its teardown with `LoginLife.onEnd` ... and guards a completion that lands after an await with the epoch it took before (`let epoch = login.epoch … guard epoch.isCurrent`) rather than a counter of its own".
- **CLAUDE.md, *Where the risk lives*, the widget's or control's `request`:** "a credential header holding anything but one secret's reference, a URL carrying a user or password, a secret, header value, query, body or response in a tap, a listing or a log line, a request sent twice by the app, followed through a redirect or run past its 10 s deadline". A notice's `request` is held to the same words wherever it is sent.
- **CLAUDE.md, the same section, a cue:** "a cue that becomes two turns or none". A notice's `turn` button is a cue.
- **CLAUDE.md, the same section, a timer's press:** "kept and drained the same way and does run on a locked phone". A notice's `turn` button is kept and drained as that press is.
- **CLAUDE.md, the same section, the inbox:** "a batch dropped when the mind refused it". The inbox heading says the words were "not typed by the person".
- **What the hub may run:** `RemoteCallRunner.allowed` is the whole of what the hub may make the phone run.
- **Apple, where an action is handled** ([Adding actions to notifications on watchOS](https://developer.apple.com/documentation/watchos-apps/adding-actions-to-notifications-on-watchos)):
    - "The system always handles foreground actions on the device where the user selected the action."
    - "The system always handles background actions on the device that was the notification's target."
- **Apple, action identifiers:** "All of your action objects must have unique identifiers" ([Declaring your actionable notification types](https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types)). A button's identifier is `<notice>.<button>`.
- **Apple, the push budget:**
    - "the maximum payload size is 4 KB (4096 bytes)" ([Generating a remote notification](https://developer.apple.com/documentation/usernotifications/generating-a-remote-notification)).
    - `desiredKeys` carry "a maximum of three keys", and CloudKit may truncate a string over 100 characters ([desiredKeys](https://developer.apple.com/documentation/cloudkit/cksubscription/notificationinfo-swift.class/desiredkeys)).
    - A pruned push drops the desired keys before the alert body ([CKNotification.isPruned](https://developer.apple.com/documentation/cloudkit/cknotification/ispruned)).
- **The repo is public:** no person, host or mesh address appears in code, help or docs. Examples use `example.com`.

## Review Focus

Each entry is pinned to the test that catches it, in the slice named.

1. **Two answers for one notice.**
    - The answer is one record per notice (`NoticeAnswer`). It is created once, and afterwards changed only by a compare-and-set to mark it done.
    - The first to create it wins: a tap, a withdrawal or an expiry. The rest are `taken`.
    - Pin: `NoticeAnswerTests.firstWriterWins` over `RecordDatabaseContract`'s stores, the on-disk journal included (slice 3).
2. **A create that ran out but landed.**
    - Each tap mints a nonce and journals it in the app group before the create, as an owed answer.
    - The record carries that nonce. A retry that finds a record with its own nonce knows it won. A record with any other nonce is `taken`.
    - So a create that "may still be applied" (`RecordDatabase`) neither loses the tap nor its action, and no tap is lost to a suspension mid-create.
    - Pin: `NoticeActionsTests.landedButLostCreateStillActs` on `HoldingDatabase.holdNextSave(landing: true)` (slice 4).
3. **A button's action done twice.**
    - The doer marks the record done, by compare-and-set, before it acts. A redelivered response, a second push or the hub's sweep therefore acts at most once.
    - Pins: `NoticeActionsTests.redeliveredResponseActsOnce` and `HubNoticeTests.pushAndSweepActOnce` (slice 5).
4. **An action done late.**
    - The doer acts only within 10 minutes of the tap, by the tap's time on the record. Past that, it marks the answer `late` and does nothing.
    - The phone's owed retry and the hub's sweep are both held to this.
    - Pins: `NoticeActionsTests.lateAnswerNotActed` and `HubNoticeTests.sweepPastTenMinutesNotActed` (slice 5).
5. **A tap after the expiry.**
    - The notice carries its expiry: in the app group for a phone notice, and in the push for a hub notice.
    - A tap after it creates the answer as the default, `expired`, never as the tap's button.
    - A tap is judged by the tap's own time, journalled with the owed answer, never by the time of a retry. A tap made before the expiry whose create failed and is sent again after the expiry is still sent as the tap's answer. It wins only if no expiry, withdrawal or other tap created the record first (Review Focus 1); otherwise it is `taken`.
    - A hub notice's push carries its default's position (*How a notice travels*), so a phone that never read the record can still create the default.
    - No one runs the default's `do`, since nobody pressed it.
    - Pins: `NoticeActionsTests.tapAfterExpiryAnswersDefault`, `retryAfterExpiryKeepsEarlierTap` and `uncachedHubNoticeExpiresToDefault` (slice 4).
6. **A sensitive button pressed on a locked phone without the unlock.**
    - The action carries `.authenticationRequired` when `WidgetAction.unlockReason` names its `do`, when it says `"unlock": true`, or under `--unlock`.
    - The handler judges the rule again from the notice. It reads "unlocked" as the phone's protected data being available at the handler's start: `isProtectedDataAvailable` "is [false] if data protection is enabled and the device is currently locked" ([isProtectedDataAvailable](https://developer.apple.com/documentation/uikit/uiapplication/isprotecteddataavailable)). It does nothing for a response without it. So a sensitive button tapped on the watch while the phone is locked in a pocket does nothing and says so on its tap line.
    - A `run` on a tap that did not come unlocked runs on the table that refuses a lock's or a door's `home` target (`WidgetActions`' `table`). One that came unlocked runs on `unlockedTable`, which sets them, as `WidgetTaps` chooses for a widget.
    - The unlock reading is journalled with the tap. A retry takes it from the journal and judges no unlock again, so a tap that did not come unlocked never runs on `unlockedTable` at a later foreground, and a sensitive tap that did is not dropped by a retry while the phone is locked.
    - Pins add `NoticeActionsTests.unlockedLockTargetRuns` and `retryKeepsTapsUnlockReading` (slice 5).
    - Pins: `NoticeActionsTests.sensitiveWithoutUnlockDoesNothing` and `NotifyToolTests.actionCarriesUnlock` (slices 4, 5).
7. **A notice outliving its login.**
    - Notices, owed answers and `turn` presses are kept under the door's login (`ShareStore`, as `TimerPresses` keeps a press), not under the in-memory epoch.
    - Sign-out removes them and their notifications (`LoginLife.onEnd`).
    - A tap or an owed retry under another login, or signed out, does nothing and leaves only a tap line.
    - Pin: `NoticeActionsTests.tapAfterSignOut` with `SigningOut.midFlight` (slice 4).
8. **A hub notice reaching what the hub may not.**
    - A hub notice's `run` is judged against `RemoteCallRunner.allowed` at the send and again at the doing.
    - A notice the hub sends through `topo --device iphone notify` is judged on the phone with the same rules as a hub notice, since the call says it came from the hub.
    - Pins: `HubNoticeTests.runOutsideAllowedRefused` and `NotifyToolTests.remoteCallNoticeJudgedAsHubs` (slice 5).
9. **Words in a log.** A tap line or mark carries the notice id, the button id, the kind and the status. It never carries a title, the detail, a URL, a header or a body. Pins: `NoticeActionsTests.tapLineCarriesNoWords` and `HubNoticeTests.markCarriesNoWords` (slice 4).
10. **A `turn` button that becomes two turns or none.**
    - It is kept as a timer's press is: a `Share` under a nonce minted once for the tap and journalled with the owed answer, drained through the store.
    - The share is kept before the answer is marked done. A turn's retry never keeps it again blindly. It settles in this order, before the 10-minute window of Review Focus 4 is applied:
        1. A share of the nonce is in the store: the turn stands, so the answer is marked done as kept.
        2. The nonce is on the line or in the log (`line.said`): the share was drained, so the answer is marked done as kept, with no re-keep.
        3. The log has not been read yet: the answer stays owed until it has.
        4. Only then is the window applied, and only then is the share kept.
    - So a process ended between the keep and the mark makes one turn, and is never marked `late` or failed while that turn is sent.
    - A re-keep of a drained nonce would be refused by `Harness.willSend` and then left in the store (`ShareInbox.drainOnce` removes a share only once it is queued), taking one of its 16 places for good. This order never makes one.
    - `ShareStore.keep` is also made idempotent, as a guard. After its door check, and for a share of the door's login, it asks under its lock whether a share of that nonce is already there, before any capacity check. If one is, the keep succeeds and writes nothing. Today it moves a second staging folder onto the first and throws.
    - The share is of a new kind, `.notice`, with the notice and the button in `from` and the mind's words for the button in `text`, kept at the send under the door's login as a timer's are. Its marking line is `notice <id>: <button title>`, ahead of the words.
    - A keep the store refuses (`tooMany`, signed out) marks the answer done with a failed status. That happens only when no share of the nonce stands, which is checked before the refusal, so a failed status never goes with a turn that is sent.
    - Pins: `NoticeActionsTests.turnTapIsOneTurn` (a redelivery and a second drain), `turnKeptThenKilledBeforeDone`. That test covers the restart at the boundary in four cases: the share still kept, already drained, kept in a full queue, and retried past the 10-minute window. Each case asserts the answer's status, that exactly one turn reaches the line, and that no share is left in the store. and `turnRefusedByStoreSaysSo` (slice 5).
11. **A button drawn that the notice does not hold.** The content extension and the watch controller draw buttons only from a payload `NoticeButtons` reads whole, and draw none from one it refuses or finds cut. The watch controller draws no foreground button. Pins: `NoticeButtonsTests.cutPayloadDrawsNoButtons` and `NoticeButtonsTests.watchDrawsNoForegroundButton` (slice 1).

## The forms

`topo notify` keeps every form it has and gains these:

```
topo notify TITLE [BODY] [--detail TEXT] [--action ID:TITLE]... [--actions JSON] [--unlock]
            [--expires SPAN --default ID] [--at DATE | --in SPAN]
topo notify answer ID            the notice's answer, or "none yet"
topo notify answers              the last day's answers, newest first
topo notify wait ID [--timeout SPAN]
                                 the answer as soon as it lands, or "none yet" at SPAN
topo notify cancel ID            withdraws it, pending or shown
```

- **`BODY`** is the crumb, the line or two a banner shows. A watch's short look shows the title alone ([Presenting notifications on Apple Watch](https://developer.apple.com/documentation/watchos-apps/presenting-notifications-on-apple-watch)), so the title carries the question.
- **`--detail`** is the rest, after a blank line (*The detail*). The limit is 2,000 characters from the phone; the hub's limits are under *How a notice travels*.
- **`--action ID:TITLE`** is a button that records an answer and does nothing else.
    - `ID` is a lowercase word up to 16 characters, and `TITLE` is up to 32.
    - A notice has up to four buttons.
    - A watch's double tap presses the first non-destructive button. The mind therefore puts first the answer that is safe to give by accident. Where none is safe, it uses `--unlock`.
- **`--unlock`** asks for the unlock on every button.
- **`--actions JSON`** writes the buttons as a document:

    ```json
    [{"id": "ok", "title": "OK"},
     {"id": "lights", "title": "Lights off", "do": {"kind": "run", "topo": ["home", "set", "hall", "off"]}},
     {"id": "ping", "title": "Tell the server", "do": {"kind": "request", "method": "POST", "url": "https://example.com/hook", "body": "ok"}},
     {"id": "no", "title": "Dismiss", "destructive": true}]
    ```

    - `do` is a widget's action, read by the widget's reader (`WidgetAction`) and judged at the send as `topo widget set` judges one.
    - `run`, `request`, `turn`, `url` and `open` are taken. That reader falls back to `open` for what it cannot read, so a button that was not written as `open` but reads as one is refused at the send with the reader's note.
    - `url` and `open` are foreground buttons, which the phone draws and the watch does not (*The category and its buttons*).
    - A button without `do` is an answer. Every button records its id as the answer, whatever else it does.
    - A `turn` is a turn only because the document names one. It is a phone notice's alone.
- **`--expires SPAN --default ID`:** an unanswered notice is answered `ID`, marked `expired` (*Lifetime*). `ID` is one of the notice's buttons, since a hub notice's push names the default by its position.
- **`wait`** waits 60 s by default. It answers by reading the record every 2 s, and earlier when the answer's push wakes it. The phone's `topo` call is bounded at 90 s (`ToolService.defaultBound`) and the hub's at 190 s, so 60 s fits both. An asker that will wait longer calls it again.
- **Reserved titles:** `answer`, `answers` and `wait` join `list`, `cancel`, `delivered`, `settings` and `taps` as words a notification is not titled.
- **`topo decide`**, the issue comment's name for this, is not a second tool. A decision is `topo notify` with `--action`, and help says so.
- **The hub's forms** are the same, less `--at` and `--in`, which the hub has never had (`docs/hub.md`), and less `turn`, `url` and `open` (*Both sides*).
- **A notice the hub sends by remote call** (`topo --device iphone notify`) is held to the hub's forms: no `turn`, `url` or `open`, as Review Focus 8 judges it.
- **A call that needs Topo in front** (`WidgetAction.needsFront`, today `files pick`) is refused as a `run` at the send: a notice's tap runs in the background, and the unlock does not bring Topo forward. Pin: `NotifyToolTests.needsFrontRefusedAtSend`, on the phone's own send and on a remote call's (slice 4).

## The category and its buttons

`topo.notice` is registered at launch by the phone and the watch apps. It carries no actions of its own and has `.customDismissAction`. Each notification's buttons are set where it is drawn.

**On the phone**, a new notification content extension, `TopoNotice`, lists `topo.notice` in `UNNotificationExtensionCategory`.

- It reads the buttons with `NoticeButtons` and sets them with `NSExtensionContext.notificationActions` (iOS 12; [notificationActions](https://developer.apple.com/documentation/foundation/nsextensioncontext/notificationactions), a page with no discussion).
- It reads them from the notification's `userInfo`, for both kinds: their ids, titles and flags (unlock, destructive, foreground), and no `do`. A phone notice's `do` stays in the app group. The watch cannot reach that group, and a forwarded notification brings its `userInfo` with it.
- The system shows actions in the full interface a press opens ([Customizing the appearance of notifications](https://developer.apple.com/documentation/usernotificationsui/customizing-the-appearance-of-notifications)), which is where the extension runs.
- It implements no `didReceive(_:completionHandler:)`, so "the system delivers the selected action to your app for handling" ([UNNotificationContentExtension](https://developer.apple.com/documentation/usernotificationsui/unnotificationcontentextension)).

**On the watch**, `TopoWatch` gets a `WKNotificationScene` for `topo.notice`. Its controller sets `notificationActions` in `didReceive(_:)`.

- Apple's text: "Use this array to dynamically update the list of actions associated with a notification. You can only change this property during the `didReceive(_:)` method" ([notificationActions](https://developer.apple.com/documentation/watchkit/wkusernotificationinterfacecontroller/notificationactions), watchOS 5).
- The watch guide describes the same property more narrowly, to "dynamically disable any of these actions" ([Adding actions to notifications on watchOS](https://developer.apple.com/documentation/watchos-apps/adding-actions-to-notifications-on-watchos)). Whether a watch can add actions it was never registered with is the first thing slice 2's device round asks.
- The watch's other documented route is a dynamic interactive interface: buttons in the content area that call the controller ([Customizing your long-look interface](https://developer.apple.com/documentation/watchos-apps/customizing-your-long-look-interface)). That route runs code on the watch, so a tap there would be handled on the watch, and it is not taken.

**The watch draws background buttons only.** On a notification the phone posted and the system forwarded, a background action runs "in the background on their iPhone", while a foreground one runs "on the device where the user selected the action". A foreground button tapped on the watch would run on a watch that cannot open Topo, a page or a Shortcut.

- `run`, `request`, `turn` and an answer are background actions everywhere. A `turn` is kept in the background as a timer's press is.
- `url` and `open` are `.foreground`. The phone's extension draws them, and the phone opens them once Topo is in front. The watch's controller leaves them out.

Each action's options come from the button: `.authenticationRequired` as *Authentication* says, and `.destructive` from the document.

**What slice 2's device round settles:**

1. Does a watch app's scene draw a notification the phone posted and the system forwarded?
2. Can the watch add actions with `notificationActions`, or only disable registered ones?
3. Does a tap on such an action on the watch reach the phone's delegate with its identifier?
4. Does a double tap press an action set this way?
5. Is the hub's iCloud alert shown on the watch as forwarded from the phone, or delivered to the watch app directly? If directly, its background action is handled on the watch.
6. Does a hub notice at the push budget arrive whole, on the phone and on the watch? Does a phone notice's `userInfo` reach the watch's controller when it is forwarded?
7. What does `.authenticationRequired` ask of a watch on the wrist, and of the phone locked in a pocket, when tapped on the watch?

**The fallback**, if questions 1–3 fail: a category per notice, `topo.notice.<id>`, with its actions registered on the phone before the notification is posted. This is Apple's documented route ("Create the category and actions on the notification's target").

- It works only for a notification the phone posts.
- A hub notice then reaches the phone as a durable `Notice` record the phone posts when it next reads it (a push, a launch, the foreground). The hub's plain alert is the visible fallback until then.
- The watch's scene is dropped.

If question 5 finds the watch handles a hub notice's tap itself, `TopoWatch` gets a delegate that creates the answer (it already writes to the store, `WatchCues`) and does nothing else. That is safe for a hub notice, whose `do` is the hub's.

## How a notice travels

| | Sent by the phone's mind | Sent by the hub |
|---|---|---|
| Carried by | a local notification the phone posts | a `Notice` record whose subscription push is an alert iCloud draws |
| Buttons from | the notification's `userInfo`; its `do` in the app group | the push's `desiredKeys` |
| Target | the phone | the phone (it saves the subscription; slice 2 asks about the watch) |
| A tap | creates the answer, then does the button's `do` | creates the answer and nothing more |
| `do` done by | the phone | the hub, on the answer's push or its sweep |

**A hub notice reaches the phone in any state.** iCloud draws the alert from the record's fields with no code of Topo's run, as the hub's `topo notify` does today (`AlertPush`). So a suspended or force-quit phone shows it. Its subscription is a third one beside `alert-said` and `reply-said`, which the phone saves at launch while signed in, so the push is on the phone's topic. `NotificationInfo.category` is `topo.notice`.

**The push budget** sets the hub's limits:

- **The title** comes from the record's `title`, up to 100 characters.
- **The crumb** comes from its `body`, up to 100 characters.
- **The three desired keys:**
    - The notice's id, its expiry, and its default's position (`1` to `4`).
    - The buttons' titles: each up to 20 characters, joined by a separator a title cannot hold, under 100 characters for four.
    - Each button's flags, unlock and destructive, as one character each.
- **Button ids** are positional in the push (`1` to `4`). The record maps them to the asker's ids, so `answer` and `wait` say `ok`.
- **The detail:** the hub's goes on the record, not in the push. The phone puts it in the app group when it reads the record, on a push that wakes it (a subscription saved with `content-available`, as `AlertPush`'s is). The extension shows it when it is there, and otherwise the crumb.
- **Plainly:** a hub notice opened on a phone that was not woken, or on the watch, shows the title, the crumb and the buttons, and no detail.
- **A service extension is not taken.** A push with `shouldSendMutableContent` passes through a notification service extension, used "to modify the notification's content or download content related to the extension" before it is shown ([UNNotificationServiceExtension](https://developer.apple.com/documentation/usernotifications/unnotificationserviceextension), [shouldSendMutableContent](https://developer.apple.com/documentation/cloudkit/cksubscription/notificationinfo-swift.class/shouldsendmutablecontent)). It could fetch the record and put the whole detail in the body on a phone the push did not wake.
    - The cost is a third extension target, an App ID, and CloudKit and the store's reads inside it, under a time limit Apple does not state. That is about 8 h, follow-up C.
    - What it would change on the watch is unknown: Apple's pages do not say whether a forwarded notification carries the body the service extension wrote.
- **Byte budget:** a maximal hub notice is under 1,200 bytes of fields beside the payload's own keys, under the 4 KB however wide its characters, since each field is bounded in bytes. Slice 2 sends one and a device box checks it arrives whole.

**The hub does a hub notice's buttons.** The tapped device only creates the answer: it holds none of the hub's secrets and may be away from the home network. The hub reads open answers in two ways:

- on the answer's push, a subscription the hub saves as it does `HubPush`, which works only while its mind is on;
- with a sweep every 30 s of answers not yet done to notices this hub sent (the record names the sender), while the hub runs at all, so an answer is done even when the push is late or never comes.

It marks the record done and does the `do` on the Mac within the 10-minute window (Review Focus 4):

- **`run`** is the hub's own `topo` call. A phone's tool goes through `topo --device` as now, judged against `RemoteCallRunner.allowed`.
- **`request`** follows `ControlRequest`'s rules, sent from the Mac, which is on the home network.
    - It carries no credential header in this plan. The widget grammar names a phone keychain secret (`${secret:NAME}`), and the hub has no such store.
    - A credential on the hub's requests is follow-up A: a reference grammar for the hub's 1Password and a reader change, about 6 h.

**A reply to an agent** comes back one of two ways:

- **The agent waits:** `topo notify wait ID` on the hub's Mac, answered within seconds of a tap.
- **The agent is told:** a `request` button the hub sends to an endpoint on the home network that takes it without a credential.

How an agent outside the hub's Mac runs a command there is that agent's business. Topo has no client for any mesh.

## The tap on the phone

`TopoAppDelegate`'s `userNotificationCenter(_:didReceive:)` splits the identifier into notice and button. It hands them to `NoticeActions`, built as `WidgetActions` is, with the database, the tool table, the request performer, a clock, the door and `LoginLife` handed in. The handler then:

1. **Reads the notice:** from the app group for a phone notice, from the push's `userInfo` for a hub notice. If there is none, if it was kept under another login, or if the phone is signed out, it writes a tap line and nothing else.
2. **Reads the unlock** and judges it (Review Focus 6). A retry skips this step and uses the reading journalled with the tap.
3. **Journals the owed answer** under a nonce minted here: the button, the nonce, the tap's time, the unlock reading and the login. The expiry is judged from this tap's time (Review Focus 5), here and at every retry.
4. **Creates `NoticeAnswer`:** the button, the device, the tap's time, the nonce and `done: false`.
    - If a record with another nonce is already there, the tap is `taken` and the journal entry is removed.
    - If the create fails, the journal entry stays owed. It is sent again at the next launch, foreground or push, by the same steps, and acted on only within the window.
5. **For a phone notice, does the `do`:**
    - `run`: the record is marked done, then the call goes through `ToolService.bounded` under `PermissionBroker.unasked`, as a widget's background tap does. It runs on `unlockedTable` for a tap that came unlocked and `table` otherwise (Review Focus 6). It is bounded at 25 s until the device round measures Apple's unstated background allowance.
    - `request`: the record is marked done, then the request goes through `ControlRequest.perform`.
    - `turn`: the `Share` is kept first, then the record is marked done (Review Focus 10). It is drained in the background on a locked phone, so it is one turn and works from the watch.
    - `url`, `open`: foreground buttons, on the phone alone. The record is marked done and the app opens the URL, or itself, once it is in front.
    - The status (an exit, or `0` or `1`, never words) goes on the record. A `run` or `request` marked done whose process ended before it acted, or before the status was written, stays done with no status. It is never tried again, and `answer` reads it as `not confirmed`. A `run` that met a permission never asked, which `PermissionBroker.unasked` leaves undone, is recorded `needs-permission`, so the mind can tell it from a failure and ask the person to open Topo.
6. **Removes the journal entry** and writes a tap line, through the bounded ring `SurfaceStore.appendTap` keeps for widget taps, factored out of it so a notice's tap carries no widget outcome.

All of this runs inside `beginBackgroundTask`, and the completion handler is called at the end. The notices, the journal and the taps sit in the app group's `Surfaces/` beside what widget taps read from the background. That folder is `completeUntilFirstUserAuthentication`, which a locked phone can read: "Users can respond to actions while the device is locked" ([Declaring your actionable notification types](https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types)).

## Authentication

A button carries `.authenticationRequired` in any of these cases:

- its `do` is one `WidgetAction.unlockReason` names: every `request`, a `run` of a tool in `WidgetAction.unlockTools`, or a lock's or a door's target;
- it says `"unlock": true`;
- the notice was sent with `--unlock`.

Apple: "When the user selects an action with this option, the system prompts the user to unlock the device. After unlocking, the system notifies your app of the selected action" ([authenticationRequired](https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions/authenticationrequired)).

A plain answer asks nothing by default, as a widget's `timer` does not. So someone else holding the person's phone can answer for them, and `--unlock` is the mind's to use where that matters. What the option asks when the tap is on the watch is question 7 of slice 2's round. If a sensitive button cannot be pressed from the watch, help says so.

## The detail

The crumb comes first in the body, then the detail after a blank line.

- iOS shows a banner with "two to four lines of body text" and the whole body on a press ([Customizing the appearance of notifications](https://developer.apple.com/documentation/usernotificationsui/customizing-the-appearance-of-notifications)).
- The watch's long look "is a scrollable screen that displays the notification's content and any associated action buttons" ([Presenting notifications on Apple Watch](https://developer.apple.com/documentation/watchos-apps/presenting-notifications-on-apple-watch)).
- A hub notice's detail is shown as *How a notice travels* says.
- It is plain text. A tap on the notification itself opens Topo.

## Lifetime

- **The id** is the notification's id: `topo-…` for a phone notice, and `hub-…` for a hub notice. It names the notice, its actions and its answer.
- **Withdrawn:** `cancel` creates the answer as `withdrawn` and removes the notification if this device posted it. The phone removes every delivered notice whose answer exists each time it runs, which takes away a hub notice's alert.
- **Superseded:** a new notice and a cancel of the old one.
- **Expires:** nothing runs while Topo is suspended, so the expiry lives on the record.
    - A tap after it answers the default (Review Focus 5).
    - Otherwise the first reader after it creates the default: a `wait`, an `answer`, the hub's sweep, or the phone's next run.
    - Help says the notification can outlast its expiry on the screen.
- **Dismissed:** a swipe away writes a tap line and no answer.

## Both sides

**The hub gets every form,** each judged as a hub notice, less these:

- **`--at` and `--in`.** The hub has no clock of its own for a notification, and `docs/plans/hub-parity.md` keeps scheduling on the phone.
- **`url` and `open`.** The tapped device only creates a hub notice's answer, and the hub cannot open anything on the phone. The push has no room for a URL either.
- **`turn`.** The hub's only way to make a turn is `HubMind.hear`. That puts the inbox's heading on it, which says the words are signals "not typed by the person" to be answered `NOTHING TO REPORT`. It also refuses while the mind is off, with nothing owing the turn afterwards.
    - A hub `turn` button would therefore be the inbox's defect.
    - The mind reads `answers` instead.
    - A turn of its own on the hub is follow-up B, about 6 h: a heading for answers, and a store owing them past a refusal.

**What the hub does not do:**

- **It shows no notice on the Mac.** The person is away from it by design (`docs/hub.md`), so there is nothing there to act on.
- **The watch sends no notices.** It has no tool service.

## The test seam

**The suites never reach `UNUserNotificationCenter`.** `NotificationScheduler` (the protocol `NotifyTool` already takes) grows:

- a post that carries a category and `userInfo`;
- a removal of delivered notifications;
- the delivered notifications with their `userInfo`.

Its fake, now private to `PhoneToolsTests.swift`, moves to a file of its own in `Tests/Client` and keeps everything as values.

**What else each suite tests:**

- **`NoticeButtons`** (`Apps/Shared`) is shared by the tool, the content extension and the watch controller, and the hub's push encoding is its other half. It is tested alone, the 100-character cut included.
- **`NoticeActions.handle(notice:button:)`** is what the delegate calls, since `UNNotificationResponse` cannot be made in a test. It is tested with the protected-data reading handed in.
- **`NoticeAnswer`** belongs to TopoCore and is tested against `RecordDatabaseContract` and `HoldingDatabase`.
- **The hub's `wait`, sweep and doing** run against `InMemoryRecordDatabase` with a clock handed in.

**The simulator** posts a notice and shows the extension's buttons. It has no watch forwarding, no double tap and no lock-screen unlock. A `TopoUITests` case that presses a button from the springboard is attempted in slice 4 and kept only if it passes five runs in a row.

## What needs the owner

**An App ID** for the content extension, `zone.hexagon.topo.notice`, in the developer account and the build's profiles, before slice 1's build. No new entitlement is needed.

**A production schema deploy** of the `Notice` and `NoticeAnswer` record types, before a released hub sends one. It is the owner's and permanent (`docs/testflight.md`).

**Three device rounds** on an iPhone and a paired Apple Watch:

- slice 2's round, which settles the seven questions and the route;
- slice 4's round, the PM's question end to end;
- slice 5's round, the hub's `request` and the measured background allowance.

Double tap needs an Apple Watch Series 9 or Ultra 2 ([UNNotificationAction](https://developer.apple.com/documentation/usernotifications/unnotificationaction)).

**One choice, for the PM to card:** four buttons. Apple shows up to ten "when the system has unlimited space" and two when space is limited ([UNNotificationCategory](https://developer.apple.com/documentation/usernotifications/unnotificationcategory)).

## Slices, in build order

Hours are an engineer's, and exclude the suites' wall time.

1. **The category, the extension and the watch scene** (about 10 h).
    - `NoticeButtons`, and `topo.notice` on both apps.
    - `TopoNotice`: its target in `project.yml` and the App ID.
    - The watch's scene and controller.
    - `topo notify --action` posting an answer-only phone notice whose tap writes a tap line and nothing more.
    - Review Focus 11.
2. **The hub's alert** (about 8 h).
    - The `Notice` record and its subscription, saved by the phone.
    - The push encoding within its budget.
    - The hub's `topo notify --action` sending one.
    - The hub's `--detail` kept on the `Notice` record, so the type is deployed whole. Nothing on the phone copies or shows it yet: the content extension holds no app group, and giving it one is an entitlement the owner decides in the slice that shows the detail.
    - The record's `head` carries the notice's id and the hub that sent it now, so a tap can name its sender without a fetch; its expiry and its default come with slice 4.
    - The subscription `notice-said` carries no `content-available`: nothing on the phone reads a hub notice's record yet. A subscription saved on an Apple ID is never updated (`RemotePushes` saves one only when it is missing), so the slice that wakes the phone for a hub notice saves one under a new id.
    - The tap still writes only a tap line, on both kinds of notice.
    - `topo notify taps`, which lists the tap lines (ids, kind and status), so the round can see where a tap landed.
    - `--unlock` on both sends, setting each button's unlock flag and nothing more, so question 7 has a button to ask with; the judging stays in slice 4.
    - Device boxes: the seven questions of *The category and its buttons*, each worded for the person holding the phone and the watch. Questions 1 to 4, 6's forwarding half and 7 use a phone notice and ride the PR's own build; 5 and 6's hub half need a hub notice, which a released hub sends only once the `Notice` type is deployed to production, so they are a check after that deploy and the release.
    - The verdict goes to the PM before slice 4 starts, and the plan is amended if the fallback is taken.
3. **The answer record** (about 6 h).
    - `NoticeAnswer` in TopoCore: its outcomes (`answered`, `withdrawn`, `expired`, `late`), the sender, the nonce, done by compare-and-set, the status.
    - The hub's subscription on it.
    - Review Focus 1. Built beside slices 1 and 2.
4. **The answers, on the phone and the hub** (about 18 h).
    - One piece, because a feature works the same wherever the mind runs: a notice asked from the phone's mind and one asked from the hub's are answered, listed, waited on and withdrawn by the same forms.
    - The phone's remaining forms; notices kept under the door's login, and the sign-out teardown.
    - `NoticeActions` steps 1–4 and 6: the journal, the owed retry, the expiry, the unlock.
    - `answer`, `answers`, `wait` and `cancel` on the phone and on the hub, and the removal of answered notices.
    - The answer's push and the sweep, the expiry's default written by the sweep.
    - The springboard UI case, if it holds.
    - Review Focus 2, 5, 6, 7, 9 (phone and hub).
    - Device box: the PM's question from the hub, with the phone locked in a pocket, answered OK on the watch and returned by `wait` on the hub. This is #967's *Done when*.
5. **The buttons that do, on the phone and the hub** (about 17 h).
    - **In the next sprint, not this one:** the owner is still considering what a notice's buttons should do.
    - One piece for the same reason: a button's `run` or `request` does the same whether the phone's mind or the hub's asked.
    - `run`, `request`, `turn`, `url` and `open` in step 5 on the phone, under the 25 s bound.
    - A notice sent by remote call, judged as a hub notice.
    - The hub doing a hub notice's `run` and `request`, through a macOS build of `ControlRequest.perform`, which is iOS-only today.
    - Review Focus 3, 4 and 8 (phone, remote call and hub), 6, 10.
    - Device boxes:
        - A `request` button the hub sends to a host on the home network while the phone is away from it.
        - A sensitive phone-notice button pressed on the lock screen asks for Face ID first.
        - The measured background allowance, recorded in the PR.

**About 59 engineer-hours over five PRs.** Adding a Codex round each (a second on the three largest, about 2 h of an engineer's time apiece) and the three device rounds (about 3 h each for the build, the issue and the follow-up) brings it to about 84 hours. Follow-ups A, B and C, if wanted, add about 20 h.

**If slice 2 takes the fallback:**

- slice 4 gains the phone posting the hub's record, about the same size as the push encoding it replaces;
- slice 1's watch scene is dropped, about 3 h less.

## What cannot be done

- **Buttons on the banner.** iOS shows actions in the full interface a press opens. A banner shows the crumb.
- **A button that opens something, on the watch.** A foreground action tapped on the watch runs on the watch (Apple's rule, above), where Topo cannot open a URL, a Shortcut or itself, so the watch leaves `url` and `open` out. The phone draws them.
- **A hub notice's detail on a phone the push did not wake, or on the watch.** The push carries the title, a 100-character crumb and the buttons, and no more.
- **An expiry that clears the screen on time.** The answer expires on time. The notification goes when a device next runs.
- **A `run` longer than the background allowance,** which Apple does not state. A long job belongs to a `turn` button or the mind.
- **Choosing the watch.** A local notification appears on the device "most likely to have the user's current focus" ([Taking advantage of notification forwarding](https://developer.apple.com/documentation/watchos-apps/taking-advantage-of-notification-forwarding)): the phone when it is unlocked with its screen on, otherwise the watch on the wrist.
- **Telling an agent that needs a credential,** until the hub's credential follow-up. It waits instead.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof:

- the suites named above;
- the simulator, for the posting and the extension;
- device boxes for forwarding, the watch's buttons, double tap, the unlock and the hub's round trip.
