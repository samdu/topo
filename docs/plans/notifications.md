# Notifications with buttons and detail

A notification on the phone, shown on the watch too, that carries up to four buttons and a longer body, whose buttons act directly: an answer recorded for whoever asked, a `request`, or a `run` of one `topo` call (#967). The phone's mind and the hub's both send one, and whoever asked learns the answer without the person opening anything.

**The proposal in one line:** every notice is one category, `topo.notice`, whose buttons are set per notification where it is drawn — by a notification content extension on the phone and by the watch app's notification controller — from what the notification carries; a tap writes the notice's one answer record to CloudKit, and the device that sent the notice (the phone, or the hub on the home network) does what the button says.

## Global Constraints

- The owner, 2026-12-14, relayed: "notifications with action buttons and expandable detail, on the phone and mirrored to the watch ... The buttons act directly (request, run, or a reply to the asking agent), never a turn to Topo by default."
- #967, *Done when*: "the PM's "start the sprint?" can be sent as a notification, answered [OK] from the watch, and the PM learns the answer without [the owner] opening anything."
- #967, the core primitive: "a small set of options, usually two to four, and a modest crumb of context that fits a watch screen (a line or two)"; "a decision has an id, can be withdrawn or superseded by the asker, and an unanswered one can expire to a default the asker names"; "The answer goes back to whoever asked ... the asker can wait on it or be told when it lands."
- CLAUDE.md, *Invariants*: "CloudKit is truth, sockets are speed." A feature that holds work under a login "registers its teardown with `LoginLife.onEnd` ... and guards a completion that lands after an await with the epoch it took before".
- CLAUDE.md, *Where the risk lives*, on a widget's or a control's `request`: "a credential header holding anything but one secret's reference, a URL carrying a user or password, a secret, header value, query, body or response in a tap, a listing or a log line, a request sent twice by the app, followed through a redirect or run past its 10 s deadline". A notice's `request` on the phone is the same request (`ControlRequest.perform`) and holds to the same words; the hub's is held to them too.
- CLAUDE.md, *Where the risk lives*, on a cue: "a cue that becomes two turns or none". A notice's `turn` button is a cue.
- `RemoteCallRunner.allowed` is the whole of what the hub may make the phone run.
- Apple, on action identifiers: "All of your action objects must have unique identifiers ... even when those actions belong to different categories" ([Declaring your actionable notification types](https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types)). A button's action identifier is `<notice>.<button>`.
- Apple, on a remote notification: "the maximum payload size is 4 KB (4096 bytes)" ([Generating a remote notification](https://developer.apple.com/documentation/usernotifications/generating-a-remote-notification)); a subscription's `desiredKeys` carry "a maximum of three keys" ([desiredKeys](https://developer.apple.com/documentation/cloudkit/cksubscription/notificationinfo-swift.class/desiredkeys)).
- The repo is public: no person, host or mesh address is named in code, help or docs; examples use `example.com`.

## Review Focus

Each pinned to the test that catches it, in the slice named.

1. **Two answers for one notice.** The answer is one create-only record per notice (`NoticeAnswer`); the first of a tap, a withdrawal or an expiry wins and the rest are `taken`. `NoticeAnswerTests.firstWriterWins` over `RecordDatabaseContract`'s stores, the on-disk journal included (slice 2).
2. **A button's action done twice, or done on a tap that lost.** The doer acts only on the record it created (the phone) or the record it read as the winner (the hub), and marks it done on the record before acting, so a redelivered response or a second push acts once. `NoticeActionsTests.redeliveredResponseActsOnce`, `HubNoticeTests.secondPushActsOnce` (slices 3, 5).
3. **An offline tap.** A tap whose answer cannot be created is kept owed in the app group and sent at the next launch, foreground or push; nothing is done for it until the record is created, and an answer that lands more than 10 minutes after its tap is recorded and not acted on (`late`). `NoticeActionsTests.offlineTapOwedNotActedLate` (slice 3).
4. **A sensitive button pressed on a locked phone without the unlock.** A button whose `do` `WidgetAction.unlockReason` names, or that says `"unlock": true`, is set with `.authenticationRequired`; the handler judges the rule again from the stored notice and does nothing for a response that lacked it. `NoticeActionsTests.sensitiveWithoutUnlockDoesNothing` (slice 3).
5. **A hub notice reaching what the hub may not.** A hub notice's `run` is judged against `RemoteCallRunner.allowed`, at the send and at the doing; its `request` is sent by the hub, never by the phone, so no phone secret is reachable from it. `HubNoticeTests.runOutsideAllowedRefused` (slice 5).
6. **A notice outliving its login.** Kept under the login's epoch, removed with its notifications at sign-out (`LoginLife.onEnd`); a tap after that does nothing and records nothing but a tap line. `NoticeActionsTests.tapAfterSignOut` with `SigningOut.midFlight` (slice 3).
7. **Words in a log.** A tap line or mark carries the notice id, the button id, the kind and the status, never a title, the detail, a URL, a header or a body. `NoticeActionsTests.tapLineCarriesNoWords`, `HubNoticeTests.markCarriesNoWords` (slices 3, 5).
8. **A button drawn that the notice does not hold**, or one the content extension or the watch controller draws from a payload it did not judge. Both read the buttons with the shared reader and draw none on a refusal. `NoticeButtonsTests.refusedPayloadDrawsNoButtons` (slice 1).

## The forms

`topo notify` keeps every form it has and gains these, the same on the phone and the hub:

```
topo notify TITLE [BODY] [--detail TEXT] [--action ID:TITLE]... [--actions JSON] [--unlock]
            [--expires SPAN --default ID] [--tell] [--at DATE | --in SPAN]
topo notify answer ID            the notice's answer, or "none yet"
topo notify answers              the last day's answers, newest first
topo notify wait ID [--timeout SPAN]
                                 the answer as soon as it lands, or "none yet" at SPAN (default and most 60s)
topo notify cancel ID            withdraws it, pending or shown
```

- `BODY` is the crumb, the line or two a banner and the watch's short look show. `--detail` is the rest, after a blank line (*The detail*): up to 2,000 characters from the phone, 1,500 from the hub, whose notice travels in one push.
- `--action ID:TITLE` is a button whose action is an answer and nothing else. `ID` is a lowercase word up to 16 characters, `TITLE` up to 32. Up to four buttons. The first that is not destructive is the one a watch's double tap presses (*The watch*), so the likely answer goes first. `--unlock` asks the unlock for every button, so nobody holding a locked phone answers for the person.
- `--actions JSON` writes the buttons as a document, for anything but a plain answer:

    ```json
    [{"id": "ok", "title": "OK"},
     {"id": "lights", "title": "Lights off", "do": {"kind": "run", "call": "home set hall off"}},
     {"id": "ping", "title": "Tell the server", "do": {"kind": "request", "method": "POST", "url": "https://example.com/hook", "body": "ok"}},
     {"id": "no", "title": "Dismiss", "destructive": true}]
    ```

    `do` is a widget's action (`WidgetAction`, read by the same reader: `run`, `request`, `url`, `open`, `turn`), judged at the send as `topo widget set` judges one. A button without `do` is an answer, and every button records its id as the answer whatever else it does. A `turn` is a turn only because the document names one.
- `--expires SPAN --default ID`: an unanswered notice is answered `ID`, marked `expired`, by the first reader after `SPAN` (*Lifetime*).
- `--tell`: the answer is also told to the mind that sent the notice, as a turn marked as an answer, not typed by the person. On the hub it goes through `HubMind.hear`, as the inbox's batches do; on the phone through the cue path a widget's `turn` takes. Without it the mind reads `answer` when it wants to, and no turn is made.
- `wait` is bounded at 60 s because a `topo` call is (the tool service's 90 s); an asker that will wait longer calls it again.
- `topo decide`, the issue comment's name for this, is not a second tool: a decision is `topo notify` with `--action`, and help says so under both words.

## The category and its buttons

One category, `topo.notice`, registered at launch by the phone and the watch apps with no actions of its own and `.customDismissAction`. Its buttons are set per notification:

- **On the phone**, by a notification content extension (`TopoNotice`, new) listing `topo.notice` in `UNNotificationExtensionCategory`. It reads the notification's buttons from its `userInfo` and sets them with `NSExtensionContext.notificationActions` (iOS 12 and later, [notificationActions](https://developer.apple.com/documentation/foundation/nsextensioncontext/notificationactions)). The system shows actions in the full interface a press opens ([Customizing the appearance of notifications](https://developer.apple.com/documentation/usernotificationsui/customizing-the-appearance-of-notifications)), which is where the extension runs. It draws nothing of its own beyond the system's title and body in v1, and implements no `didReceive(_:completionHandler:)`, so "the system delivers the selected action to your app for handling" ([UNNotificationContentExtension](https://developer.apple.com/documentation/usernotificationsui/unnotificationcontentextension)).
- **On the watch**, by a `WKNotificationScene` for `topo.notice` in `TopoWatch`, whose controller sets `notificationActions` in `didReceive(_:)`: "Use this array to dynamically update the list of actions associated with a notification. You can only change this property during the `didReceive(_:)` method" ([notificationActions](https://developer.apple.com/documentation/watchkit/wkusernotificationinterfacecontroller/notificationactions), watchOS 5).

Every action's identifier is `<notice>.<button>`, and its options come from the button: `.authenticationRequired` as *Authentication* says, `.destructive` from the document, `.foreground` for `url`, `open` and `turn`.

**What Apple's pages do not settle, and slice 1 asks a device:** whether a watch app's scene draws a notification the phone posted and the system forwarded; whether a forwarded notification's tap on an action the watch set reaches the phone's delegate with that identifier, as a background action on a forwarded notification runs "in the background on their iPhone" ([Adding actions to notifications on watchOS](https://developer.apple.com/documentation/watchos-apps/adding-actions-to-notifications-on-watchos)); whether a double tap presses an action set this way; and whether the hub's iCloud alert reaches the watch app directly or is forwarded. Slice 1 is built to answer those on the owner's devices before the rest is built on them.

**The fallback**, if the watch cannot draw buttons it was not registered with: a category per notice (`topo.notice.<id>`, its actions registered on the phone before the notification is posted), which is Apple's documented route for a forwarded notification ("Create the category and actions on the notification's target"). It works only for a notification the phone posts, so the hub's notice then reaches the phone as a durable record the phone posts when it next reads it, with the hub's plain alert as the visible fallback. The plan names that cost now so the slice-1 verdict changes a slice and not the design.

## How a notice travels

| | Sent by the phone's mind | Sent by the hub |
|---|---|---|
| Carried by | a local notification the phone posts | a `Notice` record whose subscription's push is the alert iCloud draws |
| Buttons from | the notice kept in the app group | the push's `userInfo` (`desiredKeys`: the notice id and its buttons' ids, titles and options) |
| Shown | on the phone, or forwarded to the watch | on the phone and, as slice 1 finds, the watch |
| Tap handled | on the phone, in the background | on whichever device the tap was on, in the background |
| The tap does | writes the answer, then the button's `do` | writes the answer and nothing more |
| `do` done by | the phone | the hub, when the answer's push lands |

**The hub's notice reaches a phone in any state.** iCloud draws the alert from the record's fields with no code of Topo's run, as `topo notify` from the hub does today (`AlertPush`), so a suspended or force-quit phone shows it, buttons included once the extension runs at the press. `NotificationInfo.category` is set to `topo.notice`. The record keeps the whole notice, `do` included; the push carries only what drawing the buttons needs, within its 4 KB.

**The hub does a hub notice's buttons.** A tapped device only writes the answer: it holds none of the hub's secrets and may be away from the home network. The hub is woken by the push on `NoticeAnswer` (a subscription it registers as it does `HubPush`), reads the record, marks it done and does the button's `do` on the Mac:

- `run`: the hub's own `topo` call, a phone's tool through `topo --device` as now, judged against `RemoteCallRunner.allowed`.
- `request`: `ControlRequest.perform`'s rules from the Mac, on the home network. A credential header names a 1Password reference (`${op:VAULT/ITEM/FIELD}`) read by the hub's `topo secret` path at the send, never kept. This is how an agent reachable only at home is told the answer: a button whose `request` posts to it.
- `turn` (or `--tell`): `HubMind.hear`, explicit only.
- `url`, `open`: opened on the device the tap was on, as a foreground action; the hub does nothing.

**A reply to an agent**, then, is either the agent waiting (`topo notify wait ID` on the hub's Mac, returned within seconds of a tap by the answer's push) or the agent told (a `request` button the hub sends). How an agent outside the hub's Mac runs a command there is that agent's business; Topo has no client for any mesh.

## The tap on the phone

`TopoAppDelegate`'s `userNotificationCenter(_:didReceive:)` splits the identifier into notice and button and hands them to `NoticeActions` (built as `WidgetActions` is, with the database, the tool table, the request performer, a clock and `LoginLife` handed in):

1. Read the notice: the app group's (`Surfaces/_notices/<id>.json`, kept with the login's epoch) for a phone notice, the push's `userInfo` for a hub notice. None, or an earlier login's: a tap line, nothing else.
2. Judge the unlock again (Review Focus 4).
3. Create `NoticeAnswer`: the button, the device, the tap's time, `done: false`. A record already there: `taken`, nothing more. The create failed: kept owed (Review Focus 3), nothing more.
4. For a phone notice, mark it done and do the `do`: `run` through `ToolService.bounded` under `PermissionBroker.unasked`, as a widget's background tap; `request` through `ControlRequest.perform`; `turn` as a cue under a nonce minted at the tap. The status (an exit or `0`/`1`, never words) goes on the record.
5. A tap line (`_notices/_taps.jsonl`, the last 50).

The handler runs inside `beginBackgroundTask` and calls the completion handler when it is done. Apple states no length for an action's background launch, so slice 3 measures it on the simulator and bounds a `run` at the lesser of that less a margin and 90 s.

The watch's tap on a hub notice (if slice 1 finds the watch handles it) is steps 1–3 and 5 in `TopoWatch`, which already writes to the store.

## Authentication

A button is set with `.authenticationRequired` when its `do` is one `WidgetAction.unlockReason` names (every `request`, a `run` of a tool in `WidgetAction.unlockTools`, a lock's or a door's target), when it says `"unlock": true`, or under `--unlock`. Apple: "When the user selects an action with this option, the system prompts the user to unlock the device. After unlocking, the system notifies your app of the selected action" ([authenticationRequired](https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions/authenticationrequired)). A plain answer asks nothing by default, as a widget's `timer` does not: the person's phone in someone else's hand can answer for them, and `--unlock` is the mind's to use for a decision that matters. What the option asks of a watch on the wrist is not on Apple's page and is a device box.

A background action on a locked phone reads only files that are not complete-protected ([Declaring your actionable notification types](https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types)); the notices sit beside what widget taps already read from the background, with the same protection.

## The detail

The crumb first and the detail after a blank line, in the body. iOS shows a banner with "two to four lines of body text" and the whole on a press ([Customizing the appearance of notifications](https://developer.apple.com/documentation/usernotificationsui/customizing-the-appearance-of-notifications)); the watch's long look "is a scrollable screen that displays the notification's content and any associated action buttons" ([Presenting notifications on Apple Watch](https://developer.apple.com/documentation/watchos-apps/presenting-notifications-on-apple-watch)). Plain text in v1. A link is a `url` button; a tap elsewhere opens Topo. The content extension and the watch scene the buttons need are also where formatted detail would be drawn later; nothing in this plan draws it.

## Lifetime

- **The id** is the notification's (`topo-…`) and names the notice, its actions and its answer.
- **Withdrawn**: `cancel` creates the answer as `withdrawn` and removes the notification if this device posted it. A hub notice's alert stays drawn on the phone until the phone next runs, when it removes every delivered notice whose answer exists.
- **Superseded**: a new notice and a cancel of the old one.
- **Expires**: nothing runs while Topo is suspended, so expiry is the record's: the first reader after the time (a `wait`, an `answer`, the phone's or the hub's next look) creates the answer as the default, `expired`. A tap on a notification still showing is then `taken`. Help says the notification can outlast its expiry on the screen.
- **Dismissed**: a swipe away is a tap line and no answer; the notice is answerable by expiry or withdrawal.

## Both sides

The hub's `topo notify` gets every form above (*The forms*), its `request` sent from the Mac and its credentials from its 1Password. The hub shows no notice on the Mac: the person is away from it by design (`docs/hub.md`), so there is nothing there to act on. The watch sends no notices: it has no tool service.

## The test seam

The suites never reach `UNUserNotificationCenter`. `NotificationScheduler` (the protocol `NotifyTool` already takes, with a fake in `Tests/Client`) grows a post carrying a category and `userInfo`, a removal of delivered notifications, and delivered ones with their `userInfo`; the fake keeps them as values. The buttons' reader (`NoticeButtons`, `Apps/Shared`) is what the tool, the content extension and the watch controller share, tested alone. `UNNotificationResponse` cannot be made in a test, so the delegate is a shell over `NoticeActions.handle(notice:button:unlocked:)`. `NoticeAnswer` is TopoCore's, tested against `RecordDatabaseContract`. The hub's `wait` and doing run against `InMemoryRecordDatabase` with a clock handed in.

The simulator posts a notice and shows the extension's buttons; it has no watch forwarding, no double tap and no lock-screen unlock. A `TopoUITests` case that presses a button from the springboard is attempted in slice 3 and kept only if it passes five runs in a row.

## What needs the owner

- **An App ID** for the content extension (`zone.hexagon.topo.notice`), in the developer account and the build's profiles, before slice 1's device build. No new entitlement: the iOS app already registers for pushes and the notices need no Time Sensitive level.
- **Two device rounds**: slice 1's, on an iPhone and a paired Apple Watch, which decides the route; and slice 5's, the PM's question end to end. Double tap needs a Series 9 or Ultra 2 or later ([UNNotificationAction](https://developer.apple.com/documentation/usernotifications/unnotificationaction)).
- **One choice**, the PM's to card: four buttons (Apple shows up to ten "when the system has unlimited space" and two when it has little, [UNNotificationCategory](https://developer.apple.com/documentation/usernotifications/unnotificationcategory)).

## Slices, in build order

Hours are an engineer's, suites' wall time excluded.

1. **The category, the extension and the watch scene** (about 10 h). `NoticeButtons`; `topo.notice` registered on both; `TopoNotice` (target, `project.yml`, the App ID) setting the buttons; the watch's scene and controller; `topo notify --action` posting an answer-only local notice whose tap writes a tap line and nothing more. Device boxes: a forwarded notice shows its buttons on the watch; a tap there reaches the phone's delegate with its identifier; a double tap presses the first. Review Focus 8. Its verdict is reported to the PM before slice 3 starts.
2. **The answer record** (about 6 h). `NoticeAnswer` in TopoCore: create-only, the outcome (`answered`, `withdrawn`, `expired`), the device, the tap's time, `done`, the status; the hub's subscription on it. Review Focus 1. Beside slice 1.
3. **The phone's send and tap** (about 12 h). The rest of the forms on the phone, the notice kept under the epoch, the sign-out teardown; `NoticeActions` with answers only (steps 1–3, 5), the owed answer, `answer`, `answers`, `wait`, `cancel`, expiry. Review Focus 3, 4, 6, 7.
4. **The phone's buttons that do** (about 8 h). `run`, `request`, `turn`, `url` and `open` in `NoticeActions`, the measured bound, `--tell` on the phone. Review Focus 2's phone half.
5. **The hub's half** (about 12 h). The `Notice` record and its alert subscription (`category`, `desiredKeys`), the hub's forms, `wait` on the answer's push, the hub doing a hub notice's buttons, the `${op:…}` reference, `--tell` through `HubMind.hear`. Review Focus 2's hub half, 5, 7. Device boxes: the PM's question from the hub, answered OK on the watch with the phone locked in a pocket, returned by `wait`; a `request` button posted to a host on the home network from the hub while the phone is away from it.

About 48 engineer-hours over five PRs. With the review rounds (a Codex round each, a second on the two largest, about 2 h of an engineer's time apiece) and the two device rounds (about 3 h each for the build, the issue and the follow-up), about 65 hours. If slice 1 sends the plan to its fallback, slice 5 becomes the phone posting the hub's record (about the same size) and the watch's scene is dropped (about 3 h less).

## What cannot be done

- **Buttons on the banner.** iOS shows actions in the full interface a press opens; a banner shows the crumb.
- **An expiry that clears the screen on time.** The answer expires on time; the notification goes when a device next runs.
- **A `run` longer than the background allowance**, which Apple does not state; a long job is a `turn` button or the mind's.
- **Choosing the watch.** A local notification from the phone appears on the device "most likely to have the user's current focus" ([Taking advantage of notification forwarding](https://developer.apple.com/documentation/watchos-apps/taking-advantage-of-notification-forwarding)): the phone when it is unlocked and its screen on, otherwise the watch on the wrist.
- **Telling an agent from the phone when it is away from home.** A phone notice's `request` goes from the phone; for an agent on the home network the notice is sent from the hub, or the agent waits.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof: the suites named above, the simulator for the posting and the extension, and device boxes for forwarding, the watch's buttons, double tap, the unlock and the hub's round trip.
