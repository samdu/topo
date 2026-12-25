# A Live Activity that moves while Topo is suspended

This plan is for #1135 (an activity is updated and ended while Topo is suspended) and #1136 (the hub watches an activity's source and pushes each change), both sub-issues of #529.

**The proposal in one line:** the hub writes each update to a CloudKit record named for the activity, a silent push wakes the phone, and the phone runs the update through its own `topo activity`. A phone alone does the same catching up on the background refresh it already has.

**What it cannot promise:** when an update shows, or that it does. Apple does not guarantee a silent push and asks for no more than two or three an hour. Each wake has the phone read the newest post, and one it cannot read or finish waits for the next wake. If none succeeds before the activity is over, its last state is never shown (*A post nobody applied in time*). *How reliable a silent push is* has the detail and the route if that is not enough.

**What it needs from the owner before it is built or merged:** nothing. No schema deploy, no key, no entitlement.

## Global Constraints

- **#1135, *Done*:** "an activity on a phone with Topo suspended steps and ends from the hub."
- **#1136, *Done*:** "a node reboot shows its states on the lock screen and ends at Ready with Topo not running."
- **CLAUDE.md, *Invariants*:**
    - "CloudKit is truth, sockets are speed."
    - A feature that holds work under a login "registers its teardown with `LoginLife.onEnd` … and guards a completion that lands after an await with the epoch it took before".
    - "An app-wide event reaches its listeners through one hook." The scene's phase has none, and `docs/events.md` lists its route: the `.onChange(of: scenePhase)` in `TopoApp`. The phone's pass takes the place there of the keeper's `resume`, and adds no route.
