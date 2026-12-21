# Both sides: a hub half for every phone tool

**Parked, 2026-12-13, by the owner:** to be discussed with the owner before any work starts. It comes after the Topo Test and public split, and it does not hold a build cut.

Issues #944 and #943. Every tool in `Apps/Topo/Tools/` gets a hub half or a written reason it has none, and every tool only the hub has is checked for a phone half. This is a plan: no code comes with it.

**In one line:** 13 of the 19 phone-only tools get a hub half (`topo music` among them, under #943), 6 have a written reason (one of them, `timer`, waits for the owner's word), 3 of the hub's own forms get a phone half and 2 do not. Without music that is about **151 engineer-hours in 19 PRs**: 55 hours for the five tools the owner named (contacts, maps, photos, notify, home), 96 for the rest. `topo home` is the biggest single piece of the five, because Apple gives HomeKit to no app distributed as the hub is.

## Global Constraints

- The owner, 2026-12-13: "To be clear, I think we should implement it on both sides, as with everything topo".
- The owner, 2026-12-13: "Also, the missing Mac stuff for all the other things. This build should bring full parity."
- The owner, 2026-12-13: "Well, I don't think we need files, since the Mac half is just Claude Code operating on the file system, and that includes iCloud. Likewise, location on the Mac isn't as valuable. The rest, though, I think we definitely need."
- The owner, 2026-12-13: "In the case where the Mac has an analogous or almost identical system API to iOS, I would rather implement that on the Mac as closely as possible to how it was made on mobile than to wrap something like HomeClaw. In cases where there is absolutely no equivalent, then we can implement the Mac version however we like. Also in cases where we are allowed significantly greater functionality on the Mac, obviously then we have leeway to do different stuff there."
- CLAUDE.md, *The tool service*: "a permission asked for at any moment but a tool's own call, asked twice at once, or a refusal answered as an empty result" is a serious defect. So is "a request whose usage string the built product lacks, which ends the process rather than failing".
- CLAUDE.md, *The mind's reach from the hub*: the phone's list "is the whole of what a Mac may run there (`RemoteCallRunner.allowed`)". No hub half adds to it.
- The hub is released with a Developer ID, hardened and without the app sandbox (`scripts/hub-release.sh`), so a capability Apple does not give a Developer ID build is not the hub's to have.

## Review Focus

Each entry is pinned to the test in the implementing PR that would catch it.

1. **A hub without a usage string or an entitlement.** The process ends at the call, or the request is refused with no prompt. Contacts, Photos and, from PR 7, `NSScreenCaptureUsageDescription`. Pin: PR 1's check in `hub-release.sh` and `hub-dev-build.sh`, with a fixture missing each key in their script tests.
2. **A refusal read as nothing there.** Pin: one case a tool in `TopoHubTests`, a denied authorizer answering status 5 and naming the pane the switch is in; Notifications is its own pane and not under Privacy & Security.
3. **`here` on the Mac.** A hub `maps` call that asks for Location or answers for the wrong place. Pin: a case with no locator, each of the three forms refused before MapKit is asked.
4. **A photo written outside the mind's home**, through a link or over a file there. The same for a read that `save` makes. Pin: `HomeFile`'s cases, and new ones for the read, run in `TopoHubTests` over the mind's home.
5. **A scheduled notification that shows somewhere else than the mind believes.** Pin: `--at` without `--here` refused with nothing scheduled.
6. **Topo Home answering another user, or a call with no end.** Pin: a peer of another user dropped; a helper that never becomes ready answered at the hub's bound; a write that ran out said as "may have landed" and never sent twice.
7. **A phone reaching more of the Mac than meant.** Pin: the hub's list compared whole in a test, equal to the list in the plan and not merely free of a few names, which is all `RemoteCallRunnerTests` asks of the phone's; a call past its 45 s or with the hub's store signed out runs nothing.
8. **GitHub's token in the mind's environment or a file.** Pin: PR 8's own suite, which runs the Mac scripts with a stand-in `gh`, `git` and tool service; `GuestToolScriptTests` boots the guest and cannot run them.
9. **A compaction counted as a turn on the hub, or a `threshold` that sets nothing.** Pin: `NativeBrainTests`, a `/compact` that leaves `MindLedger` and the log as they were, and a changed threshold read off the environment of the process started next.
10. **A control on the Mac that opens a lock without the check the phone makes.** Pin: PR 13a, a `run` of `home set` on a lock's target refused in `TopoHubTests` as `HomeToolTests` has it, and refused too on a hub with no Topo Home to judge by.

## How a hub half is built

The rule is `docs/process.md`, *Both sides*. In this repository it comes to this: the tool, its store protocol and its framework code move from `Apps/Topo/Tools/` to `Apps/Shared/`, under `#if canImport(TopoTools)` as `EventKitTools.swift` is, and only what differs stays behind `#if os(...)`. The shared code goes there and not in `TopoCore`, which links neither the tool service nor the personal-data frameworks. The hub lists the tool with `PermissionBroker(mac: true)`, as it lists `topo calendar`.

The forms, output and exit codes are the phone's unless the row says otherwise. Help text that says "phone" or names the guest's home is worded per platform.

## Phone tools

Sizes are S (under 4 engineer-hours), M (4 to 12) and L (over 12); *The size* says what they rest on. "Alone" means it can be built without any other row's PR once PR 1 is in. An "Allow click" is macOS's own prompt, raised at the tool's first call and answered at the Mac.

### With a hub half

| Tool | macOS route | Forms on the hub | Size | Needs the owner at the Mac | Test seam | Alone |
|---|---|---|---|---|---|---|
| `contacts` | Same framework: [`CNContactStore`](https://developer.apple.com/documentation/contacts/cncontactstore), macOS 10.11. Port | The phone's four | S, 3 h: the file imports nothing of iOS's | Allow: Contacts | `ContactDirectory` fake (`PhoneToolsTests`) | yes |
| `maps` | Same framework: [`MKLocalSearch`](https://developer.apple.com/documentation/mapkit/mklocalsearch), [`MKDirections`](https://developer.apple.com/documentation/mapkit/mkdirections), macOS 10.9. Port | `search`, `route`, `eta` and the `link` line. `here` is refused, and so is a search with neither `--near` nor `--anywhere`, since the hub has no `location`: the refusal says to take the point from `topo --device iphone location`. `--from` is therefore required | M, 5 h: the split from Core Location, the refusals, help | Nothing, to be confirmed on the signed hub. Apple: "You don't need to add the Maps capability to a macOS app to be able to use the MapKit framework" ([Configuring Maps support](https://developer.apple.com/documentation/xcode/configuring-maps-support)), though it lists the [entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.maps) for macOS too | `MapsStore` and `MapRequestRunner` fakes (`MapsToolTests`) | yes |
| `photos` | Same framework: [`PHPhotoLibrary`](https://developer.apple.com/documentation/photos/phphotolibrary), [`PHImageManager`](https://developer.apple.com/documentation/photos/phimagemanager), macOS 10.13; [`PHAssetCreationRequest`](https://developer.apple.com/documentation/photos/phassetcreationrequest), 10.15. Port | The phone's four. `export` writes under the mind's home through `HomeFile`, and `save` reads from it | M, 10 h: the picture is a `UIImage` on the phone and an `NSImage` on a Mac, so the JPEG step is rewritten over Image I/O for both; `HomeFile` moves; the phone's `save` reads through the guest, so the hub needs a read of its own, bounded and following no link | Allow: Photos | `PhotoLibrary` fake (`PhotosToolTests`); the JPEG step on a picture of the suite's own | yes |
| `notify` | Same framework: [`UNUserNotificationCenter`](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter), macOS 10.14. Port, beside the hub's own form | `TITLE [BODY]` stays what it is on the hub, every device now, since a Mac is rarely the screen the person is looking at; it is the one form that differs from the phone's. New, for this Mac: `TITLE [BODY] --here [--at DATE \| --in SPAN]`, `list`, `cancel ID`, `delivered`, `settings`. `--at` or `--in` without `--here` is refused, naming `--here` and the phone's own form | M, 6 h: two tools become one name; a delegate set at launch, without which macOS shows nothing while a window of the hub's is in front; macOS has no `.ephemeral` authorization | Allow: Notifications | `NotificationScheduler` fake (`PhoneToolsTests`) | yes |
| `home` | Same framework, on a Mac through Mac Catalyst alone: [HomeKit](https://developer.apple.com/documentation/homekit) is on Mac Catalyst 14.0 and not on macOS. Port, in a helper app: *`topo home`* below | The phone's five | L, 25 h in three PRs | *What the owner does* | `HomeStore` fake (`HomeToolTests`) on both ends; the socket on loopback files | yes, its three PRs in order |
| `music` | No equivalent: [`SystemMusicPlayer`](https://developer.apple.com/documentation/musickit/systemmusicplayer) is not on macOS, and [`ApplicationMusicPlayer`](https://developer.apple.com/documentation/musickit/applicationmusicplayer) "doesn't affect the Music app's state". Free choice: the Music app by Apple events | #943, being built on its own branch; not planned or counted here | #943 | Allow: Automation › Music | #943 | #943 |
| `screen` | No direct equivalent, and more allowed: the phone's [`RPBroadcastSampleHandler`](https://developer.apple.com/documentation/replaykit/rpbroadcastsamplehandler) is a broadcast extension, deprecated in macOS 27.0; a Mac app captures with [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit), macOS 12.3 | `status`, `look [--last N]`. The person starts and stops the share from the hub's menu, through Apple's [`SCContentSharingPicker`](https://developer.apple.com/documentation/screencapturekit/sccontentsharingpicker) (macOS 14.0), so the phone's rule that only the person does so holds | M, 10 h: `ScreenStore`, `ScreenWatch` and `ScreenSampler` are in `Apps/Shared` already, compiled for iOS only; the stream, the menu row and the door at mind-off are new, and Apple asks for `NSScreenCaptureUsageDescription` | Share from the menu; perhaps Allow: Screen Recording, and one hub restart after it, to be seen at the first run | A fake frame source into the real `ScreenStore` | yes |
| `github` | No Apple kit: Topo's own connection, already in the hub's keychain and shown in its menu, which the hub's mind cannot use | `topo github`, and the two forms the `git` helper and the `gh` wrapper call | M, 9 h: `GitHubTool` moves, but the guest's two scripts do not port: they name `/usr/bin/gh`, which on a Mac is nowhere, and call BusyBox `wget`. The Mac's are written again over `curl`, finding the person's own `gh` behind the mind's `bin`, and git's environment goes in `NativeBrain` | `gh` installed, if it is not | `ConnectionStore` fake; a macOS suite for the scripts, which is new | yes |
| `context` | No Apple kit: the hub mind's own Claude Code, whose compaction setting (`Compaction`, `MessageThreads`) is in `TopoTurn` | All the phone's: the listing, `threshold`, `compact`, `threads`, less the upload reading, which samples the guest's own connections | M, 12 h: `NativeBrain` replaces its process between turns for changed arguments alone, and the threshold and the threads are environment variables. `use(compaction:)` and `use(threads:)` are the protocol's empty defaults there, so a `threshold` ported without them sets nothing. Those two, an environment read at each launch, and a `/compact` counted as no turn are new | Nothing | The fake `claude` (`NativeBrainTests`) | yes |
| `log` | Same framework: [`OSLogStore`](https://developer.apple.com/documentation/oslog/oslogstore), macOS 10.15. Port | The phone's, over the hub's own process | M, 4 h: the hub logs under a second subsystem through plain `Logger`, so those lines move to `TopoLog` or the reader takes both, and each is read for words it may not hold | Nothing | `LogReading` fake (`LogToolTests`) | yes |
| `perf` | The same reader | `turns`, `turn [--back N] [--tsv]` | M, 8 h: the hub's marks are `hub.pass.*` and not the phone's, so `TurnTimeline` gains a second reading | Nothing | `LogReading` fake (`PerfToolTests`) | after `log` |
| `control` | Same framework: [`ControlWidget`](https://developer.apple.com/documentation/swiftui/controlwidget) and [`ControlCenter`](https://developer.apple.com/documentation/widgetkit/controlcenter), macOS 26.0. Port, for the controls in this Mac's own Control Center | The phone's, `secret set` in this Mac's keychain. The phone's controls stay out of the hub's reach, as `RemoteCallRunner.allowed` has it | L, 22 h in two PRs. 13a, 12 h: about 1,000 lines of tap and request code move to `Apps/Shared`, freed of `UIApplication` and `Harness`; a `turn` goes to `HubMind`; a `run` is judged on the Mac, home's rule on locks included; and the hub's calls carry a login mark, which it has none of today and without which `control secret` and every `activity` form refuse. 13b, 10 h: a widget extension, and `hub-release.sh` signing two targets with two profiles. The phone's intents are `LiveActivityIntent`s, on macOS from 27.3; on 26 the hub's are plain intents whose [`supportedModes`](https://developer.apple.com/documentation/appintents/appintent/supportedmodes) open the app. If that does not run in the hub, the extension keeps the tap in the app group for the hub, which is always running, to pick up | Place a control; an App ID, below | `ControlToolTests`, `ControlRequestTests` | no: after 6a, which frees the judge of HomeKit; its two PRs in order |
| `activity` | Same framework, new on the Mac: [`Activity`](https://developer.apple.com/documentation/activitykit/activity), macOS 27.3. Port, behind `#available` | The phone's five | L, 14 h in two PRs: `ActivityKeeper` moves, the extension draws it, and a start with the hub not in front has to go through a [`LiveActivityIntent`](https://developer.apple.com/documentation/appintents/liveactivityintent) | A Mac on macOS 27.3 | `FakeActivityHost` (`ActivityToolTests`) | no: after `control`'s extension, and once the build Mac has the 27.3 SDK |

### With a written reason

| Tool | Why it has no hub half | What the hub's mind does instead |
|---|---|---|
| `files` | Not wanted. A Mac app can put up a picker ([`NSOpenPanel`](https://developer.apple.com/documentation/appkit/nsopenpanel)), but the hub's mind is Claude Code working the Mac's file system itself, iCloud Drive included (the owner's ruling, above) | Reads the file. macOS may ask once for a protected folder, in Topo Hub's name |
| `location` | Not wanted. Core Location is on the Mac ([`CLLocationUpdate`](https://developer.apple.com/documentation/corelocation/cllocationupdate), macOS 14.0), but where a Mac stands is worth little (the owner's ruling, above) | `topo --device iphone location` |
| `timer` | [AlarmKit](https://developer.apple.com/documentation/alarmkit) is on iOS, iPadOS and Mac Catalyst 26.0, not macOS. A notification set in an alarm's place is a defect on the phone (CLAUDE.md, *The tool service*) and would be one here. Catalyst is open to it, since `home` brings a Catalyst app: *For the owner to settle* | `topo --device iphone timer`, on the phone's list today |
| `look` | The fields are the phone chat's, and the hub draws no chat | `topo --device iphone look` |
| `voice` | The settings are the phone's microphone and reading voice, and the hub has neither | `topo --device iphone voice` |
| `open-url` | It serves one thing, the phone's sign-in sheet. The hub has no sign-in: its login is made by hand in the mind's config directory (`docs/hub.md`, *The mind's home*) | Nothing to do |

`calendar`, `reminders`, `secret` and `widget` are on both sides. The hub's `widget` has no `taps`, since a tap runs on the phone.

## Hub tools

| Hub's own | Phone half | Why, or the route | Size | Alone |
|---|---|---|---|---|
| `devices` | yes | The directory and the role records are CloudKit's, which the phone reads already; `DevicesTool` moves to `Apps/Shared` | S, 2 h | yes |
| `notify`, shown on every device | yes, as `topo notify TITLE [BODY] --everywhere` | `RemoteAlert` is a record any device can write | S, 3 h | after the hub's `notify`, which edits the same tool |
| `device` | yes: `topo --device mac notes …`, so a mind on the phone reaches the Mac's `notes` and `music` | `RemoteCalls` takes any device as its target; what is missing is the guest's `--device` and the hub's end, with an allow list of its own (`notes`, `music`, `contacts`, `notify`, `log`, `perf`; a tool not named is refused). `screen` and `photos` stay off it, as they are off the phone's: a call's answer is 16,000 characters of text, so a picture's path on the Mac is no use to a mind on the phone | M, 12 h | no: after `devices` and `github` |
| `inbox` | no | Its sources are shell commands run every few minutes, and iOS suspends an app out of sight: no route runs them on time, since the system decides when background work runs ([Choosing background strategies](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app)). `topo inbox TEXT` on the phone would be the mind telling itself | | |
| `notes` | no | Apple's documentation index has no framework for Notes, and an iOS app cannot send Apple events: [`NSAppleScript`](https://developer.apple.com/documentation/foundation/nsapplescript) is macOS and Mac Catalyst. `device`, above, reaches the Mac's | | |

`launch.json` and `inbox.json` are files of the hub's mind and not tools.

## `topo home`

Apple's table of [capabilities on macOS](https://developer.apple.com/help/account/reference/supported-capabilities-macos) gives HomeKit to the Apple Developer Program column and not to Developer ID. The released hub is Developer ID, so it cannot hold the entitlement, and neither can a helper inside its bundle signed the same way. HomeClaw, the MIT-licensed Mac app that does this today, reports the same limit and ships through the App Store and TestFlight alone.

So the framework code runs in an app of its own:

- **Topo Home**, a Mac Catalyst target with no window and no Dock icon, sandboxed, holding `HomeKitStore` and `HomeAccess` as the phone compiles them. It asks for HomeKit at the first call.
- **`HomeTool` is split first.** The file imports HomeKit throughout: `HomeStore` answers with `HMHomeManagerAuthorizationStatus`, and the rule on locks and doors reads HomeKit's constants. Neither compiles in the hub. 6a gives the protocol, the records and `judge` types of Topo's own in `Apps/Shared`, leaving `HomeKitStore` and the mapping alone with the framework, with nothing changed on the phone.
- **The hub** lists that `HomeTool` over a `HomeStore` that asks Topo Home across a Unix socket in a shared app group. [App groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) are in both columns of Apple's table. Socket mode 0600, the peer's user checked, one JSON line each way, every call bounded by the hub.
- **No cache.** `HomeStore` answers its authorization and its homes at once and says when they change, which a socket cannot. So each call of the tool first asks Topo Home for both and builds its store from that one answer, dropped as the call ends. Nothing is kept to go stale; a characteristic is read live, as on the phone.
- **It reaches a Mac through TestFlight.** The hub opens it when a call needs it; a Mac without it answers that Topo Home is not installed, and that `topo --device iphone home` reaches the same home. A TestFlight build [stops being available after 90 days](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview), so 6c also has the janitor cut a new one before each runs out; without that `topo home` dies on the hub every quarter. An App Store release would end that, at the price of a review.

Wrapping HomeClaw's command line would save most of the 25 hours and is turned down by the rule above. It would also lose a form: it names a characteristic by type and service, not by the id `topo home set` takes.

The cheaper answer that keeps the rule is no helper: the hub's mind already runs `topo --device iphone home`, with locks and doors refused and the phone needed. That is the fallback if the TestFlight route is refused.

## For the owner to settle

- **`timer` on the Mac.** As planned it has none. The other answer is AlarmKit inside Topo Home, about 10 hours after 6c, with a widget extension to draw the countdown: an alarm that rings on a Mac, whether or not anyone is in the room. A third is the hub's own: a sound and a window at the time, about 6 hours, lost if the Mac is asleep. Recommended: none, since the phone's alarm is one call away.
- **Topo Home through TestFlight.** It is the one way found to keep the rule and have HomeKit on the Mac. If a second app is too much, `home` stays with `topo --device iphone home` and 20 hours come off; 6a stays, since `control` needs it.

## Prior art

Read through the clean-room reader, which reports in its own words; no code is taken. The `maps` row rests on the projects' own pages alone. All told it saves about 5 of the 151 hours, since nearly every tool is a port of code that exists.

| Tool | Verdict | What it gave |
|---|---|---|
| `contacts` | Port ours | macos-contacts-cli (MIT) reads five fields, has no signing, and searches by name alone. Ours does more. Saves nothing |
| `notify` | Port ours | herald (MIT): the delegate is set before anything is scheduled, or nothing shows in front; setting a category replaces the ones before it. Saves about an hour of finding out |
| `home` | Port ours, borrow the shape | HomeClaw (MIT): Catalyst app, app-group socket, user check on accept, a watchdog on the listener, and no timeout on HomeKit becoming ready, so the hub bounds each call. Saves about 4 hours of design |
| `maps` | Port ours | Nothing found over MapKit: the projects found drive Maps by URL, by AppleScript or through Apple's server API |
| `photos` | Port ours | osxphotos was not read: its archive is past the clean-room reader's size cap |
| `screen` and the rest | Ours | OpenClaw (MIT) was not read: the reader failed on it three times. Its published list of bundled skills names none for contacts, photos or HomeKit |

## The PRs

Every one adds a line to the hub's tool list and skill and to `docs/hub.md`, with the tests that hold its rules, and regenerates `Topo.xcodeproj`. PR 1 takes the list and the skill out of `HubModel.swift` and `HubTools.swift` into one file with an entry a tool, so later PRs conflict in single lines: merge main, run `xcodegen generate`, commit.

| PR | What | Hours | Needs | Shares files with |
|---|---|---|---|---|
| 1 | Foundation: the tool list in one file; a macOS `TopoHubTests` target (part of #911); usage strings and entitlements for Contacts and Photos, read off the built hub by `hub-release.sh` and `hub-dev-build.sh`; the new suite's step in `scripts/mac-suite.sh`; the broker's refusals naming the pane the switch is in, Notifications' and another app's included | 6 | Ordered against #943's branch, which edits the same list, and #945 (Topo Test), which edits `project.yml` and the entitlements | all |
| 2 | `contacts` | 3 | 1 | 5 (`PhoneToolsTests`) |
| 3 | `maps` | 5 | 1 | |
| 4 | `photos` | 10 | 1 | 7 (`HomeFile`) |
| 5 | `notify` on the hub | 6 | 1 | 2; 11 (`NotifyTool`) |
| 6a | `HomeTool` split from HomeKit, the phone unchanged | 5 | 1 | 13a (`WidgetTool`'s judge) |
| 6b | Topo Home, the socket, `home` on the hub | 12 | 6a | 13b (the hub's entitlements and profile) |
| 6c | Topo Home's TestFlight lane and its renewal, the hub opening it | 8 | 6b | |
| | **The five the owner named** | **55** | | |
| 7 | `screen` | 10 | 1 | 4 |
| 8 | `github` | 9 | 1 | 9 (`NativeBrain`); 12 (`GuestTools`) |
| 9 | `context` | 12 | 1 | 8 |
| 10a, 10b | `log`, then `perf` | 4, 8 | 1 | each other |
| 11 | Phone: `devices`, `notify --everywhere` | 5 | 1, after 5 | 5, 12 |
| 12 | Phone: `--device mac`, and the hub's end | 12 | 11 | 8, 11 |
| 13a, 13b | `control`: the shared tap code, then the Mac widget extension | 12, 10 | 6a | each other; 6b |
| 14a, 14b | `activity`: the shared keeper, then its drawing on the Mac | 7, 7 | 13b, macOS 27.3 | 13b |
| | **The rest** | **96** | | |

**Parallel after PR 1:** 2, 3, 4, 6a, 8 and 10a share nothing but the one-line files. **In order:** 2, 5, 11, 12; 4 then 7; 6a, 6b, 6c; 8, 9, and 8 before 12; 10a, 10b; 6a, 13a, 13b, 14a, 14b. 6b and 13b both change the hub's profile, so whichever is second merges the first.

With three engineers, the five named tools are limited by 1, 6a, 6b and 6c: 31 hours in a row, with the other 24 beside 6a to 6c. The whole list is 151 hours; its longest chain is 1, 6a, 13a, 13b, 14a, 14b at 47.

**If something has to give,** it is 13 and 14 first: 36 hours for controls and Live Activities on a Mac, and 14 cannot start until a Mac has 27.3.

## The size

An engineer-hour is an engineer session at work: code, tests, docs, the adversarial pass and one round of review fixes. It leaves out waiting for the validation slot, for Codex and for the owner, which is most of a PR's life. Two merged hub PRs set the scale: #837, which put `calendar` and `reminders` on the hub (+332 lines), opened its draft 1.6 hours after its first commit and merged 3.8 days after it; #834, the hub's release and updates (+813), took 6.7 hours from first commit to merge.

The S and M rows are moves of code that exists, and I expect them within a third either way. The L rows rest on parts nobody here has built (a Catalyst helper on TestFlight, a Mac widget extension) and could be half as much again. That puts the whole between about 120 and 210 hours: 60 to 120 for the 90 hours of S and M rows, 61 to 92 for the 61 of L. Beside it, each of the 19 PRs costs a validation slot and up to three Codex rounds, and those that move phone files into `Apps/Shared` run all three product suites.

## What the owner does

| When | What |
|---|---|
| At the first call of each tool, at the Mac | Allow for Topo Hub: Contacts; Photos; Notifications. For `screen`, start the share from the menu and, if asked, allow Screen Recording |
| For `home`, before 6b runs signed | App ID `zone.hexagon.topo.home` with **HomeKit** and **App Groups**; **App Groups** added to `zone.hexagon.topo.hub`, and the profile "Topo Hub Developer ID" made again |
| For `home`, before 6c | An App Store Connect record for Topo Home; then install it from TestFlight on the Mac, as the user the hub runs as, signed in to the iCloud account that has the home, and Allow: HomeKit |
| For `github` | `gh` on the Mac, if it is not there |
| For `control` and `activity` | App ID `zone.hexagon.topo.hub.widgets` with **App Groups**, and a Developer ID profile for it; **App Groups** on `zone.hexagon.topo.hub` if `home` did not add it; a control placed in Control Center; macOS 27.3 for `activity` |

Nothing else needs a service on an App ID. The entitlements added to the hub are `com.apple.security.personal-information.addressbook` and `com.apple.security.personal-information.photos-library`, which the hardened runtime asks for and no profile carries; the usage strings are `NSContactsUsageDescription`, `NSPhotoLibraryUsageDescription` and `NSScreenCaptureUsageDescription`. If Topo Hub Test ships beside the hub (`docs/plans/side-by-side-builds.md`), it is an app of its own to macOS: each Allow is asked again for it, and each App ID above wants a twin.

## Proof

- **The suites** show every form, refusal and bound above, against fakes: in `TopoTests` as now, and in `TopoHubTests` for what the hub compiles differently. No suite raises a macOS prompt.
- **A signed hub at a Mac** shows each prompt appearing in Topo Hub's name and each tool's first real answer. Each PR carries that as one box.
- **Not known until then:** whether MapKit answers with no Maps entitlement, whether a control's macOS 26 intent runs in the hub without bringing it to the front, whether the sharing picker spares the Screen Recording prompt, whether Topo Home's socket raises macOS's question about another app's data, and how a Live Activity started by a menu-bar app behaves.

Each PR also moves its rows in the kit map (`docs/audits/apple-kits-2026-12.md`).
