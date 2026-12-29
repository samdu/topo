# Side-by-side builds

The public Topo and a build of it for testing, installed on one phone at once (#933). The test build is a second app, **Topo Test**: its own bundle ID, a red icon, its own sign-in and its own storage. Topo from TestFlight is never replaced by a build under test.

**The proposal in one line:** every build the install page serves becomes Topo Test (`zone.hexagon.topo.test`), made from the same targets by one build setting; plain Topo comes from TestFlight alone; the two share the CloudKit container and are kept apart by its environments.

**Why the container is shared.** CloudKit's environment follows the signing (`docs/testflight.md`, *Deploying*). TestFlight's Topo and the released hub read Production. An install-page build and a development-signed hub read Development. The records are already two separate sets, so a container for Topo Test would add a permanent identifier and a second schema to keep, and separate nothing more.

**Why there is no App Store Connect record.** A record is what TestFlight needs. Topo Test is development-signed and installed from the page or by push, which needs App IDs and profiles only. Putting it on TestFlight would sign it for Production, into the same records as the released Topo.

Those two points are where this plan differs from the earlier scoping, which had a new container and a new App Store Connect record.

## Global Constraints

- Sam, 2026-12-13: "I think the side-by-side dev build is the most important thing to work on next."
- Sam, 2026-12-13: "separating dev builds from test builds so that I can have them side by side on my device."
- Sam, 2026-12-13, on which builds become Topo Test, choosing "everything on the install page, main's builds and PR builds" (option A): "Option L, A, the first letter of the alphabet A." (speech to text)
- Sam, 2026-12-13, on other testers' phones: "They definitely shouldn't get to Blue Dev automatically". On a per-person build off a named branch, which he expects another tester to want: "Or indeed one with flick button support for me." (speech to text: "Blue Dev" is the test build, "flick" is Flic)
- Sam, 2026-12-13, on where those phones go: "Ram has always been to migrate them to tough spot birds. I think we've actually already learned it." (speech to text, read back as: the plan has always been to migrate them to TestFlight builds, and it may already be done)
- Sam, 2026-12-13, on how builds reach the Duo: "Manual only. Either I install from the page or you push after I make a direct request. Nothing automatic." And asked whether that goes for his iPad and old iPhone too: "No, it should apply to those ones too." A card or a message asking him to test a build is not such a request.
- Sam, 2026-12-13, on the names: "Perhaps we should call them the public build and the test build, since the test build is for testing and the public build is for the public." Asked whether that makes the red app Topo Test and its hub Topo Hub Test: "Yes, that's exactly what I meant."
- Sam, 2026-12-13, on the hubs: "I suppose what we need is a dev hub and a test hub, and I would keep the test hub, the one that connects to the public test flight build, running on BuddyBox under Sam, and then I would run the dev hub as needed on a MacBook to do specific build tests." In the names above, the hub on buddybox is the public one, Topo Hub, and the one on a MacBook is Topo Hub Test.
- CLAUDE.md: "One container, `iCloud.zone.hexagon.topo`, private database, custom zone `Topo`. Every bundle reads and writes that one, so the identifiers are a contract between them and not a per-target setting."
- CLAUDE.md, *The primary lease*: "two devices believing they are primary past the lease duration" is a serious defect. The lease names a device, so two apps with one device name are two minds on one lease.
- `docs/process.md`: "Sam tests a PR once, when it is all ready."
- Apple Developer identifiers, capabilities, signing and account settings are changed by Sam alone. No session changes them, and no script registers one as a side effect.

## Review Focus

Each is pinned to the test that would catch it.

1. **A development build replaces the released app.** `publish-topo.sh`, `push-install.sh`, `scripts/perf-run.sh` and the install commands in `docs/install.md` and `docs/simulator.md` each put a development-signed build on a phone. Pin: the test of `publish-topo.sh` against a fake `xcodebuild`, where a ref with the settings is archived with them and a manifest naming `zone.hexagon.topo.test`, and where, with Topo Test in main's slot, a ref without it is refused for main and for `--dev`; the test of `push-install.sh`, where plain Topo is refused for every device; `perf-run-test.sh`, where `--app` with plain Topo installs nothing and `--fresh` deletes nothing of plain Topo's. The commands in the docs are read by no test.
2. **A bundle in Topo Test still names the released app's group, scheme, task or extension.** The PR check's device build is unsigned, so its entitlements are not in it, and the team's profiles grant every keychain group of the team's (`4A5NSJ6Y3G.*`), so a leftover keychain group would sign and work. Pin, in two places: `others` runs `check-built-plist.sh` over the unsigned variant for what the plists hold, and a test reads each entitlements file's groups as written in terms of `TOPO_ID`; `publish-topo.sh`, `perf-run.sh` and `hub-dev-build.sh` run the check over the signed product before it is published or installed, and it fails there if it cannot read a signature. `check-built-plist-test.sh` gets one mixed product per identifier, each refused.
3. **The released app changes.** Pin: the same check with the released identity over the plain product, and `TopoIdentity`'s defaults compared in a unit test with the literals in the table below.
4. **The two apps are one device.** Pin: a unit test that each identity's entitlements name its own keychain group first, which is the group an item naming none is kept in, and the check over the signed product, which reads the group it was signed with.
5. **A Disconnect in Topo Test reaches the released app's connections.** Pin: a unit test that `KeychainConnectionStore`, which the phone and the hub share, takes both its group and its service from the identity, and that a phone and a hub of one identity get the same two; the device box below, which disconnects.
6. **Topo Test reaches Production.** Pin: `archive-upload-test.sh` refuses an archive that is Topo Test; and the check over the signed product refuses a phone or watch app signed for any CloudKit environment but Development, which a development signature names.
7. **A missing App ID or capability is registered by a script.** Pin: one check, `scripts/check-app-ids.sh`, with a test for an ID absent, for a capability absent and for an answer that could not be read; the tests of `publish-topo.sh`, `perf-run.sh` and `hub-dev-build.sh` each find no `xcodebuild` call when it refuses. What it cannot see is which group or container an App ID was given: the App Store Connect API documents a capability as a type with settings and names neither. `-allowProvisioningUpdates` creates and updates App IDs, so an assignment missed in the sitting may be made by Xcode at the first cut. Step 4 of the sitting asks Sam to look for that and to say whether the cut may finish one.
8. **A build reaches a phone nobody asked for.** Pin: the test of `publish-topo.sh` itself, for main and for `--dev`, plain Topo and Topo Test, with every one of Sam's devices and the other testers' paired and in reach, finds no install call; the test of `push-install.sh` finds none when no device is named.
9. **The two hubs share something, or stop sharing what they must.** The hub's app target has no tests, so its keychain service and the paths in the text it gives its mind move into TopoMind. Pin: TopoMind tests that the lock, the home, the agent's label, the keychain services and every path in the mind's text differ between the identities, and that the installer's and `op`'s locks do not; `hub-dev-build-test.sh` refuses a product with the released hub's ID.

## What differs and what is shared

`TOPO_ID` is the build setting everything is derived from: `zone.hexagon.topo` by default, `zone.hexagon.topo.test` for Topo Test.

| Thing | Topo | Topo Test | Why |
|---|---|---|---|
| iOS app | `zone.hexagon.topo` | `zone.hexagon.topo.test` | One bundle ID is one install |
| Extensions | `.widgets`, `.share`, `.broadcast`, `.assets` | `zone.hexagon.topo.test.widgets`, `.share`, `.broadcast`, `.assets` | An extension's ID starts with its app's |
| Watch app and its widgets | `.watch`, `.watch.widgets` | `zone.hexagon.topo.test.watch`, `.watch.widgets` | The same; `WKCompanionAppBundleIdentifier` names the phone app it came with |
| App group | `group.zone.hexagon.topo` | `group.zone.hexagon.topo.test` | It holds the widgets' slots, the shares waiting and the screen's stills. Shared, one app would draw and send the other's |
| Watch's app group | `group.zone.hexagon.topo.watch` | `group.zone.hexagon.topo.test.watch` | The same |
| Keychain group | `zone.hexagon.topo` | `zone.hexagon.topo.test` | It holds the device's name. Shared, both apps would be one device to the log and the lease |
| Connections' synced keychain group and service | `zone.hexagon.topo.connections` | `zone.hexagon.topo.test.connections` | A Disconnect clears the synced copy on every device. Shared, one in Topo Test would remove the released app's GitHub or 1Password token |
| Background task identifiers | `zone.hexagon.topo.turn.*`, `.surfaces` | `zone.hexagon.topo.test.turn.*`, `.surfaces` | Apple has a continued task's identifier start with the app's bundle ID |
| Screen share's preferred extension | `zone.hexagon.topo.broadcast` | `zone.hexagon.topo.test.broadcast` | The picker would otherwise offer the other app's |
| URL scheme | `topo` | `topo-test` | iOS does not say which app opens a scheme two apps claim |
| Name, icon | Topo, teal | Topo Test, red | Told apart on the home screen, in Settings, in the share sheet and on the watch |
| Folder made in iCloud Drive | `Topo` | `Topo Test` | Two apps mirroring one folder would carry one's memory into the other's |
| CloudKit container | `iCloud.zone.hexagon.topo`, `.board` | the same two | Production and Development are separate records |
| CloudKit environment | Production (TestFlight) | Development | It follows the signing; nothing is set |
| Push | capability on the App ID | capability on its own App ID | CloudKit sends to each app by its bundle ID; there is no key or certificate to make |
| Background modes | `remote-notification`, `audio`, `fetch` | the same | They are keys in the plist and belong to no identifier |
| Universal links | none | none | No target has an associated domain |
| Bundled voice and ear | asset pack from Apple | inside the app | As install-page builds have them today, about 630 MB |
| Log subsystem, queue labels, the other keychain service names, the models' download session | as they are | the same | Each is already held apart by the process, the container or the keychain group |

## What Topo Test is to Sam

- It starts empty on the phone and fills from Development's records: the conversation and memory that the iPad's and his old iPhone's install-page builds already share. It never shows the conversation in the released Topo. A device check that wants a long history or real memory says so in its steps and sets it up.
- It opens as a viewer wherever another device is Development's primary, with nothing to sign in to. Made the primary, it asks for its own sign-in with Claude and its own GitHub and 1Password connections. It asks for each iOS permission again on first use, and its widgets and controls are added separately.
- It spends the same Claude subscription. It is a Release build, so it uses the model chosen in its own picker, not the debug pin to Haiku.
- It takes the bundled models' space again, and the guest's home beside them.
- One Topo Test is installed at a time. Installing another PR's build, or main's, replaces the build and keeps the data.

## How it is built

`project.yml` gains four settings, with the released values as defaults: `TOPO_ID`, `TOPO_NAME` (`Topo`), `TOPO_SCHEME` (`topo`) and `TOPO_ICON` (`AppIcon`). Bundle IDs, entitlements, plist keys and display names are written in terms of them, and Topo Test is the same targets and scheme built with the four in `Distribution/TopoTest.xcconfig`, which xcodebuild puts over the project's (`-xcconfig`). There is no second set of targets, so a file or a capability added to Topo is in Topo Test with nothing else to remember.

Swift reads the identity from the product. Every app and extension with code of its own carries `TopoID`, `TopoName` and `TopoScheme` in its Info.plist, and one type, `TopoIdentity`, a product of its own in the TopoCore package so that an extension links nothing else, derives the app group, the connections' group, the task identifiers, the broadcast extension and the folder's name. A package's test runner, which has no such key, gets the released values. Signing backs this up in part: an app group the App ID does not have is refused. A keychain group is not, because the team's profiles grant them all, so what a bundle's entitlements name is the only guard there and the product check reads it from the signature.

The icon is drawn by `Design/make-icons.swift` from the same stone and mark under a red cast, as `AppIconTest` for the phone and the watch, and is committed like the others.

`scripts/check-built-plist.sh` is told which identity it is checking and reads every bundle in the product: the IDs, the groups in the signature, the scheme, the task identifiers, the companion's ID. It fails a product that mixes the two. It runs in the PR check over an unsigned build, and in every script that signs one over the product it signed. `scripts/archive-upload.sh` refuses an archive with any bundle ID but the released one, so Topo Test cannot reach TestFlight.

`scripts/perf-run.sh` and the install commands in `docs/install.md` and `docs/simulator.md` put Topo Test on a phone, since each would otherwise install a development-signed build over the released app. `perf-run.sh --app` refuses a bundle that is not Topo Test. Simulator runs keep plain Topo: no released app is there to protect, and the suites' grants and paths name it.

## The hub

A hub pairs by records and not by an identifier: a phone defers to whichever hub holds the lease in its own CloudKit environment. So Topo on TestFlight keeps the released hub, and Topo Test never sees it. Topo Test works with no hub, its own mind answering on the phone, and a PR that does not touch the hub is tested that way.

**Where each runs.** The public hub, Topo Hub, runs on buddybox under Sam's account and serves Topo from TestFlight. Topo Hub Test runs on a MacBook when a build needs it and is quit afterwards. Which MacBook is not settled.

A PR that does touch the hub needs a development hub, and that hub gets its own identity, **Topo Hub Test** (`zone.hexagon.topo.test.hub`). Today `scripts/hub-dev-build.sh` makes one with the released hub's bundle ID, and everything the two keep on a Mac has one name. During #922's checks on 2026-12-13 macOS raised a keychain prompt for the development hub's device-ID item at every launch, and only Sam's password gets past it. The likely cause is one item with two owners: both hubs ask for the service `zone.hexagon.topo.hub`, and their signatures' designated requirements differ (`codesign -d -r-`: the released hub's wants the team's Developer ID certificate, the development hub's one Apple Development certificate), so to macOS the second is another program asking for the first one's item. The two also share the lock that allows one hub to run, the mind's home, the defaults and the launch agent, so running one stops the other.