- **`docs/hub.md`, *Invariants*:** "`RemoteCallRunner.allowed` is the whole of what a Mac may run on a phone".
- **`docs/process.md`, *Both sides*:** "Every feature works both through the hub and on a phone alone".
- **ActivityKit:**
    - The attributes and the state together stay within 4 KB; Topo judges them at 4,000 bytes (`ActivityPayload`).
    - "You can update or end a Live Activity from your app while it runs in the background" ([Displaying live data with Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)).
    - An app starts one only in the foreground, unless through a `LiveActivityIntent` ([request](https://developer.apple.com/documentation/activitykit/activity/request(attributes:content:pushtype:))).
    - "A Live Activity can be active for up to eight hours", then stays on the lock screen for up to four more.
- **Silent pushes** ([Pushing background updates to your App](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app)):
    - "the system doesn't guarantee their delivery"
    - "don't try to send more than two or three per hour"
    - "When the system receives a new background notification, it discards the older notification and only holds the newest one."
    - "If something force quits or kills the app, the system discards the held notification."
    - "Your app has 30 seconds to perform any tasks".
- **CloudKit's pushes** ([CKQuerySubscription](https://developer.apple.com/documentation/cloudkit/ckquerysubscription)): "Because the system coalesces notifications, don't rely on them for specific changes."
- **The repo is public:** no person, host or mesh address in code, help or docs.

## Review Focus

Each entry is pinned to the test that catches it.

1. **A push for one thing swallows the push for another.** The system holds only the newest silent push, so an activity's push followed by a widget's reaches Topo as the widget's alone. Every wake applies the activities' posts, whichever subscription it names. Pins: `ActivityWakesTests.testAPushRunsThePassBesideItsOwnWork`, over a push nobody owns and a turn's, and `testTheRefreshAndTheFrontRunThePass`.
2. **An update lost under a later one.** Two posts before the phone wakes are one record. The hub merges a post over one not yet applied, field by field as an update stands over a state, so the phone applies both at once. Pin: `ActivityPostTests.aPostOverAWaitingOneKeepsBoth`.
3. **An old field brought back.** Once the phone has applied a post, the next starts from its own document alone, so it does not undo what the phone's own mind changed since. One case is left: a post applied whose mark has not reached iCloud still looks as if it is waiting, so the next is merged over it and the phone takes those fields again. Pin: `ActivityPostTests.aPostAfterAnAppliedOneStartsAfresh`.
4. **A post that lands while the phone is applying the one before.** The phone marks a post applied by a compare-and-set on what it read. A conflict means a newer post, which it applies next. Pin: `ActivityWakesTests.testANewerPostIsAppliedToo`.
5. **A post applied twice.** The phone keeps on disk the last post it applied to each activity, cleared at a login's end (`LoginLife.onEnd`), so one whose mark never reached iCloud is marked and not run again. Pin: `ActivityWakesTests.testAnUnmarkedPostRunsOnce`.
6. **An end undone, or never posted.** Nothing is posted over a waiting end; the hub says the activity is ending. An end is posted whatever its last document, since one held back leaves the activity up. Pins: `ActivityPostTests.nothingFollowsAnEnd`, `HubActivityToolTests.testAnEndIsPostedWhateverItsDocument`.
7. **A post that acts after its login.** The pass takes the login's epoch first, the tool runs under it (`ToolCall.context`), and nothing is marked after it has ended. Pin: `ActivityWakesTests.testASignOutMidPass`, with `SigningOut.midFlight`.
8. **A record that runs something else.** Any writer of the private database can write a post. The phone runs only `activity update` and `activity end`, on the activity the record is named for, and takes the tool from the table `RemoteCallRunner.allowed` filters, so that list stays the whole of what a Mac may run. Pin: `ActivityPostTests.onlyAnUpdateOrAnEndOfItsOwnIsRead`.
9. **The phone's own mark costing a push.** The mark sets `sequence` to 0, outside the subscription's `sequence > 0`. Pin: `ActivityPostTests.theMarkIsOutsideThePredicate`. That CloudKit sends nothing for it is read on a device. If it does push, the phone stops writing the mark and the hub loses the phone's answer; nothing else changes.
10. **A wake with nothing running costing a read.** Posts are fetched by name for the activities the phone is running, and those whose answer is still to be marked, so with neither, and no watch request to take back, there is no request. Pin: `ActivityWakesTests.testNoActivityNoRead`.
11. **A field Production does not have.** Development makes a stray field at its first save and Production refuses the save, so a slip would show only after a release. Pins: `ActivityPostTests.onlyDeployedFields` and `ActivityWatchTests.onlyDeployedFieldsAndNoPush`: a post and its mark, and in #1136 a watch request, carry no field outside the `ToolCall` row of `docs/cloudkit.md`.

## The record: a `ToolCall`, not a new type

#529 weighs a new `Tracker` record. The shape is right, the new type is not needed. A post is a call to one of the phone's tools that waits for the phone however long it takes, and `ToolCall` has every field that wants. It has been in Production since 2026-12-02, and every signed-in phone already has its silent subscription, `tool-call-moved` (`sequence > 0`, on creation and update).

| | A new `Tracker` type | A `ToolCall` under its own name |
|---|---|---|
| Production deploy | Yes, permanent, before a release | No |
| Subscription | A new one, saved by a new build | The one there is |
| A phone on an older build | Not woken | Woken; reads its own slot, finds nothing new |
| What the phone does with it | A reader and a writer of its own | Runs `topo activity`, which judges it, gates it and answers |

The record is `activity-post/<activity id>`. ActivityKit's id is "a unique identifier for a Live Activity" ([id](https://developer.apple.com/documentation/activitykit/activity/id)), so the hub need not know which device runs it.

| Field | In a post |
|---|---|
| `call` | the post's own id, new each time |
| `target` | `activity` |
| `caller` | the hub's device id |
| `argv` | `activity update ID JSON`, or `activity end ID [--dismiss …] [JSON]` |
| `state` | `asked`; the phone writes `done` |
| `askedAt`, `expiresAt` | when it was posted, and 12 hours on, past any activity's life |
| `sequence` | 1; the phone's mark writes 0 |
| `status`, `text`, `evidence` | the phone's answer, its tool's own, and what woke it |

### What sharing the type does to calls

The PM's ruling (2026-12-24) is to build on `ToolCall` on three conditions. The first rests on code that is on main. The other two rest partly on #1135's, and are held by its pins:

- **A phone on an older build is not harmed. Holds.** It does not refuse a post; it never reads one. The push has it fetch its own mailbox, `tool-call/<device>`, by name (`RemoteCalls.serve`). The one thing that lists the type is the hub's own sweep of old posts, which takes only names beginning `activity-post/`. A post handed to `RemoteCall`'s reader is no call either, since the record's name must be its target's mailbox. The post stays unapplied, and the hub says so. Pin: `RemoteCallRunnerTests.testAPostIsNotRunAsACall`.
- **A post reaches nothing off the allowlist. Holds, by #1135's reader.** A post is read only as `activity update` or `activity end` of the activity it is named for, which is less than `RemoteCallRunner.allowed` gives `activity`, and the tool comes from the table that list filters. Pin: Review Focus 8.
- **Posts do not hold up calls or raise the alert. Holds for the records, not wholly for the pushes.**
    - A call is refused as `busy` only by its own mailbox, which a post never touches, and the phone's pass runs beside its check for calls, not ahead of it. A post saves no `Alert`. Pin: `ActivityPostTests.aPostLeavesTheMailboxAndTheAlertAlone`.
    - A post's push is the calls' own subscription, so one that replaces a held call's push still has the phone read its mailbox.
    - Both spend the same few silent pushes an hour. If iOS throttles Topo because of posts, a call to a suspended phone is likelier to be still unclaimed at 6 seconds, and so to show its own alert. A new `Tracker` type would share that allowance too, since it is the app's and not a subscription's. The hub's spacing in #1136 is what limits it, and the device check makes a call straight after the burst to see.

### A post nobody applied in time

ActivityKit ends an activity after eight hours and takes it off the lock screen within four more, and the person can remove it sooner. If every push was dropped until then, the final state has nowhere to be drawn:

- **Ended and still on the lock screen:** a waiting update, or an end with the default dismissal, is refused by the tool as no activity running, and marked so. A waiting end with `--dismiss now` or a date takes the activity off the lock screen, without its document if it has one. Neither draws the final state.
- **Gone from the phone:** the post is never read. The hub's next post, for any activity, deletes it once it is 12 hours old.

A post is only ever applied to its own activity, and the hub never said the state was shown: its answer was that the post was saved and not taken. Where a mind posted it, that answer is the mind's cue to tell the person another way, and `topo notify` does not depend on the activity. Where #1136's watcher posted it there is no mind behind it: nothing else is sent, and the card reads stale until the phone wakes or the system takes it down. That is the feature's limit, and `topo help activity` says so.

A post can also be over the budget on the phone alone: the hub judges a document without the activity's own attributes, which the phone counts. The phone refuses it, the lock screen keeps what it had, and the mark carries the reason.

### Why not the call the hub makes today

`topo --device iphone activity update ID JSON` already runs on a phone the push wakes in time. It is a conversation: it is cancelled after 45 seconds, it shows an alert on every device after 6, and a second call waits for the first. A lock screen wants the opposite: no alert, no deadline, and the latest state replacing the one before. The call stays, for an answer now.

## #1135: posts

**On the hub**, `topo activity`:

- `update ID JSON` and `end ID [--dismiss …] [JSON]` judge the document with the phone's own reader (`ActivityDocument`, which is iOS-only today and is compiled for the Mac too), so a bad field is noted at once with the phone's words and status. Then they write the post and wait about ten seconds for the phone's mark. The answer is the phone's own, or that the update is saved and the phone takes it when iOS next wakes Topo. An end is posted whatever its document, and one that cannot be drawn is left out with a note. It never says that the lock screen has changed when it has not heard so. A post nobody will read looks the same from the hub: the activity is gone, the id is wrong, or the phone's Topo is older than posts. So the unanswered words name those three beside a phone that is only asleep.
- `start`, `preview` and the listing are calls to the phone, as `--device` makes them, since only the phone can do them. A start still needs Topo on the screen.
- `example` is printed on the Mac.
- A post over 12 hours old is deleted at the next post.

**Where the code lives**, since the hub's app has no tests: the record, the merge and the wait are `ActivityPost` and `ActivityPosts` in TopoCore, with their suite there. The judging is in `Apps/Shared`, tested by the phone's suite. The hub's tool is a thin file over the two. Its `preview` is a call to the phone too, whose pictures `HubPreviews` places (`docs/plans/preview-in-app.md`, §5).

**On the phone**, one pass, `ActivityWakes.pass`:

1. Nothing running and no answer to mark, or no login: go to the last step.
2. Fetch the post of each activity by name, in one request, under an 8-second bound.
3. Run each waiting one through `ActivityTool` under the login, and mark it with the answer. One for an activity that is over and still shown goes to the tool too (*A post nobody applied in time*). A date that was ahead when it was posted and has passed since, an `until` or a `--dismiss`, ends the activity now rather than being refused.
4. Run the keeper's `resume`, as a return to the screen does: end what is past its `until`, and stand the polls and the `until` waits of the rest, which run while the process does and stop when it is suspended. After the posts, since one may have moved it, and no later than 8 seconds into the pass when iCloud does not answer.

The whole pass has 20 seconds of the system's 30, however many posts there are; what is left waits for the next wake. Pin: `ActivityWakesTests.testAPassStartsNothingPastItsBudget`.

It runs on every silent push, whichever it is, beside that push's own work and not after it, since the 30 seconds are shared. It also runs on the background refresh and when Topo comes to the front.

A final post followed by `topo notify` is the hub's strongest finish: that notification is a visible one, which CloudKit sends at high priority, and it carries the wake too. The help says so.

## #1136: the hub watches the source

- **Which activities.** The hub watches any activity with a `poll`, whichever mind started it. The phone writes a watch request at the start and at a change of `until` or of the card: a `ToolCall` named `activity-watch/<activity id>`, with the URL and the `until` in `argv`, the card it shows in `text` and `sequence` 0, so it pushes to nobody. The hub finds it in the zone's changes, which it reads for every turn. A sign-out or an end deletes it.
- **What it does.** The hub fetches the URL every 20 seconds with the phone's own fetcher and posts through #1135 when the tracker says something new: a step, a state, a note or an estimate. A fetch that only repeats the last one posts nothing.
- **Spending the pushes.** The first change after a quiet spell and the end are posted at once. Others wait until two minutes after the last post, whichever activity's, and go as one. This is a starting figure, set from what the device check measures.
- **The end.** A finished tracker is posted as an end. An `until` that has come is posted as an update carrying nothing, for its push: the phone ends what is past its own `until`, which may be later than the request says. A source the hub cannot reach changes nothing, and the card goes on reading "updated N ago".
- **While Topo is on the screen** the phone polls for itself, and a post that says what the card says already changes nothing.
- **When the card reads stale.** A polled activity goes stale 60 seconds after its last update, which with these gaps would be nearly always. One updated by a post goes stale 30 minutes after it, or at its `until`: a hub that has gone away still shows, and a long step does not read as a fault. The figure is set again from the device check.
- **Restart.** The requests are records, so a hub that restarts picks them up. With the mind off, or the lease another device's, the hub does not watch.
- **Privacy.** The URL is in a record in the person's private database, as a polled widget's is. It is in no log line.

Its pins: a repeat posts nothing; changes inside the spacing are one post; the end is not held back; a restarted hub resumes; a deleted request stops the fetching.

## What a phone alone gets

No hub means nothing writes a record while Topo is suspended, and iOS gives a suspended app no timer. What it does give is the background refresh Topo already asks for (`zone.hexagon.topo.surfaces`, 30 minutes on), at a time iOS picks: "the system doesn't guarantee launching the task at the specified date, but only that it won't begin sooner" ([earliestBeginDate](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)). On it:

- **#1135:** an activity past its `until` is ended, rather than standing until Topo is opened.
- **#1136:** a polled activity's source is fetched once, the card updated, and the activity ended if the source is finished.

So a phone alone moves at most about twice an hour, as often as iOS grants the refresh, never step by step, and not at all with Background App Refresh off or Topo swiped away. A countdown needs none of this: it counts by itself. The help says all of it, so the mind can tell the person what to expect.

`BGContinuedProcessingTask` is not used: "The system displays the progress of this task in a Live Activity" ([its page](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask)), which would stand beside Topo's own.

## How reliable a silent push is

| Topo is | What happens |
|---|---|
| On the screen | Applied in a second or two |
| Suspended, a push or two an hour | Usually delivered, not guaranteed; iOS may hold it |
| Suspended, a burst | Held or dropped; only the newest is kept, and if it is delivered the phone reads the latest state |
| Ended by iOS for memory | Launched by the push, when it is delivered: the flag "causes the system to wake or launch an app that isn't currently running" ([shouldSendContentAvailable](https://developer.apple.com/documentation/cloudkit/cksubscription/notificationinfo-swift.class/shouldsendcontentavailable)). One the system was holding when it ended Topo is discarded |
| Swiped away by the person | Nothing until Topo is opened |
| Background App Refresh off, or Low Power Mode | Expect nothing until Topo is opened |

Apple's pages above give the holding, the dropping and the lack of a guarantee. The swiped-away row is what `docs/hub.md` records. "Usually", and the last row, are expectations that no page or run here has settled; the device check is for them.

For #1136 this matters. A node reboot passes through its states in minutes, which is a burst. The likely result is the first change and the end, with some of the middle missing. **"Shows its states" may therefore not be met by this route**, and the check decides it rather than this plan.

### If that is not enough: APNs

An ActivityKit push carries the new state itself, and "the system wakes the widget extension to render the UI", so an update does not wait on Topo being woken. It is still a push: "a person's device may not receive" one. At priority 5 it "doesn't count toward the budget" ([ActivityKit push notifications](https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications)). It needs an APNs signing key.

- The key signs for every app of the developer's team, so it cannot ship inside a hub other people install: anyone could take it out and push to every Topo.
- So it is either a relay the owner runs, which every person's activity text would pass through, or a key put by hand into the owner's own hub, which nobody else would have.
- Either one changes only the last step. The hub's watching, its spacing and its merging stay as they are.

The recommendation is to build the record, measure it, and bring this to the owner only with the figures.

## What needs the owner

| Step | When | Blocks |
|---|---|---|
| A CloudKit Production schema deploy | Not needed: `ToolCall` and all its fields are deployed | Nothing |
| An APNs key | Not needed for this route | Nothing |
| An entitlement, App ID or profile | Not needed: `aps-environment`, `remote-notification` and `fetch` are there | Nothing |
| A hub release and a TestFlight build | After each merge; a development phone and a released hub share no records | The device check, not the merge |
| The device check below | After that release | Calling #1135 or #1136 done |
| The APNs choice | Only if the check falls short | Nothing in this plan |

## Slices

1. **#1135**, one PR: the post in TopoCore, the hub's `topo activity`, the phone's pass, `until` on the refresh, the help, and `docs/widgets.md`, `docs/hub.md` and `docs/cloudkit.md`.
2. **#1136**, one PR on top of it: the watch request, the hub's watcher, and the phone's one fetch on the refresh.

## What each slice must prove

The tests named in *Review Focus*, under *What sharing the type does to calls* and beside the pass are #1135's. #1136's are written with it.

**The suites** hold everything in *Review Focus*, against the in-memory database and `FakeActivityHost`. No suite delivers a push, suspends an app or saves a post to iCloud: those three are the device check's.

**The device check**, an issue of its own after the release, on a locked phone with Topo not swiped away:

- Start an activity, lock the phone, wait ten minutes, and have the hub update it, then end it. Record how long each took. Repeat three times.
- Post five updates a minute apart. Record which were seen, and whether the last was. Then have the hub make one call to the phone (`topo --device iphone timer`). Record how long it took and whether its alert showed.
- Reboot a node with its tracker polled. Record which states the lock screen showed, and whether it ended at Ready.
- With the hub off, start an activity with an `until` 20 minutes ahead and lock the phone. Record when it was taken off.
