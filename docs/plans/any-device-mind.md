# Any device can be the mind

**Draft, for the owner to decide on.** Revises the design on #1068 and takes in #1118, #1173, #1127, #519 and #1144. No code comes with it.

**In one line:** the mind runs on one device at a time, every other device is a full client of it, and it moves when its device goes away, when the person moves it, or when Topo does.

The owner, 2026-12-25: "Any device should be able to be a client to a mind running on any device. It should work the same as iMessage, where I can hop between devices for alternating messages and they all keep up. Also, both the user and Topo should be able to move the mind into any capable host."

The owner, 2026-12-23: "every topo device should be keeping a socket open with every other topo device."

## Decisions needed

1. **A mind that is running is never taken, only moved.** Today a Mac takes the mind from the phone every time it wakes. Under this rule it joins as a client, and picks the mind up when the phone goes to sleep. Recommended: yes.
2. **Topo moves the mind without asking first**, when a task needs another device, and says so in the chat. Recommended: yes, since the person can move it back in one tap.
3. **Its working conversation goes with it, between devices only.** The new device gets Claude Code's own session file over the encrypted socket, so it keeps its reasoning and tool results. That file can hold anything a tool read, a connection's token included, so it is never put in iCloud. `CLAUDE.md` says a token is never in a socket; this would be an exception to that, as a tool step opened from the phone is now (`docs/hub.md`, *A step in full*). With no socket, the new mind starts from the transcript and the memory. Recommended: yes.
4. **Which devices are full clients.** Recommended: iPhone, iPad and Mac can read, type and talk. The watch can read and talk. The TV and Womble stay read-only.

Already settled on #1068: each iPhone or iPad that may host signs in to Claude itself; a mind still awake in the background counts as running; in-progress reasoning is carried when there is some.

## What conflicts with the goals today