**It needs that identity on a Mac of its own too.** The lock and the folder stop mattering there. Two things do not:

- **Connections.** The hub reads GitHub's and 1Password's tokens from the iCloud Keychain, by service and group. Under the public hub's names it would not find the ones Topo Test connected, and its Disconnect would take the public app's away on every device.
- **The prompt.** A MacBook that has run any hub before may hold that hub's items under `zone.hexagon.topo.hub`, made by another signature. Under its own service Topo Hub Test asks for none of them.

| Thing | Topo Hub | Topo Hub Test |
|---|---|---|
| Bundle ID and defaults domain | `zone.hexagon.topo.hub` | `zone.hexagon.topo.test.hub` |
| Keychain service (device ID, key, screens' tokens) | `zone.hexagon.topo.hub` | `zone.hexagon.topo.test.hub` |
| Connections' keychain service and group | `zone.hexagon.topo.connections` | `zone.hexagon.topo.test.connections`, the same two as Topo Test's on the phone, since a synced item is found by both; the Mac's login keychain goes by service alone |
| Folder in Application Support (the mind, its login, the hub's lock) | `Topo Hub` | `Topo Hub Test` |
| The same folder, as the hub's instructions to its mind name it (`HubTools.swift`: `launch.json`, `inbox.json`) | `Topo Hub` | `Topo Hub Test`; left as it is, Topo Hub Test's mind would write the released hub's watch list, which that hub runs |
| Launch agent | `zone.hexagon.topo.hub.agent` | `zone.hexagon.topo.test.hub.agent` |
| Updates | Sparkle's feed | none, as now |

With its own names Topo Hub Test makes its own keychain items and has nothing of the released hub's to ask for. A rebuild has the same requirement as the build before it, so it should read them with no prompt; the Mac check under *Proof* is what shows it. If a prompt still comes, those items move to the data protection keychain, which goes by access group and not by program, under Topo Hub Test's own group. Both hubs can run on one Mac, each holding the lease of its own environment, so a check on buddybox stays possible. Two locks stay shared because what they guard is the Mac user's and not the hub's: the one round Claude Code's installer (`claude-fetch.lock`, which keeps its present path) and the one round `op` (`topo-op.lock`). Both advertise `_topo._tcp` on the network; a phone holds its own hub's key, and another's fails the handshake (`SecureNudgeTests`). Topo Hub Test needs Claude Code signed in once in its own folder, and macOS asks again for its calendars, reminders and local network.

**What the MacBook needs:**

- Sam's iCloud account signed in on the Mac account it runs under, with iCloud Keychain on. A hub and a phone meet in one Apple ID's private records and nowhere else.
- To be registered with the team as a device, since a Mac development profile lists the Macs it runs on. That is Sam's step at developer.apple.com, or a Mac that is registered already. `hub-dev-build.sh` passes `-allowProvisioningDeviceRegistration` today, which registers the Mac it runs on by itself, so the hub's PR takes that out.
- A build. Either the MacBook makes it, with Xcode and the team's certificate, or buddybox does and it is copied over. The second needs less of the MacBook. It needs `hub-dev-build.sh` to be told which Mac the profile must list, where today it asks for the one it runs on.
- Claude Code signed in once in Topo Hub Test's own folder, and the permissions macOS asks for at first use.
- To be awake, with the mind's switch on, for as long as the check lasts. Asleep or quit, its lease lapses and Topo Test answers on the phone by itself.

## Cutting, installing and checking a build

- **`publish-topo.sh`** (samdu/experiments) builds a ref that has `Distribution/TopoTest.xcconfig` with it, for main and `--dev <PR>` alike. It checks the signed product, writes Topo Test's bundle ID and title into the manifest, and records which app it is in the slot's `version.json`.
- **After the cutover it publishes nothing else.** Once main's slot holds Topo Test, a ref without the setting is refused, for main and for `--dev`: an old ref, a revert of the first PR and a PR that has not merged main in would each be plain Topo. The refusal says which, and the janitor reports it.
- **Before anything archives Topo Test**, `scripts/check-app-ids.sh` reads the team's App IDs and their capabilities with the App Store Connect key, and stops, naming what is missing, unless all of them are there. `-allowProvisioningUpdates`, which every signing script passes, could otherwise register one by itself. `perf-run.sh` and `hub-dev-build.sh` read no such key today and read it as the publish does; without it they refuse.
- **Cutting a build pushes it nowhere.** A build goes to the install page and to no device, main's and a PR's alike, from the merge of the publish script's own PR. `push-install.sh` takes the device by name and installs nothing without one, and a session runs it only when Sam has asked for that push. It takes a Topo Test ipa and no other, so it can put plain Topo on no device. A requested push still says so and waits when that device holds a build under test.
- **The install page** keeps main's slot and one slot per open PR, and names each from what its `version.json` records. A Topo Test build's button reads **Install Topo Test (main)** or **Install Topo Test (#N)**, with a line that the released Topo stays. A build with nothing recorded is plain Topo, keeps the button it has and says that it replaces the Topo on the phone. The first publish of Topo Test from main removes every slot that holds plain Topo, `topo-mac` included. The older page at main's own address takes the same name and line.
- **A PR's dev slot** lives as it does now: made by `--dev`, removed by a later `--dev` run once the PR has merged or closed or its checks' issue is closed. After the merge a device keeps the PR's build until Sam taps main's button or the next PR's.
- **A device box** is run in Topo Test. Its issue in samdu/topo-link keeps the title, the sections and the `box:` line, and the steps say "in Topo Test" where they name the app. Topo Test answers on the issue through its own GitHub connection. The janitor's counting does not change, since a result names the device and the build.
- **A box that needs Production**, an asset pack or a released hub, is checked on TestFlight after the merge, as now.

## A build for one person

Sam has named two builds that are for somebody and not for everybody: a per-person build off a named branch for another tester, and one with Flic button support for himself. This plan builds neither and leaves room for both.

- **Identity.** Such a build is one more value of `TOPO_ID`, with its own name and icon: `zone.hexagon.topo.<name>`. Everything in the table above follows from the value, so it stands beside Topo and Topo Test. The product check and the App ID check take any identity and hold a bundle to that one. An App ID, with any capability Topo lacks, is another short sitting of Sam's.
- **Its source.** A branch that carries the feature, its entitlement and its usage string, kept up to date by merging main in. It is never opened as a PR into main, so the janitor has nothing to merge, and main's project gains neither the capability nor the code.
- **Who gets it.** Nobody by itself: no merge and no schedule cuts one. A session cuts it when Sam asks, into a slot of its own whose link is given to that person, or pushes it to a device he names. For anybody's phone but his own that takes his word each time, for the signing as for the install.
- **Records.** It is development-signed, so it reads Development's records on the Apple ID of whoever holds the phone. A tester's are their own: empty, or what an earlier development build of Topo left there. Sam's Flic build would join Topo Test's conversation as another device.
- **When it is not needed.** A feature that may ship in Topo is an ordinary PR, tested in Topo Test from its slot and then merged. Flic support is not one: by Sam's decision Topo leaves Flic to Daphne (`docs/roadmap.md`, *A standing call*), so with Topo it could only be a build of his own. The proposed Topo house build, for what cannot pass App Review, can take an identity by the same setting.

## What Sam does once

One sitting, under half an hour, at [Certificates, Identifiers & Profiles › Identifiers](https://developer.apple.com/account/resources/identifiers/list), team 4A5NSJ6Y3G, in this order. No session does any of it.

1. **App Groups › +**, two groups: `group.zone.hexagon.topo.test` (description `Topo Test`) and `group.zone.hexagon.topo.test.watch` (`Topo Test watch`).
2. **App IDs › + › App**, eight explicit bundle IDs. Tick each one's capabilities and register it.

    | Description | Bundle ID | Capabilities |
    |---|---|---|
    | Topo Test | `zone.hexagon.topo.test` | App Groups: `group.zone.hexagon.topo.test`. HomeKit. iCloud, with CloudKit: `iCloud.zone.hexagon.topo` and `iCloud.zone.hexagon.topo.board`. Push Notifications |
    | Topo Test widgets | `zone.hexagon.topo.test.widgets` | App Groups: `group.zone.hexagon.topo.test` |
    | Topo Test share | `zone.hexagon.topo.test.share` | App Groups: `group.zone.hexagon.topo.test` |
    | Topo Test broadcast | `zone.hexagon.topo.test.broadcast` | App Groups: `group.zone.hexagon.topo.test` |
    | Topo Test assets | `zone.hexagon.topo.test.assets` | App Groups: `group.zone.hexagon.topo.test` |
    | Topo Test watch | `zone.hexagon.topo.test.watch` | App Groups: `group.zone.hexagon.topo.test.watch`. iCloud, with CloudKit: the same two containers. Push Notifications |
    | Topo Test watch widgets | `zone.hexagon.topo.test.watch.widgets` | App Groups: `group.zone.hexagon.topo.test.watch` |
    | Topo Hub Test | `zone.hexagon.topo.test.hub` | iCloud, with CloudKit: the same two containers. Push Notifications |

3. **Open each of the eight again** and choose **Configure** (or **Edit**) beside App Groups and iCloud: assign the group, and for iCloud choose "Include CloudKit support" and assign the two containers. Apple documents this on a registered App ID; if the registration form offers it, it can be done there.
4. **Look once down the eight** for an App Groups or iCloud row that still has nothing assigned, then say that it is done and that the first cut may run. Xcode makes the development profiles for these IDs as it archives, as it does for Topo's today, and would finish an assignment that was missed; his word covers that too, or he says to stop and tell him instead.

Nothing else is needed: no container, no App Store Connect record, no certificate, no push key and no device registration.

## Moving Sam's devices over

1. **The Duo, first.** The released Topo is left alone. Sam installs Topo Test from PR 1's slot on the page. Another device is Development's primary, so it opens as a viewer: he taps **Make this device the primary…**, which signs the old primary out, signs in with Claude, and connects GitHub, which the checks answer through.
2. **The iPad and the old iPhone, after PR 1 merges.** Each carries plain Topo from the install page, and both are viewers by then, with no login to end. Sam deletes it and installs Topo Test from main's button, so a device is in Development's records as one app and not two. Topo Test opens there as a viewer, and the conversation and the memory come from the records. What was kept only in the old app does not come back: its widgets, and files in the guest's home. TestFlight's Topo can then go on either.
3. **The watch.** Topo Test's watch app is installed from the phone beside the released one. Its complications are added again if he wants them.
4. **The other testers' two phones** go to Topo from TestFlight, which is Sam's plan for them. He thinks it may have happened already, and the records here cannot say:
    - the last install of Topo on either that is recorded is main's build 429163, on both, on 2026-10-26;
    - every `--dev` publish whose log is kept, to 2026-12-13, skipped both;
    - main's publishes offer both phones every build, and the janitor keeps only whether the publish succeeded, so nothing says which builds they took since;
    - the public TestFlight link opened on 2026-11-24 and Sam was to tell them himself. No record says that either moved.

    A phone that did move can have been moved back: on 2026-12-09 a push of main's replaced the TestFlight Topo on Sam's own phone, which is why that phone is excluded, and theirs are not. The second PR's merge ends those pushes. A phone still on a development build goes on working and is updated no more until its owner signs out, deletes it and installs from TestFlight, where the conversation and the memory start empty. This work does nothing on either phone, whichever it carries.
5. **buddybox.** With the hub's PR, a session asks Sam before it removes the development hubs that carry the released hub's identity: `Topo Hub Dev.app` in the account's own Applications folder and the copies in the `topo-hub-<PR>` folders under `/Users/Shared`. Opening one takes the released hub's lock and raises the prompt.

## The order of the work

1. **samdu/topo: Topo Test as a build (the smallest first PR).** The four settings, `TopoIdentity`, the red icon, the product check and the App ID check, `perf-run.sh`, and the docs for what they do: `docs/install.md`, `docs/simulator.md`, `docs/perf.md`, and CLAUDE.md, whose *Where the risk lives* gains a development build acting on the released app's data. Every default is the released value, so a build that passes none of the settings is plain Topo as it is. It needs none of Sam's sitting until its device box.
2. **samdu/experiments: the publish, the push and the page.** It merges before PR 1's device build is cut. At its own merge every automatic push ends, for every device; plain Topo is still published to the page and named there as it is today, because the rest turns on the setting in the ref and the identity in the slot. Sam's sitting comes before that cut.
3. **samdu/topo: Topo Hub Test.** The hub's names, `hub-dev-build.sh` behind the App ID check, and `hub-mind.sh --test`. It depends on 1 alone, and its Mac check waits for a MacBook.

**The cutover is PR 1's merge.** From then main has the settings, so the janitor's next publish puts Topo Test in main's slot, and empties the plain slots. No device changes until Sam installs something. Until he has deleted the plain Topo on the iPad or the old iPhone, that app goes on as the device it was. An open PR merges main in before its next device build.

The hub stays third. A hub is wanted for specific build tests and not all the time, and Topo Test works with none. Until it lands a development hub has the public hub's names, with the prompt and the shared connections above; a PR that needs one waits for it or for Sam at the Mac.

## Proof

- **The suites:** everything pinned above.
- **A simulator:** both apps installed on one simulator, each launched, with separate containers and the two icons in one screenshot. An unsigned simulator build proves no entitlement, so it proves nothing about groups, the keychain or push.
- **Only a device,** as boxes on the first PR:
    - with Topo from TestFlight on the phone, install Topo Test: both icons stand, and Topo still opens on its own conversation, signed in;
    - send a turn in each: each answers, and neither shows the other's;
    - add a widget from each, share a page to each and tap Topo Test's widget: each app has its own, and the tap opens Topo Test;
    - lock the phone during a spoken reply in Topo Test: it goes on to its end;
    - last, with every other result sent, disconnect GitHub in Topo Test: Topo's own GitHub connection still stands. Connect it again afterwards.
- **Only a Mac,** on the hub's PR, on the MacBook: start Topo Hub Test, quit it, put a rebuilt one in its place and start that. There is no keychain prompt at any launch, Topo Test's turns are answered by it while it runs, and Topo from TestFlight goes on being answered by the public hub on buddybox.

## Risks

- **An identifier is missed, and a development build acts on the released app's data.** This is the main risk. Signing refuses a wrong app group and nothing refuses a wrong keychain group, so the check over the signed product is what guards that. Nothing guards the iCloud Drive folder, which the person picks, so its name differs.
- **Development's records are shared by every install-page build.** A PR that writes a bad record writes it for Topo Test on each of Sam's devices, as it does today. The released Topo is out of its reach.
- **No test covers an app with managed asset packs and no App Store Connect record.** The bundled copy is what Topo Test loads, so nothing should ask for the pack. The first device build shows whether iOS minds, and if it does Topo Test leaves the Background Assets keys out.
- **Two apps can speak, listen and notify at once.** They are two apps to iOS, which settles the audio session between them as between any two. A notification says which it came from.

## What is open

**Which MacBook runs Topo Hub Test.** Nothing before the hub's PR depends on it.
