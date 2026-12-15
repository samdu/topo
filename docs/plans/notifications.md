# Notifications with buttons and detail

A notification Topo shows on the phone that carries up to four buttons and a longer body, forwarded to the watch by the system, whose buttons act directly: an answer recorded for whoever asked, a `request`, or a `run` of one `topo` call (#967). The hub's mind and anything else that runs the hub's `topo` can send one, and learns the answer without the person opening anything.

**The proposal in one line:** every actionable notification is posted *by the phone* as a local notification under a category of its own, so its buttons are on the phone and, through the system's forwarding, on the watch; a tap is handled on the phone, in the background, and writes the notice's one answer record to CloudKit, where the hub and the mind read it.

## Global Constraints

- Sam, 2026-12-14, relayed: "notifications with action buttons and expandable detail, on the phone and mirrored to the watch ... The buttons act directly (request, run, or a reply to the asking agent), never a turn to Topo by default."
- #967, *Done when*: "the PM's "start the sprint?" can be sent as a notification, answered [OK] from the watch, and the PM learns the answer without Sam opening anything."
- #967, the core primitive: one question, "a small set of options, usually two to four, and a modest crumb of context that fits a watch screen (a line or two)"; "a decision has an id, can be withdrawn or superseded by the asker, and an unanswered one can expire to a default the asker names."
- CLAUDE.md, *Invariants*: "CloudKit is truth, sockets are speed." A feature that holds work under a login "registers its teardown with `LoginLife.onEnd` ... and guards a completion that lands after an await with the epoch it took before".
- CLAUDE.md, *Where the risk lives*, on a widget's or a control's `request`: "a credential header holding anything but one secret's reference, a URL carrying a user or password, a secret, header value, query, body or response in a tap, a listing or a log line, a request sent twice by the app, followed through a redirect or run past its 10 s deadline". A notification's `request` is the same request (`ControlRequest.perform`) and is held to the same words.
- CLAUDE.md, *Where the risk lives*, on a cue: "a cue that becomes two turns or none". A notification's `turn` button is a cue and holds to that.
- `RemoteCallRunner.allowed`: a hub may ask the phone to run `timer`, `notify`, `reminders`, `calendar`, `contacts`, `location`, `maps`, `home`, `activity`, `widget`, `look`, `voice`, `log` and `perf`, and no other tool, since the others' answers or effects carry a secret, need the person at the screen, or write into the guest's home.
- The repo is public: no person, host or mesh address is named in the code, help or docs; an example names `example.com`.

## Review Focus

Each pinned to the test that catches it; the slice that writes the test is named.

1. **A tap that answers twice, or a withdrawal and a tap that both win.** The answer is one create-only record per notice (`NoticeAnswer`), so the first of a tap, a withdrawal or an expiry is the outcome and the others are told it is taken. Pinned by `NoticeAnswerTests.firstWriterWins` over `RecordDatabaseContract`'s stores, including the on-disk journal (slice 1).
2. **A button's action run twice for one tap.** The system can deliver a response again after a relaunch; the handler keys the run on the notice and the action and records it before it runs, as a widget's cue is. Pinned by `NotificationActionsTests.redeliveredResponseRunsOnce` (slice 3).
3. **A sensitive action run on a locked phone without an unlock.** The category's action carries `.authenticationRequired` when `WidgetAction.unlockReason` names one or the action says `"unlock": true`; the handler checks the rule again from the stored notice, not from the category, and runs nothing on a response whose action lacks the option it should have had. Pinned by `NotificationActionsTests.sensitiveWithoutUnlockRunsNothing` (slice 3) and by `NotifyToolTests.categoryCarriesUnlock` (slice 2).
4. **A hub-sent notice that reaches what the hub may not.** A `run` in a notice the hub sent is judged against `RemoteCallRunner.allowed`, at the send and again at the tap, and a `request` in one names no `${secret:…}`, since the hub may not make the phone send a secret it keeps (the reason `control` is not in the allowed set). Pinned by `NotificationActionsTests.hubNoticeRunOutsideAllowedRefused` and `hubNoticeSecretRefused` (slices 3 and 4).
5. **A notice outliving its login.** The notices are kept in the app group under the login's epoch; a sign-out removes them, their pending and delivered notifications and their categories (`LoginLife.onEnd`), and a tap that lands after it runs and records nothing. Pinned by `NotificationActionsTests.tapAfterSignOut` with `SigningOut.midFlight` (slice 3).
6. **A category pruned under a delivered notification**, which leaves it showing no buttons. The category set is rebuilt from the notices still pending or delivered, on one actor, and never from a list kept beside them. Pinned by `NotifyToolTests.pruneKeepsDelivered` against the fake center (slice 2).
7. **A request's words in a log.** A tap line carries the notice id, the action id, the kind and the status, never a title, the detail, a URL, a header or a body. Pinned by `NotificationActionsTests.tapLineCarriesNoWords` (slice 3).

## The forms

`topo notify` keeps every form it has and gains these, the same on the phone and the hub (the hub's sent to the phone, below):

```
topo notify TITLE [BODY] [--detail TEXT] [--action ID:TITLE]... [--actions JSON]
            [--expires SPAN --default ID] [--at DATE | --in SPAN]
topo notify answer ID            the notice's answer, or that it has none yet
topo notify answers              the answers of the last day, newest first
topo notify wait ID [--timeout SPAN]
                                 waits for the answer, up to SPAN (default 10m, at most 1h)
topo notify cancel ID            withdraws it: pending or delivered, and answered as withdrawn
```

- `BODY` is the crumb: the line or two the banner and the watch's short look show. `--detail` is the rest, up to 2,000 characters, put in the body after a blank line, so the banner shows the crumb and the expanded notification and the watch's long look show the whole (*The detail*).
- `--action ID:TITLE` is a button whose action is an answer: tapped, it records `ID` as the notice's answer and does nothing else. `ID` is a lowercase word (letters, digits, `-`, up to 16), `TITLE` up to 32 characters. Up to four buttons; the first that is not destructive is the one the watch's double tap presses (*The watch*), so the mind puts the likely answer first.
- `--actions JSON` writes the buttons as a document, for anything but a plain answer:

    ```json
    [{"id": "ok", "title": "OK"},
     {"id": "lights", "title": "Lights off", "do": {"kind": "run", "call": "home set hall off"}},
     {"id": "ping", "title": "Tell the server", "do": {"kind": "request", "method": "POST", "url": "https://example.com/hook", "body": "ok"}, "unlock": true},
     {"id": "no", "title": "Dismiss", "destructive": true}]
    ```

    `do` is a widget's action (`WidgetAction`, read by the same reader: `run`, `request`, `url`, `open`, `turn`), judged at the send as `topo widget set` judges one (`WidgetRunJudge` for a `run`, `ControlRequest.read` for a `request`). A button without `do` is an answer. Every button records its id as the answer, whatever else it does, so a `run` is also an answer the asker can read. A `turn` is a turn only because the document names one.
- `--expires SPAN --default ID`: an unanswered notice is answered `ID` by the first reader after `SPAN` (*Lifetime*). One without the other is a misuse.
- With `--action` or `--actions` the reply is `scheduled: ID … actions: ok, later, no` and the id is what `answer`, `wait` and `cancel` take.

## How a button's action reaches its target

The notice is posted by the phone, so the phone is the notification's target, and Apple's rule for a forwarded notification is that "the system always handles background actions on the device that was the notification's target ... tapping the action runs it in the background on their iPhone" ([Adding actions to notifications on watchOS](https://developer.apple.com/documentation/watchos-apps/adding-actions-to-notifications-on-watchos), *Respond to actions*). Every button is therefore handled in one place, `TopoAppDelegate`'s `userNotificationCenter(_:didReceive:)`, which hands the notice's id and the action's id to `NotificationActions` (the handler, built as `WidgetActions` is):

1. **Read the notice** from the app group (`Surfaces/_notices/<id>.json`, written at the send with the login's epoch). None, or one of an earlier login: nothing runs, nothing is recorded but a tap line.
2. **Check the unlock** again from the stored notice (Review Focus 3).
3. **Record the answer**: create `NoticeAnswer` for the notice with the action's id, the device and the time. A record already there (answered on another device, withdrawn, expired) ends it: nothing runs, and the tap line says `taken`.
4. **Act**, by the button's `do`:
    - none (an answer): nothing more. The asker reads the record.
    - `run`: `ToolService.bounded` over the phone's tools, under `PermissionBroker.unasked` as a widget's background tap is, so a permission never asked is not asked and the run answers having done nothing. A hub's notice runs against `RemoteCallRunner.allowed` alone.
    - `request`: `ControlRequest.perform`, its rules unchanged: its secrets from the phone's keychain, the 10 s deadline, no redirect, sent once.
    - `url`, `open`: the action is registered `.foreground`, so the tap opens Topo, which opens the URL.
    - `turn`: registered `.foreground`; recorded as a cue under a nonce minted at the tap and drained as a widget's is, so it is one turn.
5. **Write the outcome**: the status (the tool's exit or the request's `0`/`1`, never its words) onto the answer record's `status`, and a tap line (`_notices/_taps.jsonl`, the last 50).

The whole handler runs inside a background task (`beginBackgroundTask`) and calls the completion handler when step 5 is written. Apple gives an action's background launch no stated length, so the plan does not assume one: slice 3 measures it on the simulator, and a `run` there takes the lesser of the measurement less a margin and `ToolService`'s 90 s.

**A reply to an agent.** An agent that asked learns the answer in one of two ways, and Topo has no client for any mesh:

- **It waits.** The asker runs `topo notify … --action …` and then `topo notify wait ID` on the hub's Mac (or on the phone through `topo --device`), which returns the answer as soon as the record lands. The hub reads it by fetching the record, and is woken by a push on `NoticeAnswer` (a `CKQuerySubscription` the hub registers as it does `HubPush`), so a wait answers within seconds of a tap. This is the path for an agent reachable only on the home network, since the phone may be anywhere.
- **It is told.** A button whose `do` is a `request` to the asker's own endpoint, sent by the phone at the tap. That reaches only what the phone can reach from where it is, and from a hub's notice it carries no secret.

The PM's "start the sprint?" is the first: the PM's side runs the hub's `topo notify "Start the sprint?" "6 widget items, about 2 weeks" --action ok:OK --action later:"Not yet" --action no:Dismiss` and `topo notify wait`, and how a session on Sam's mesh runs a command on the hub's Mac is that mesh's business, outside this repo.

## What runs where

| | Phone | Hub | Watch |
|---|---|---|---|
| Send | `NotifyTool`: judges, stores the notice, registers its category, posts | `AlertTool` grows the forms, judges against the allowed set, and sends the call to the primary phone as a `RemoteCall` (`notify`, already allowed) | nothing |
| Show | banner, expanded view | none | forwarded by the system: short look, long look with the buttons |
| Tap | `NotificationActions`, in the background | none | handled on the phone (Apple's rule above) |
| Answer | writes `NoticeAnswer`; `answer`, `answers`, `wait` read it | reads it; `wait` on its push; writes an expiry's default | none |

**The hub's half sends through the phone.** A hub cannot register a category on the phone, and a category is what gives a notification its buttons: "Create the category and actions on the notification's target" ([Adding actions to notifications on watchOS](https://developer.apple.com/documentation/watchos-apps/adding-actions-to-notifications-on-watchos)). The hub's existing alert (`RemoteAlert`, drawn by iCloud with no code of Topo's run) could carry a fixed category, but not one with this notice's titles. So the hub's `topo notify` with buttons is a remote call to the phone, which is the route `topo --device iphone notify` already takes, and it inherits that route's reach: with Topo open the phone posts it in a second or two; in the background, when iOS delivers the silent push; and a force-quit phone gets only the hub's plain alert for a call unclaimed after 6 s, with no buttons, whose tap opens Topo, which then claims the call and posts the notice. The answer carries how the call was reached (`via=push|alert|front`), so the PM can see which happened. A hub's `topo notify` without buttons stays the iCloud alert it is.

**The Mac shows nothing.** The hub's half has no notification of its own on the Mac: the person is away from it by design (`docs/hub.md`), so there is nothing there to act on.

**The watch app runs nothing.** A forwarded notification's buttons need nothing of `TopoWatch`. The watch posts no notices of its own: it has no tool service to run a button on.

## Authentication

A button's action is registered with `.authenticationRequired` when its `do` is one `WidgetAction.unlockReason` names (every `request`, a `run` of a tool in `WidgetAction.unlockTools`, a lock's or a door's target) or the button says `"unlock": true`. Apple: "When the user selects an action with this option, the system prompts the user to unlock the device. After unlocking, the system notifies your app of the selected action" ([authenticationRequired](https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions/authenticationrequired)). An answer, a `run` of `timer`, `reminders`, `notify` and the rest #901 leaves open, and a `turn` ask nothing. The handler judges the rule again at the tap from the stored notice (Review Focus 3).

What Apple's page does not say is what the option asks of a watch: whether a tap in the long look on a watch that is on the wrist and unlocked counts as unlocked, or the button is drawn but refused until the phone is unlocked. That is a device box. If the watch cannot press a sensitive button, help says so and the mind keeps answers, which ask nothing, for the watch.

A background action on a locked phone reads files that are not complete-protected only ("Users can respond to actions while the device is locked, which would make files encrypted with the complete option unavailable to your app", [Declaring your actionable notification types](https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types)). The app group's `Surfaces/` already holds what widget taps read from the background, and the notices live beside it with the same protection.

## The detail

**What is built: the detail is the body.** iOS shows a banner with "the title, subtitle, and two to four lines of body text", and on a press "the full notification interface" ([Customizing the appearance of notifications](https://developer.apple.com/documentation/usernotificationsui/customizing-the-appearance-of-notifications)); the watch's long look "is a scrollable screen that displays the notification's content and any associated action buttons" ([Presenting notifications on Apple Watch](https://developer.apple.com/documentation/watchos-apps/presenting-notifications-on-apple-watch)). So the crumb first and the detail after a blank line is the expandable detail on both, drawn by the system, as plain text. A link is a button (`url`), and a tap anywhere else opens Topo.

**What is not built, and why.** A content extension (iOS) and a custom long look (watchOS, `WKNotificationScene`) each draw richer detail, markdown or a picture, but each is chosen by a category named in advance: the extension by its `Info.plist`'s `UNNotificationExtensionCategory`, the watch scene by the category it is constructed with ([Customizing your long-look interface](https://developer.apple.com/documentation/watchos-apps/customizing-your-long-look-interface)). This plan gives each notice a category of its own, because a category's actions are where the button titles live, and those are the mind's per notice. The two meet only through a fixed pool of category ids (say 16), listed in the extension and the scene, each reused once no pending or delivered notice holds it, and a notice refused when all are held. That is a new extension target with an App ID of its own (Sam's), a pool to keep, and two more interfaces to keep in step, about 16 engineer-hours, for formatting the system's body already carries as text. It is left out, and put to Sam below.

## Lifetime

- **The id** is the notification's (`topo-…`), and it names the notice, its category (`topo.notice.<id>`) and its answer record.
- **Withdrawn**: `topo notify cancel ID` removes it pending or delivered and creates the answer as `withdrawn`; a tap that lands after it is `taken`. A hub's cancel is a remote call like its send.
- **Superseded**: a new notice and a cancel of the old one, in that order. No form of its own.
- **Expires**: nothing removes a delivered notification while Topo is suspended, so expiry is the answer record's: the first reader after the time — a `wait` that reaches it, an `answer`, the phone's next launch — creates the answer as the default with `expired` beside it, and removes the delivered notification if it is the phone. A tap on an expired notification still showing is `taken` and runs nothing. Help says that the notification can stay on the screen past its expiry.
- **Dismissed**: the category asks for `.customDismissAction`, so a swipe away is a tap line and no answer; the notice stays answerable from `answer` and `wait` until it expires.

## The test seam

The suites never reach `UNUserNotificationCenter`. `NotificationScheduler` (the protocol `NotifyTool` already takes, with a fake in `Tests/Client`) grows what the forms need: post with a category, set the categories, remove delivered by id, list delivered with their category. The fake keeps them as values, so a test reads back the category a send registered (its actions, their options) and what a prune left.

`UNNotificationResponse` cannot be made in a test, so `TopoAppDelegate` is a shell that reads `(noticeID, actionID)` off the response and calls `NotificationActions.handle(notice:action:)`, which takes its database, tool table, request performer, clock and `LoginLife` as `WidgetActions` does. The answer record is TopoCore's, tested against `RecordDatabaseContract`'s stores, on-disk journal included. The hub's `wait` runs against `InMemoryRecordDatabase` with a clock it is handed.

The simulator proves less than it seems to: it can post a notice and show its buttons, but it has no watch forwarding, no double tap and no lock-screen unlock. A `TopoUITests` case that posts a notice, opens it from the springboard and presses an answer is attempted in slice 3 and kept only if it is stable over five runs; otherwise those claims are device boxes.

## What needs Sam

- **No App ID, entitlement or capability** for the plan as built: notices are local notifications from the iOS app, which already has the push it needs for the hub's remote call, and nothing on the watch. The content extension, if wanted, is a new App ID and profile; a Time Sensitive interruption level, if wanted, is the `com.apple.developer.usernotifications.time-sensitive` entitlement. Neither is planned.
- **A device round** once, on the final head of slice 4: the iPhone and a paired Apple Watch. Double tap needs an Apple Watch Series 9 or Ultra 2 or later (Apple's note on [UNNotificationAction](https://developer.apple.com/documentation/usernotifications/unnotificationaction)); without one that box is waived or left to whoever has one.
- **Two choices**, which the PM can card: whether the content extension is wanted at its cost (default: no), and the action count (default: four, Apple's limit being ten "when the system has unlimited space" and two when it has little, [UNNotificationCategory](https://developer.apple.com/documentation/usernotifications/unnotificationcategory)).

## Slices, in build order

Each is one PR with its own suites. Hours are an engineer's, suites' wall time excluded.

1. **The answer record** (about 6 h). `NoticeAnswer` in TopoCore: the record type, its id from the notice's, create-only with the compare-and-set the log's saves use, the outcome (`answered ID`, `withdrawn`, `expired ID`), the device, the time and a status field written once after; the hub's push subscription on it. Tests over `RecordDatabaseContract`. Review Focus 1.
2. **The phone's send** (about 10 h). `NotifyTool`'s new forms and their misuses; the notice document read as a widget's is (`WidgetAction`, `WidgetRunJudge`, `ControlRequest.read`), its limits and its notes; the notice kept in the app group under the epoch; the category built (titles, `.authenticationRequired`, `.destructive`, `.foreground`, `.customDismissAction`) and the set rebuilt from what is pending or delivered; `answer`, `answers`, `cancel`'s withdrawal; the sign-out teardown. The fake center. Review Focus 6, the send half of 3. Help, the guest's skill line and `docs/guest.md`'s notify section.
3. **The tap** (about 12 h). `NotificationActions` and the delegate's shell: the steps above, the redelivery guard, the background task and its measured bound, the tap log, a hub notice's narrower rules, `turn` through the cue path. The springboard UI case, if it holds. Review Focus 2, 3, 4, 5, 7.
4. **The hub's half** (about 8 h). `AlertTool`'s forms, judged with the allowed set and refused a secret, sent as the remote call; `answer`, `answers`, `cancel` and `wait` on the hub, `wait` woken by the push and bounded; an expiry's default written by whichever reader is first; the hub's skill text. Review Focus 4's send half. This slice's PR carries the device boxes below, since it is the first head on which the PM's question runs end to end.

About 36 engineer-hours, four PRs, one device round. Slices 2 and 4 both depend on 1; 3 depends on 2; 4 can be built beside 3 but merges after it.

**Device boxes**, on slice 4's build:

- `device: from the hub, "topo notify "Start the sprint?" "6 items, about 2 weeks" --action ok:OK --action later:"Not yet" --action no:Dismiss" with the phone locked in a pocket and the watch on the wrist shows on the watch with three buttons; pressing OK there makes "topo notify wait ID" on the hub print ok, without the phone being touched`
- `device: on the watch, a double tap on that notification answers OK`
- `device: a notice with a request button marked unlock, pressed on the locked phone's lock screen, asks for Face ID before the request is sent; pressed in the watch's long look, it either runs or says it needs the phone (which one is recorded in the PR)`
- `device: a notice whose detail runs to a dozen lines shows two to four lines in the banner and the whole of it when pressed open on the phone, and the whole of it scrolling in the watch's long look`

## What cannot be done

- **Buttons on a hub notice that reach a force-quit phone.** iOS sends a force-quit app no silent push, so the hub's call waits for Topo to be opened; the plain alert says so and opening Topo posts the notice.
- **An expiry that clears the screen on time.** Nothing runs while Topo is suspended; the answer expires on time, the notification goes at the phone's next launch.
- **A run longer than the background allowance.** Apple states none; a button's `run` is bounded by what slice 3 measures, and a long job belongs in a `turn` button or the mind.
- **Formatted detail, pictures, or controls inside the notification** without the content extension and its pool, above.
- **Per-watch targeting.** A local notification from the phone appears on the device "most likely to have the user's current focus" ([Taking advantage of notification forwarding](https://developer.apple.com/documentation/watchos-apps/taking-advantage-of-notification-forwarding)): the phone when it is unlocked and its screen on, otherwise the watch on the wrist. Topo cannot choose the watch.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof: the suites named above, the simulator for the send and the category, and the device boxes for forwarding, double tap and unlock.
