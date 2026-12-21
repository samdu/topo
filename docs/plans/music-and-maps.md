# Music and maps: one MusicKit data layer, and the maps card

**Parked until the music and maps step is reached** (`docs/roadmap.md`, step 4, #1100): no work starts before Things and the watch are done. This is a plan: no code comes with it.

Issues #1097 (the data layer), #1098 and #1099 (the two spikes) and #358 (the maps card). `topo music` has two halves that do not match. The phone's (#926, merged) drives MusicKit in-process. The Mac hub's (#948, a parked draft) scripts the Music app and has never run against a real Music app. Each can do what the other cannot.

**In one line:** one MusicKit data layer (catalogue search, library search, play by ID) shared by the phone and the hub, per-device edges around it for what MusicKit cannot reach, two spikes that settle the edges, and a maps card for a place or route in a reply. About **44 engineer-hours: two spikes and five PRs**, with the Mac's playback route and the phone's speaker choice still open until their spikes.

## Global Constraints

- The repo owner, 2026-12-20: "it's kind of wild that the Mac can't play an album by ID, even when it can play a song or a playlist by ID. And it can't search... The phone can search the catalog, and the Mac can't. And the Mac can search the library, but the phone can't."
- The repo owner, 2026-12-20: "My thinking is that MusicKit should offer more or less the same service on every device, so we should do as much of what we do through MusicKit as possible, and then fill in around the edges on each device by, e.g., using Application Music Player on the Mac or using shortcuts to set AirPlay endpoints on iOS."
- The repo owner, 2026-12-20: "I may have misspoken when I used Application Music Player as an example, we're not married to that." The Mac's playback route is the spike's to choose, from every route the platform offers.
- The repo owner, 2026-12-20, on the order: "When we wrap up this sprint, the next one should be implementing Things, after Things, it's the watch sprint. Then after the watch we'll do music & maps".
- **Parity.** Every `topo music` form works from the phone and from the hub, or says why not. `docs/process.md`, *Both sides*: "the same forms, output and exit codes"; a part one platform alone has is "named in the plan with the written reason it has no other half, citing Apple's page where the reason is the platform's". The citations are written in slice 7.
- **MusicKit as far as it goes.** What MusicKit reaches on both platforms goes through MusicKit. A scripted or Shortcut route is only for what MusicKit cannot do on that device.
- Maps: a reply shows what Claude Code's own clients would show, so the link stays as the fallback in text (#358).
- CLAUDE.md, *The tool service*: "a permission asked for at any moment but a tool's own call, asked twice at once, or a refusal answered as an empty result" is a serious defect.

## Review Focus

Each entry is pinned to the test in the implementing PR that would catch it.

1. **The two halves printing differently.** `testSharedFormsPrintTheSameLinesOnBothHalves` runs the same cases against the phone's tool and the hub's (slice 3, slice 4).
2. **A refusal read as an empty list.** `testADeniedMusicAuthorizationPrintsItsOwnLine` and `testNoSubscriptionPrintsItsOwnLine`, on both devices (slice 3).
3. **`play album` on a Mac whose player is not the Music app's.** `testNowAfterAMacPlayReportsWhatIsPlaying` plays through the chosen route, then reads `now` (slice 4).
4. **A speaker set on the Mac that names a speaker not on the network.** `testSpeakersSetRefusesAnUnknownNameWithTheKnownOnes` (slice 4).
5. **A card with no network or no map.** `testACardWithNoSnapshotDrawsTheLinkText` (slice 6).

## Where the two halves are

| Form | Phone (#926) | Mac hub (#948) |
|---|---|---|
| `now` | yes | yes, same line |
| `play`, `pause`, `next`, `previous` | yes | yes |
| `playlists`, `playlist ID`, `recent` | yes | yes, same lines |
| `play song ID` | yes | yes |
| `play playlist ID` | yes | yes |
| `play album ID` | yes | no |
| `search TERM` (the catalogue) | yes | no |
| `search TERM --library` | no | yes |
| `speakers`, `speakers set NAME…` | no (iOS has no call) | yes |
| `import PATH` | no (iOS has no call) | yes |

The phone drives `SystemMusicPlayer`, which is the Music app's own player. The Mac scripts the Music app (JXA reads, AppleScript acts) and needs the Automation permission for Music.

## What MusicKit reaches on macOS

Checked against Apple's documentation, 2026-12-20:

| API | macOS |
|---|---|
| `MusicCatalogSearchRequest`, `MusicCatalogResourceRequest`, `MusicAuthorization`, `MusicSubscription` | 12.0+ |
| `MusicRecentlyPlayedRequest` | 13.0+ |
| `MusicLibraryRequest`, `MusicLibrarySearchRequest`, `MusicLibrary`, `ApplicationMusicPlayer` | 14.0+ |
| `SystemMusicPlayer` | absent |

On iOS the library requests are 16.0+.

So catalogue search, library search and album, song and playlist by ID can be one data layer on both devices. Only the Music app's own player is not on macOS.

## 1. The data layer

One MusicKit layer shared by the phone and the hub (`Apps/Shared`): catalogue search, library search, and `play song|playlist|album ID`, with one set of forms and one set of printed lines. The phone gains library search; the Mac gains catalogue search and `play album`. #948's scripted reads give way to it where MusicKit covers them, and stay scripted only where it cannot reach: speakers, import, and the Music app's own state.

Catalogue play needs a subscription on either device. A refusal prints a line, never an empty list. Whether `MusicAuthorization` works for the Developer ID hub is not known until spike #1098's third step.

## 2. Per-device edges

- **The Mac's playback and speakers.** Settled by spike #1098 below.
- **iOS speaker choice.** iOS has no API to choose an AirPlay speaker; Shortcuts has *Set Playback Destination*. Settled by spike #1099 below. If it cannot work, `speakers` is the Mac's alone and says why.
- **`import PATH`.** The Mac's, scripted: adding a file to the library has no MusicKit call and iOS has none at all. It stays in the table as a difference the platform forces.

## 3. Spike #1098: the Mac's playback and speakers

**Question.** On the Mac, which route plays what the mind asks and chooses AirPlay speakers, with MusicKit as the data layer? It must not presume `ApplicationMusicPlayer`, which the repo owner named only as an example. Candidates:

- `ApplicationMusicPlayer` (MusicKit, macOS 14+), a separate player that does not touch the Music app's own state, so a song the mind starts may not be the one the Music app shows.
- The scripted route (osascript to the Music app), which can choose speakers.
- Any other route the platform offers, as good a candidate.

**The spike**, on one Mac with a Music subscription, a throwaway tool:

1. Play a song, a playlist and an album by ID through each route. Record what the Music app shows and whether the sound is the same player's.
2. Whether each route takes an AirPlay destination (any API, or the system's output route). If not, what the scripted `speakers set` still needs and whether the two coexist.
3. What each route needs in permissions (MusicKit authorization against Automation for Music) and from a hub running as the person.

**Done when** the issue says which route the Mac's playback uses, or which split (MusicKit reads, scripted playback and speakers), with the measured reasons.

## 4. Spike #1099: choosing the speaker on iOS through a Shortcut

**Question.** Can Topo set the speaker on the phone through a Shortcut that sets the playback destination, run by URL (`shortcuts://run-shortcut?name=…`) or an App Intent that runs it?

**The spike**, on a phone:

1. A Shortcut that sets the playback destination to a named speaker. Does it work with Topo in the foreground, in the background and with the phone locked, and what does the system show (Shortcuts brought forward, a banner, a prompt)?
2. How the Shortcut gets onto the phone (the person installs it once; whether the app can offer it) and how the speaker's name reaches it (an input to the Shortcut).
3. Whether a Shortcut can also list the available destinations back to Topo.

**Done when** the issue says whether the phone's `topo music speakers set NAME` can exist, how it is set up and what the person sees when it runs, with a device check.

## 5. Maps (#358)

A place or route in a reply (from `topo search`, `eta`, `route`, #289) draws as a card: a map snapshot (MapKit's snapshotter or an embedded map), the name and address, the distance or ETA by mode, and a tap that opens Apple Maps on the same thing the link does today. The link stays in the text as the fallback. Whether a hub mind's reply draws the card is open: the card is the chat's drawing of the link in a reply, a hub reply's pictures reach the phone as records (`docs/plans/hub-reply-images.md`), and `topo maps` has a hub half only in `docs/plans/hub-parity.md`'s plan. Slice 6 settles it before it builds, and puts it to the owner if the route is not the link's.

## 6. Slices

Hours are an engineer's, excluding suite wall time, and are a first guess: the Mac's route and the phone's speakers move with the spikes.

1. **Spike #1098** (about 4 h), a Mac with a subscription. A throwaway tool, no PR but the issue's answer.
2. **Spike #1099** (about 4 h), a phone. Same.
3. **The shared data layer** (about 10 h). Catalogue and library search and play by ID in `Apps/Shared`, the phone moved onto it, the forms and lines pinned by tests that run the same cases against both. Phone device box.
4. **The hub on the data layer** (about 8 h). #948's reads replaced where MusicKit covers them, `play album` and catalogue search on the Mac, the Mac's playback route from slice 1. Waits on slices 1 and 3. Hub device box on a real Music app, which #948 has never had.
5. **The phone's speakers** (about 5 h), if slice 2 says they can exist. Otherwise a written reason in `docs/`. Device box.
6. **Maps card** (about 10 h). The card, its snapshot and its tap. Device box.
7. **The docs** (about 3 h). The forms table, the differences and their reasons, and the kit map (`docs/audits/apple-kits-2026-12.md`).

## Questions for the owner

1. **If spike #1098 finds no single route that both plays and reaches the speakers, is the split (MusicKit reads, another route for playback and speakers) acceptable?** Put to the owner with the spike's numbers.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof:

- **The suites:** the tests named in *Review Focus*, against fakes.
- **A phone:** the boxes in slices 2, 3, 5 and 6.
- **A Mac with a real Music app and a subscription:** the boxes in slices 1 and 4. Not known until then: which route plays on the Mac, whether the hub can be authorised for MusicKit, and whether the phone's speaker Shortcut runs with the phone locked.