| Goal | What is in the way |
|---|---|
| Any device a client of any device | A second iPhone or iPad is read-only (`ViewerRootView`), reads iCloud every 10 s, and drops its Claude login. Only a hub streams a reply; a phone or pad hosting the mind streams to nobody. |
| Alternating messages that keep up | A person's words always reach the mind through iCloud (`docs/hub.md`: "The person's words do not cross the socket"). |
| Move it to any capable host | `RoleSelector.takePrimary()` refuses while the holder is alive, and otherwise waits on a walk of the whole zone (#1173). #1068's design had no control for a phone or a pad. |

## Global constraints

- One mind at a time, and one reply to a turn.
- One nonce for a turn's words, and no turn lost, whatever moves.
- iCloud is the record. Every path below works with no socket, only slower.
- Nothing a person waits for walks the whole zone: not a launch, not the first screen, not a claim, not a move.
- Topo never copies a Claude login between devices.
- Every feature works with a hub and without one (`docs/process.md`, *Both sides*).

The Daphne-first rule does not reach this: Daphne has one fixed server for a mind, so it has nothing to prove here.

## Words

- The **host** is the device the mind is running on. The lease record names it.
- A **client** is every device showing the conversation, the host's own screen included.
- A device is **able** when it has its own Claude login, can run Claude Code, is awake, and is allowed to host. The watch, the TV and Womble never are.

The primary and viewer roles go, and with them `RoleSelector`, `Takeover`, `ViewerArrival`, `DeviceRole`, "Make this device the primary" and "Taking over…".

## The mesh

**Every awake device connects to every other.** The alternative is each device connecting only to the host. They differ when the host is asleep or there is none: with a full mesh, two open devices still see each other's messages at once, and with host-only connections both drop to iCloud speed. A person has a handful of devices, so the extra connections are few.

- **The channel is the hub's, on every device.** Each iPhone, iPad and Mac runs the listener the hub has now (TLS on a pre-shared key, `NudgeTLS`) and publishes its own key record, as the hub does. The key is readable only by the person's own Apple ID.
- **It lasts while the app is awake.** Apple's guidance is to close a listening socket on going to the background and reopen it on return (TN2277). A device says goodbye before it sleeps.
- **Away from home**, a Mac whose router maps a port can be reached from anywhere, and it passes messages on between devices that cannot reach each other. Two iPhones or iPads on different networks with no reachable Mac use iCloud.

**What goes down it:**

| Frame | Carries |
|---|---|
| `hello` | the device's name, model, whether it is able, the lease it knows of, and the last turn it has from each device |
| `turn` | a whole turn as it is saved in the log |
| `reply` | the reply as it is written (`ReplyFrame`, as the hub sends now) |
| `lease` | who hosts, and since which epoch |
| `move` | the steps of a move, and the session file |
| `bye` | this device is about to sleep |

After `hello`, each side sends the turns the other lacks. A new iPad beside an open phone therefore gets the conversation from the phone.

### Order

The log decides the order, not the host, so messages stay in order with no mind up.

A sender finishes its turn first: its place in that device's sequence, the turns it follows, its nonce. It then sends that same record to every device and saves it to iCloud. Every device sorts the same turns by the same rule and so shows the same order. Two messages sent at the same instant are a fork, which the log already allows and the next turn joins.

The host starts on the words as they arrive, as a phone does now with its own (`docs/harness.md`, *A turn ahead of iCloud*). Every device draws the message as soon as it arrives. The sender's own row holds it as on its way until iCloud has it, as now.

Two rules keep the log whole, since nothing may continue from a turn iCloud lacks (`incompleteTranscript`):

- **A turn is saved only after the turns it follows.** A device holding one of those that iCloud lacks saves it first, so a reply never lands ahead of the message it answers.
- **Any device may save another's turn, exactly as it was sent**: same record name, same nonce, create-only. A conflict with a record carrying the same nonce is success. The writer has no such path today, since `TurnWriter` picks the next number of its own device, so this is new code.

## The lease

The lease stays as it is: one record, a compare-and-set for every change, a 5 s heartbeat, lapsed after 10 s, and renewed in the same batch as each reply. That is what stops two minds. A heartbeat that lands while another device is claiming refuses the claim, and a host that has lost the lease learns at its next heartbeat and can save no reply.

What changes is who respects it. Today a phone defers to a hub's lease alone. Here every device defers to any live lease, whichever kind of device holds it. A move is the one new write: the host names the next host in the lease itself.

**The heartbeat may have to leave the transcript's zone.** It rewrites one record there about 17,000 times a day of hosting, and a new device may be paging through that history: #1173 saw 933 pages in one run, many of them empty. That cause is a guess, and spike 1 tests it.

- **If it is wrong,** the heartbeat stays where it is.
- **If it is right,** the heartbeat becomes one record in a zone of its own, still a compare-and-set. CloudKit does not save atomically across zones, so a claim takes two steps: first the heartbeat record, which a live host's next heartbeat refuses, then the lease in the transcript's zone, which is what refuses a displaced host's reply. A claimant that dies between the two leaves a state the next one has to repair. That needs its own plan and its own tests before it is built.

## Reading the log

- **The first screen** comes from the copy on the device, or a peer, or a query for the newest turns of each device. It never waits for the change feed.
- **The full copy** fills in behind it. `ZoneMirror` keeps its place after every page, empty ones included, so a killed app carries on where it stopped.
- **A claim** reads the lease by ID and makes one save.
- A device may send as soon as it has the newest turns.

## How the mind moves

### Its device goes away

| What happened | What the others see | When another device can answer |
|---|---|---|
| iPhone or iPad leaves the screen, idle | "leaving" at once | It keeps the mind for its background time, and still answers. Another able device starts its own Claude Code meanwhile and takes over at the goodbye. |
| The same, mid-reply | "leaving", then the reply | After the reply, which runs on under the background task it has now. |
| Mac sleeps or quits | goodbye | The lease is released at once; then a cold start. |
| Crash, flat battery, network gone | the socket drops | The start begins at the drop; the claim waits for the lease to lapse, 10 s after the last heartbeat. |

**Who takes it:** a Mac allowed to host, first, because it stays awake. Otherwise an able iPhone or iPad with Topo on the screen. With neither, no mind is up, and the next able device to open starts one. If two try, the compare-and-set lets one through and the other becomes its client.

**A message sent when no mind is up**, from the watch with the phone in a pocket and no Mac, say, waits in the log for the next able device to open. The push that wakes the phone's loop today stays, and a woken phone may claim. From the docs, though, a frozen Claude Code refuses a turn in the background, so such a message probably waits today as well. Spike 4 checks what happens.

Apple gives no fixed figure for background time. It says to read `backgroundTimeRemaining`, and today's code assumes 28 s when it cannot. An idle phone is frozen immediately today; here it is frozen at the end of that time.

### The person moves it, or Topo does

Both write one record, `MindMove`: the device wanted, who asked, and when. A socket carries the same request faster.

1. The chosen device starts its Claude Code. The old host sends it the session file and **goes on answering**.
2. The chosen device says it is ready.
3. The old host finishes any reply it is writing, then writes the lease over to the new one in a single save.
4. The new host is told any turns the file did not have, and answers from there.

The wait for Claude Code to start, 7 to 13 s, is spent while the old mind is still answering. If the chosen device never says it is ready, the mind stays where it is and the person is told why. If the old host has gone, the chosen device claims as above.

- **The person** picks from a list of devices on any client. One that is asleep or not signed in is shown with the reason it cannot be chosen.
- **Topo** has `topo mind`, which lists the devices, and `topo mind move NAME`. Its skill says when: a job needs that device, or its own is about to go.
- **A Mac's switch** (#1118) is one record per Mac, "allowed to host", which any device can set. Turning it off on the Mac that hosts moves the mind away first. Moving the mind to a Mac turns it on.

A sleeping device cannot be woken to host. iOS offers no dependable way to do it.

### What goes with it

| | With a socket | Without |
|---|---|---|
| The transcript and the memory | yes | yes |
| Claude Code's session: reasoning, tool results | yes | no; it is told the last 40 turns, as a fresh session is now |
| Files in its home, tools it installed, background tasks | no | no |

The record of which turns the session has been told goes with the file. A phone and a Mac keep that in two formats today (`GuestLedger`, `MindLedger`), so they need a shared one.

A resumed conversation keeps the system prompt it began with (`docs/guest.md`), so a Mac's session arriving on a phone still describes the Mac. The hook that runs at each start has to tell it where it is now and which tools it has.

Tried on 2026-12-25 with Claude Code 2.1.358: a session file moved to another working directory resumed, and the model answered from a file it had read before the move. That was one machine, one login, one version and one model, so it shows only that the path can change. Spike 2 tries the rest.

A turn a vanished host had begun is answered again by the next one, which is told that some of it may already have been done.

## Acceptance

Viewer performance is the test. Every row is measured on the owner's devices before the first slice and after the last.

| Measure | Today | Target |
|---|---|---|
| A message on one device appears on another, same network | up to 10 s and a read | 0.3 s |
| The same, iCloud only | up to 10 s and a read | 3 s |
| A client shows the reply's first words after the host does | only when the reply is finished, plus up to 10 s | 0.3 s |
| Opening a device that has the conversation | not measured | 1 s |
| Opening a new device: newest messages shown, ready to send | over 6 min, unfinished (#1173) | 5 s |
| Delay a move adds to a reply | the move is refused | 1 s |
| Another device ready after a crash, on the screen and signed in | up to 10 s, then a cold start, if its role allows | 15 s |
| Main thread while scrolling a long chat | 95% busy (#1013) | under 50% |

The targets are proposals. The 3 s iCloud row depends on how quickly Apple delivers pushes, which it does not promise.

**The device test, in the owner's terms:** with an iPhone and an iPad open, send alternating messages from each, ten in all. Move the mind between them halfway, then lock the device that has it. All ten are on both screens in the same order, each answered once.

## What stands from #1068

- *A turn at the handover* stands, except that a socket can now carry the turn as well.
- *No route* stands: no screen waits on iCloud.
- *Device-bound actions* stands: a tool runs on the host unless `--device` names another, and the mind is told which device each turn came from.
- *What a device does when it opens* and *One rule for every holder* are replaced by the sections above. A device no longer takes the mind only when it has words to answer.

## The interface on top

Every device shows the same things, whichever one hosts, so the Duo, iPad and Mac redesign (#861, #862, #936) can assume one set of parts:

- the conversation and the composer, always;
- **where the mind is**, as a small picture of that device; tapping it opens the list to move it;
- one line only when something needs saying: moving, no mind awake, or offline.

The layouts stay as decided: the Duo has its own sidebar, and the iPad and Mac have a pane beside the chat. The Mac has no chat window of Topo's own today and needs one to be a client. Whether that is the hub's window or the iPad app on the Mac belongs to the redesign.

## What breaks

- **`CLAUDE.md`:** "CloudKit is truth, sockets are speed" stands. The risk bullets on the role at first launch, the primary lease, the outbox and the bridge are rewritten with the slices that change them. So is the events table: a move ends no login.
- **`docs/design.md`:** "Viewers never hold the Claude login" goes, and "One primary, never two brains" becomes one mind at a time.
- **`docs/hub.md`:** the takeover at each wake and the hold-off before it go.
- **Work tied to being primary** (widgets, Live Activities, the share sheet, `RemoteCallRunner`) is split into what belongs to the device and what belongs to the host.
- **One zone:** if spike 1 moves the heartbeat, the invariant of a single `Topo` zone gains a second one, in Womble's copy too.
- **Old builds** claim over a live phone's or pad's lease, since they defer only to a hub. A device on an old build beside new ones can still take the mind, so every device in the household has to be updated together.

## Spikes

Each comes before the slice that leans on it.

1. **The empty pages.** In a new development zone, save one record 5,000 times and walk the feed from the start; count the pages. Compare with a zone of 5,000 records saved once. Also: does the walk in #1173 end?
2. **The session file** between an iPhone, an iPad and a Mac, both ways, with a real conversation: different machines, logins, Claude Code versions and models. Does it resume, how long does it take, and does it know where it is?
3. **An iPhone and an iPad listening** to each other: time to connect, what happens on leaving and returning, and the local network prompt.
4. **Pushes:** how long from a save on one device to a push on another, over a day. Also what a pocketed phone does with a turn that wakes it.

## Review focus

Each is pinned to the test that would catch it.

1. Two able devices claim at once, on every order of the reads and saves: one hosts, the other is its client. Pin: a `PrimaryLease` suite over `HoldingDatabase`.
2. A heartbeat lands between a claimant's read and its save: the claim is refused. Pin: the same suite.
3. A host suspended mid-reply resumes after another has answered: one reply in the log. Pin: a `TurnRunner` suite with two runners.
4. A turn that arrives by socket and by iCloud, or is saved by its sender and the host: drawn once, answered once, one record. Pin: a `TurnLog` suite for the save, a harness suite for the drawing.
5. A reply to a turn iCloud does not have yet: the turn is saved first. Pin: the `TurnLog` suite.
6. A move whose target dies at each of the four steps: the mind stays on one device, or is claimed once the lease lapses. Pin: a new move suite on a moved clock.
7. A launch and a claim on a zone whose feed never ends: both finish. Pin: `ZoneMirrorTests` and a harness suite with a feed that always has more.
8. A session file reaches iCloud or a log line, or outlasts a sign-out: never. Pin: `SigningOut.midFlight`, and a move suite that reads every record saved.

## Slices

| | What | Needs |
|---|---|---|
| A | Reading the log without the walk. Fixes the wait in #1173 on today's roles. | spike 1 |
| B | Every device a full client over iCloud: the composer everywhere, logins kept, roles gone, every device deferring to any live lease. | A |
| C | The mind moves: loss, by hand, `topo mind`, a Mac's switch. Record-only, so it works with no socket. | B |
| D | The mesh: turns and replies over sockets between all devices, and catch-up from a peer. | B, spike 3 |
| E | The session file goes with a move. | C, D, spike 2 |
| F | Scrolling a long chat (#1013). | none |
| G | The device test, the measurements, and the rest of the docs. | all |

C and D can be built side by side, and F at any time. If spike 1 moves the heartbeat, that is a slice of its own between A and B. #1077, the open pull request for a first launch with no route, builds on the roles that B removes; its wording and its bounded account check carry over.
