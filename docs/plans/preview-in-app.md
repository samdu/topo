# Previewing an activity or a widget before it goes live

This plan is for #987. Previews are one feature, whichever mind is answering, the phone's or the hub's. Topo draws a Live Activity or a widget slot without starting or setting it. The person sees the pictures in the chat and asks for changes, and Topo looks at the same pictures to check its own layout. Nothing goes live until the mind runs `topo activity start` or `topo widget set` with the document it previewed.

**The proposal in one line:**

- `topo activity preview SLOT JSON` and `topo widget preview SLOT JSON`:
    - judge the document exactly as `start` and `set` do;
    - draw each surface it fills with the extension's own views and wrappers, through `ImageRenderer`;
    - write one PNG per surface into the guest's home, each under a name never used before, and print the paths.
- The mind reads the PNGs itself and shows them to the person as reply images, `![Lock screen](/home/topo/previews/…png)`, which the chat already draws from the guest (`GuestImages`, `docs/chat.md`).
- On the hub, the mind asks the phone to draw them (`topo --device iphone activity preview …`):
    - the phone sends each picture back as an `Attachment` record, and the hub puts them in the mind's home;
    - the hub's reply shows them through #989's path (`docs/plans/hub-reply-images.md`, in #990).
- No new transcript mechanism, no new record type or field, and no Apple step.
- The feature is not done until both the phone's half and the hub's half work.

Each claim below is marked **(code)** where it was read from main (`bd04b3b2`; sizes, `Theme.adaptive`, `HubTools`' messages, `WidgetSlotEdits`, `HomeFile.clear` and `Device.Kind` checked by this plan's engineer) or from #971's branch, and **(guess)** where it is memory or reasoning not yet checked. #971's render test (`WatchRenderTests`, commit `63c8f21e`) is on its engineer's local branch and not yet pushed to the PR's head; it is read from there.

## Global Constraints

**What the owner asked for:**

- **#987, the owner's word, 2026-12-15:** "I think we probably need to bake in a way to preview these in the app itself so that we don't have to push it live and see what it looks like. Also that, you know, Topo won't have to push it live. You can iterate on it in a thing or in the chat."
- **The owner's ruling, 2026-12-15 (relayed by the PM):** "Do 2 first, and then just do previews as one feature." That means:
    - #989, a hub reply's picture, comes first;
    - widgets are in;
    - previews in a Thing wait for #936.
- **#987's questions:**
    - widgets as well as activities;
    - which sizes;
    - reuse "the drawing code and the render test #971's engineer used (`ActivityRegionView` through `ImageRenderer` at the watch's Smart Stack sizes), so preview and live cannot drift apart";
    - what it cannot show faithfully;
    - how the picture reaches the chat and the guest.

**CLAUDE.md, *Where the risk lives*:**

- **The widget as a document:** "a value reaching `WidgetNodeView` unchecked — a number not finite or out of its range, a name not a case, a symbol the system lacks — or one bad field or node taking more than itself down with it". A preview is drawn from the same reading, so the same words hold of it.
- **A Live Activity's document:** "a start or an update sent without `ActivityPayload` judging the attributes and the state together", "a poll that follows a redirect, reads past its cap or outlives its deadline", and "a listing, a start, an update or an end acting under any login but the one its call carries (`ToolCall.context`)". A preview is held to these as a start is.
- **The tool service:**
    - "a call carrying a login other than the one its launch was started under (`ToolCall.context` ...), or a tool that keeps something under the login judging a mark it took itself after an await rather than the one its call carries";
    - "a tool's output in a log line".
- **The mind's reach from the hub:** "the phone's list is the whole of what a Mac may run there (`RemoteCallRunner.allowed`): a serious defect is a tool run that the list does not name, a tool added to it that hands out a credential or the person's files (`github`, `secret`, `files`, `photos`, `screen`, `open-url`, `context`) ... one run after its 45 s or after it was cancelled ... one answered with the tool's words under a login that ended while it ran". The list's own comment keeps out tools that "write into the guest's home" **(code)**.
- **The share sheet, a file reaching the hub's mind** (`TurnAttachment`), which slice 4's records and placement are held to: "a file written into the mind's home through a link, under a name that is a path or hidden, over a file already there with other bytes, half-written under its name ... or a file's name or path in a mark or log line".

**Other docs:**

- **`docs/guest.md`, a file the app writes into the guest's home:** through `HomeFile`, "a descriptor walked down from the home one name at a time with no link followed, and the file written under a hidden name and given its own with a hard link, which is made only where nothing is". `topo screen look` draws "each look's name ... fresh, so a copy is as old as the look that made it".
- **`docs/chat.md`, a reply's image:**
    - "a regular file of at most 8 MB";
    - decoded "no larger than 2048 pixels on its long side";
    - drawn "as wide as the column, no taller than `imageMaxHeight`", which is 320 points **(code: `Look.swift`)**.

**The repo is public:** no person, host or address in code, help or docs.

## Review Focus

Each entry is pinned to the test that catches it, in the slice named.

1. **Preview and live judging differently.**
    - `start` and `preview` share one preparation (`ActivityTool.prepare`: read, poll, `ActivityPayload.fit`), and the pictures are drawn from the fitted state.
    - `SLOT` is required, so the attributes the budget counts are the start's. `started` is encoded at its longest, so a preview is never judged more leniently than the start that follows it.
    - Pin: `ActivityPreviewTests.previewsWhatStartWouldSend` (slice 3). It runs each of `ActivityTool.examples`, the labels-dropped tracker of `ActivityDocumentTests` and an over-budget document through both. It asserts that the drawn state is the fitted one (no labels) and that the two refusals match.
2. **The widget's judging.**
    - `widget preview` runs `set`'s whole judging (`WidgetSlotEdits`): the slot's name, `_default` refused, `slotLimit`, a refused `run` rewritten to `open` with its `unlock` cleared. It draws the document as `set` would keep it.
    - The families drawn are those the extension declares (`SurfacePresentation.families`) for which `tree(for:)` gives a tree. Each tile says whether its tree is the family's own or the `default`'s.
    - The images said to be missing are those of the trees drawn at the preview's moment (`tree(for:at:)`).
    - Pin: `WidgetPreviewTests.judgesAsSet`, `.drawsTheFamiliesSetWould` and `.missingImagesAreTheDrawnTrees` (slice 2).
3. **Preview and live drawing differently.**
    - Every layout wrapper the extensions put round a region or a slot, and the background colour, move into `Apps/Shared`, and both the extensions and the preview call them. The wrappers are the lock screen's `.padding()`, the expanded island's `.padding(.horizontal, 4)` and the small family's `smallInset`.
    - Pin: `PresentationInsetTests` (slice 1) measures each wrapper rather than comparing pictures. It draws a rectangle that fills whatever room it is given in each region and family through the shared presentation, measures how far its ink stands from each edge, and checks that against the insets the extension draws at slice 1's base: `.padding()` on the lock screen, 4 on each side of the expanded island, and `smallInset`. Reference images re-recorded in the same PR could not catch a lost wrapper; a measured inset does.
    - Pin: `scripts/tests/widget-extension-layout-test.sh` fails if `Apps/Widgets/TopoActivity.swift`, `TopoWidgets.swift` or `TopoMoment.swift` calls `padding`, `frame`, `background`, `clipShape` or `offset` (with arguments or a trailing closure), or draws `ActivityRegionView` or `WidgetNodeView` bare. The signed-out view moves into the shared presentation with the rest, so the test has no exception (slice 1).
    - Pin: `PreviewSheetTests.tilesAreThePresentation` asserts that each preview tile is pixel-equal to the shared presentation drawn alone at its size (slice 2).
4. **A preview that does something.**
    - A preview starts no activity and reserves no slot (`ActivityKeeper.reserve`). A preview waiting on a poll never makes a `start` fail with "starting".
    - It writes no slot, record (beyond slice 4's own) or app-group file, calls no `SurfaceWrites.expect`, reloads no timeline, asks for no local network access, makes no cue and runs no control.
    - Pin: `ActivityPreviewTests.previewTouchesNothing` and `WidgetPreviewTests.previewTouchesNothing`, over the fake host, the keeper, `SurfaceStore`, `SurfaceWrites` and the reloader (slices 3, 2).
5. **A preview under an ended login.**
    - Both tools take the call's mark (`ToolCall.context`). `WidgetTool`'s preview takes it.
    - The mark is judged after the last await, the render's and the PNG encode's included, before the first file is written.
    - Pin: `ActivityPreviewTests.endedLoginWritesNothing` and `WidgetPreviewTests.endedLoginWritesNothing`, ending the login inside the poll and inside the encode (slices 3, 2).
6. **The files.**
    - Each picture is written through `HomeFile` under `previews/`, named `<UTC to the second>-<slot>-<surface>-<8 random hex>.png`, never over a file already there. A name already taken is drawn again rather than answered with the old path, as `topo photos` does **(code)**.
    - The tool removes only names of that pattern, one by one with no link followed, never by `HomeFile.clear`, which is only for a folder that holds nothing but the app's own **(code)**. It removes them at the login's end (`LoginLife.onEnd`) and after 7 days.
    - Pin: `PreviewFileTests.twoPreviewsInOneSecondAreTwoFiles`, `.removesOnlyItsOwn` (a guest file of another name left alone) and `.goesWithTheLogin` (slice 2).
7. **A picture the person cannot read.** Each surface is its own image, drawn on a canvas as wide as the chat's column at that surface's true size, so the column's fit draws it at 1:1. A tile that does not fit is drawn smaller and its caption says by how much: `systemLarge`, taller than `imageMaxHeight`, and on a 393-point phone `systemMedium` too, since the reply column there is 291 points (the screen less the transcript's 16-point margins and the 70 kept beside Topo's replies) **(code)**. The canvas is laid out by the look the chat wears (`Look.worn`), not the compiled one. Pin: `PreviewSheetTests.canvasIsTheColumn` for every surface and a worn look (slice 2).
8. **A blank picture.** A tile with no ink is "preview drew nothing" for its surface, not a file. Pin: `PreviewSheetTests.blankIsAFailure`, with an empty node tree drawn off screen (slice 2).
9. **A picture that reads as the real thing.** Every image carries its surface's name, its size in points, its appearance (light or dark) and the word *approximate* where §4 says so. Pin: `PreviewSheetTests.everyTileIsLabelled`, which reads the sheet's layout, not its pixels (slice 2).
10. **A preview asked for from the hub.**
    - Until slice 4, `RemoteCallRunner` refuses `activity preview` and `widget preview`.
    - From slice 4, a remote call's preview writes nothing into the guest's home. It saves each picture as an `Attachment` record named `preview-image/<call>-<n>` (n from 1 to at most 12), create-only, under the call's mark judged after the render. The call's text answer names the records.
    - The phone knows a call is remote because `RemoteCallRunner` hands the tool a records destination in-process, as a task-local (`RemotePreview.current`) that only it sets and the tool service never does. There is no argument the guest's own `topo` could pass to ask for record writes.
    - Pins: `RemoteCallRunnerTests.previewIsRefused` (slices 2, 3), then `RemoteCallRunnerTests.previewWritesNoHomeFile` and `WidgetPreviewTests.argumentsCannotAskForRecords` (slice 4).
11. **The hub taking a picture that is not its call's.**
    - The hub fetches `preview-image/<call>-<n>` by ID. It takes a record only when the record's `name` is the call's id and `n`, and its `device` is the phone the call named.
    - It writes each with `MindAttachments.place`'s walk, then deletes the record by ID.
    - The hub lists `Attachment` records from its zone mirror (`records(ofType:)`, which needs no index, **(code)**), as #989's sweep does (`docs/plans/hub-reply-images.md`, Review Focus 7). An hour after a call, it deletes, one by ID at a time, only names beginning `preview-image/` that are over an hour old. That covers a call that "took the call and did not answer" **(code: `HubTools`)**. It never touches `attachment/<nonce>` or `reply-image/`. With #989, the mirror keeps no `Attachment` bytes.
    - Pin: `HubPreviewTests` over `InMemoryRecordDatabase`, with a turn's attachment beside the preview records (slice 4).

## 1. Scope

**Both activities and widget slots, as one feature.**

- They draw from the same node grammar through `WidgetNodeView` **(code)**, so the widget half costs a reader and the families, not a renderer.
- Controls (Control Center) are out. The system draws a control from a symbol and a title, so there is nothing of Topo's to preview **(code: `ControlDocument`)**.
- `topo activity update` is not previewed: the mind previews the whole document it would update to.

## 2. Sizes

The images cover every region or family the document fills, plus the fallback a region shows where it fills nothing (`ActivityRegionView.source`) **(code)**.

| Surface | Size, points | Drawable | Source |
|---|---|---|---|
| Lock screen activity | 408 wide on a 430-point screen and 371 on a 393-point one, its own height from 84 to 160 | yes | Apple's Live Activity specifications **(docs)** |
| Island expanded | as the lock screen's, bottom region only, as the extension declares | yes, shape approximate | region **(code)**, size **(docs)** |
| Island compact leading, trailing | each within 52.33 × 36.67 (a ceiling; 62.33 wide on a 430-pt phone), drawn as a pair either side of a black pill | yes, pill approximate | `ActivityRegionView.compactBound` **(code)** |
| Island minimal | within 45 × 36.67 | yes | `minimalBound` **(code)** |
| Watch small (Smart Stack) | 165 × 72.5 (41 mm), 184 × 80.5 (45 mm) | yes, approximate (below) | #971's `WatchRenderTests.sizes` **(code)** |
| `systemSmall`, `systemMedium`, `systemLarge` | 170², 364 × 170, 364 × 382 | yes; on a 393-point phone medium drawn at about 73% and large at about 64% | `WidgetSnapshotTests.families` **(code)** |
| `accessoryCircular`, `accessoryRectangular`, `accessoryInline` | 76², 172 × 76, 257 × 26 | yes, colour approximate | `WidgetSnapshotTests.families` **(code)** |
| Watch `accessoryRectangular`, `accessoryCircular`, `accessoryInline` | 171.5 × 73 and 193 × 82; 44.5² and 50²; a line, whose size Apple does not give; 41 and 45 mm in one picture | yes, approximate (below) | Apple's complication specifications **(docs)** |
| Watch `accessoryCorner` | — | **no**: its curved label is the watch face's, so the image says "not drawable here" | **(code: a watch-only family)** |

## 3. Reuse: the same code, so they cannot drift

**What is already callable from the app (code):**

- `ActivityRegionView`, `TrackerView`, `WidgetNodeView` and the documents are in `Apps/Shared`, which the `Topo` target compiles whole (`project.yml`). `ActivityRegionView`'s own comment says the app's host draws it.
- `SurfaceProvider.swift` is in the `Topo` target.
- `ImageRenderer` already draws these views in `ActivityDocumentTests`, `WidgetSnapshotTests` (gauges and bars against reference images) and #971's `WatchRenderTests`. That last one draws `.small` at its sizes, in the tint or dark grey, clipped at radius 22, forced dark, padded 6 on black.

**What must change:**

- **The activity's presentation moves to `Apps/Shared`.**
    - `TopoActivityWidget.Presentation` (the `activityFamily` switch, the lock screen's `.padding()`), the expanded island's padding and `tint(_:)` live in `Apps/Widgets/TopoActivity.swift`, which the app does not compile **(code)**.
    - They become `ActivityPresentation` in `Apps/Shared`.
    - The extension keeps only ActivityKit's own calls: `ActivityConfiguration`, `DynamicIsland`, `.activityBackgroundTint`, `.activitySystemActionForegroundColor`, `.keylineTint` and `.supplementalActivityFamilies`.
- **The widget's body moves to `Apps/Shared`.**
    - `SurfaceEntryView` is in `Apps/Widgets/TopoWidgets.swift`, extension only **(code)**. Its drawn body becomes a shared view, which the phone's `TopoSurface`, the watch's and `TopoMoment` (which sets `standsAlone`, **(code)**) all use.
    - The extension keeps `.widgetURL` and `.containerBackground`, whose colour comes from one shared function.
- **The watch's differences become context, not platform branches.**
    - On the watch, `topo` nodes draw as the mark, since the pixel engine is iOS only **(code: `docs/widgets.md`)**. That becomes a `WidgetContext` field the watch extension sets and the preview's watch images set.
    - The watch's controls are intent buttons under `#if os(watchOS)` **(code)**. The phone draws its own controls in their place, and the image says so.
- **A surface from a document, not the store.** `SurfaceProvider.surface(slot:family:at:store:)` reads the slot from the app group. Its middle becomes `surface(document:slot:family:at:images:failed:privateText:)`, which the provider and the preview both call. A previewed document's images are the slot's existing ones by name, where the slot has them; any other draws as the missing-image glyph **(code)**.
- **One preparation for start and preview, and one judging for set and preview** (Review Focus 1, 2).

## 4. What it cannot show faithfully, and how the picture says so

- **Appearance.** The phone's colours change with light and dark (`Theme.adaptive`, **(code)**).
    - Lock-screen and home-screen images are drawn in the phone's current appearance, and the caption names it.
    - The island and the watch are drawn dark, as they always are.
- **The system's chrome.** The preview draws the document's tint, or a dark grey for the system's material, as #971's test does **(code)**. `ImageRenderer` drawing no `containerBackground` or system material is **(guess)**, checked in slice 2.
- **The island's shape.** It is drawn as a black pill round the compact pair, and as a rounded rectangle round the expanded region, not the hardware cutout.
- **System margins.** A widget's content margins and where the lock screen places an activity are the system's. The shared presentation's own padding is exact; the system's around it is not.
- **Tint and vibrancy.** Lock-screen accessories and watch complications are drawn by the system in its rendering mode; the image draws full colour.
    - `ImageRenderer` does not apply `.saturation`, and it draws a `ProgressView` in system grey **(code: `ComposerRenderTests`, `DraftTests` comments)**.
    - `WidgetNodeView` draws bars as `Gauge`, which the snapshot suite renders **(code)**.
- **The watch.** The watch's own controls are drawn as the phone's, and the card's corners and background are approximated as #971 does.
- **Time.** A `timer` or `relative` text and a bar's caret are drawn as at the moment of the preview.

**How it says so:**

- Each image is captioned with:
    - the surface;
    - its size in points;
    - its appearance;
    - "approximate: <what>", where any of the above applies.
- The tool's text output repeats the captions and the reader's notes, so the mind can tell the person.

**What is checked how, in slice 2's Proof:**

- **By the suite:** the tiles, the canvas and the files.
- **On the simulator, in the guest of a simulator of its own** (`simulator-run.sh --guest-turn`, which carries the login the preview needs; never the shared signed-in simulator, which a run shuts down): that the preview draws there and the resident Claude Code's Read shows it each PNG **(guess)**.
- **In slice 4's measurement:** that a render made with the app in the background matches the foreground's (§5), since a hub's preview is where a render runs in a background wake.
- **On the device:** that the picture matches the live surface (the device box).

## 5. The surface

**In the chat:**

1. The person asks for an activity or a widget.
2. The mind writes the document and runs `topo activity preview tea '<json>'`, which prints one path per surface and the notes.
3. It opens the PNGs with Claude Code's Read to check its layout. This is a picture handed to the mind by path, as `topo screen look` does **(code: `docs/guest.md`)**.
4. It replies with the ones that matter, each as `![Lock screen](/home/topo/previews/…png)`, and a line saying what is approximate.
5. The person says "make the bar thicker"; the mind edits the document and previews again, under new names.
6. "Put it live" is the mind running `start` or `set` with the last document.

The preview is stateless: the mind holds the document, as it does for `set` today.

**Other devices:** a pad or a watch viewing the chat draws a phone guest's preview as "Not on this device", as for any guest image **(code)**. A hub's preview reaches them through #989's record.

**In a Thing:** Things (#936) do not exist yet. A preview is a file, which is what a Thing would show; a Thing that re-renders the document live is designed with Things.

**The guest:** `topo help activity` and `topo help widget` gain `preview` and the loop above. A widget's `run` can call `preview` like any tool (the owner's ruling of 2026-12-09: no forbidden list); it writes only into `previews/`.

**The hub:** once #989 lands, a picture in the mind's home reaches the phone's chat as a hub reply's image. What remains is how the hub gets the picture. There are two ways:

- **The phone draws it (recommended).**
    - **How it works:**
        - The hub's `topo activity preview` and `topo widget preview` are a remote call to the phone; `activity` and `widget` are already on `RemoteCallRunner.allowed` **(code)**.
        - The phone renders through the same `PreviewSheet` and saves each PNG as an `Attachment` record. That is the existing type and fields **(code: `docs/cloudkit.md`)**.
        - The call's text answer (at most 16,000 characters, `RemoteCall.textLimit`, **(code)**) carries the notes and the records' names.
        - The hub places the PNGs in the mind's home under `previews/` and prints the paths, as on the phone.
    - **For:** it is the same code on the same platform, so the sizes, fonts and symbols are the phone's, with nothing to keep in step. It needs no macOS port of `WidgetNodeView` (iOS and watchOS), `TrackerView` or `ActivityRegionView` (iOS only) **(code)**.
    - **Against:** the phone must answer. A remote call must be claimed within 45 s, and once claimed may run until 120 s past that **(code: `RemoteCalls`' `claimWithin` and `runBound`)**. The hub then says one of two things **(code: `HubTools`)**:
        - the phone never took the call;
        - it took the call and did not answer, "it may or may not have run". Records from such a call are left to the sweep (Review Focus 11).
    - **Unknown:** whether `ImageRenderer` draws in a background wake **(guess)**.
- **The Mac draws it.**
    - The views would be compiled for macOS and drawn there.
    - macOS's text styles are smaller than iOS's (body 13 against 17 points, **(guess, from memory)**), so every font the views name would need a table of iOS sizes on macOS.
    - SF Symbols, `Gauge`'s accessory styles and `Text`'s timer styles may draw differently too **(guess)**.
    - It is a second rendering path to keep in step with the first, which is the drift #987 asks to rule out.

**What the hub check measures** (on the hub release and the TestFlight build they share, since a development hub would need the owner's word; `scripts/hub-preview-measure.sh`):

- Over 20 previews from the hub while the phone lies locked, it records:
    - the time from the call to the paths printed, median and slowest;
    - how many were answered with a picture missing, empty or unreadable, which count as failed;
    - how many were never taken;
    - how many were taken and not answered.
- It checks that a background wake's render matches the foreground's byte for byte.
- If more than one in ten fail, or the median passes 30 s, the Mac render is filed as an issue for the owner, with those numbers, rather than slice 4 reworked.

## 6. Slices

Hours are an engineer's, excluding suite wall time.

1. **Shared presentation** (about 5 h).
    - The activity's presentation, the widget's body and the watch's context fields move to `Apps/Shared`.
    - `surface(document:…)`, `ActivityTool.prepare`, and the widget's shared judging.
    - The snapshot suites draw through the shared presentation.
    - No behaviour change. Review Focus 3. No device box.
    - Waits on #971 merging, since it moves the same code.
2. **`topo widget preview` on the phone, and the sheet it draws on** (built first, ahead of the activity's: the owner's need is a widget seen without leaving the app).
    - `PreviewSheet`: canvases, tiles, captions, appearance, made for any surface, so the activity's preview hands it its regions with nothing reworked.
    - The files and their removal, and help.
    - Every family the phone's extension declares that the document fills, and the slot's images. The watch's families are left for slice 3 (their sizes are still to be read from Apple's specifications).
    - Review Focus 2, 3 (`tilesAreThePresentation`), 4, 5, 6, 7, 8, 9 and 10, each for the widget.
    - Device boxes, on a development build with the hub switched off:
        - *ask Topo to preview a widget in the chat: the pictures appear in the chat, and nothing changes on the Home Screen or Lock Screen;*
        - *then ask Topo to set that widget live: the medium Home Screen widget looks like its picture in the chat, which names the widget family it shows;*
        - *the Lock Screen rectangular widget looks like its picture in the chat.*
    - It merges with slice 4's widget half, not before: a feature works on the phone and from the hub together (the owner, 2026-12-18: "This needs to work on the phone and from the Mac").
3. **`topo activity preview`, and the watch's widget families** (about 7 h).
    - Tiles for the activity's regions on slice 2's sheet, through `ActivityPresentation` and `ActivityTool.prepare`, and its files under slice 2's names.
    - The watch's widget families, drawn with `WidgetContext.topoAsMark`.
    - Review Focus 1, 3, 4, 5 and 10, each for the activity.
    - Device box: *the tea example and a tracker, previewed in the chat and then started: the lock screen, the island and the watch's Smart Stack look like the pictures, apart from what each picture says is approximate; and a widget's watch complication looks like its picture.*
    - Its hub half is slice 4's activity half, in the same PR or merged with it.
4. **The hub's half**, in two: the widget's (about 8 h, after #989's two slices, next after slice 2 and merged with it), and the activity's (with slice 3).
    - The phone's remote-call path to `Attachment` records.
    - The hub's `preview` forms placing them in the mind's home, and the sweep, which generalises #989's `ReplyPictures.sweep` to a prefix and a retention rather than writing a second.
    - The measurement above, as a box of the hub check issue, its script in the PR.
    - Review Focus 10, 11.
    - Device boxes, on a hub release and a TestFlight phone build, since a development-signed phone and a released hub share no records (`docs/testflight.md`). They are a check issue of their own, run after the merge on the one release and build that carries the other hub checks waiting on it, and the feature is reported done only when they pass:
        - *switch the hub on, so Topo answers from the Mac, and ask it in the phone's chat to preview the same widget: the pictures appear in the chat and look the same as the ones from slice 2's first box, and nothing changes on the Home Screen or Lock Screen;*
        - *leave the phone locked on a table for ten minutes while the engineer's script asks the hub for 20 previews: nothing to do but leave it.* The issue records the numbers.

**What is left once slices 2 and 4's widget half merge:** slice 3 with slice 4's activity half, and the hub check issue. The two answers in §7 are this plan's recommendations, not yet the owner's: slice 4 is built on the first and Things on the second, and either is revised by changing those slices alone.

**About 29 h in five PRs,** plus #989's 19 h before slice 4. With a Codex round each and three device rounds (about 3 h each), the two together come to about 55 h. The feature is reported done only when slice 4's two halves have merged and the hub check issue's boxes pass.

**What needs the owner's Apple step:** nothing.

- There is no new target, App ID, entitlement, record type or field.
- The `Attachment` type has to be in Production, which #989's slice 1 checks.

## 7. Questions for the owner

Widgets are settled in (the owner's ruling above).

1. **On the hub, should the phone draw the preview, or the Mac?** Recommendation: the phone.
    - It is the one renderer, so the hub's picture cannot drift from the phone's, and it costs no macOS port.
    - Its price is that the phone must take the call, which the hub check measures on the hub release and the TestFlight build.
    - If more than one preview in ten fails, the Mac render comes back to you with the numbers.
2. **In a Thing: wait for Things?** Recommendation: yes. The chat gets previews now. A preview is a file, which is what a Thing would show, and the Thing's own design (#936) decides whether it re-renders live.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof, split as §4 says:

- **The suite:** the tests named in *Review Focus*.
- **The simulator:** a signed-in run for the guest's Read of a picture and a render in the background.
- **The device:** the boxes in slices 2, 3 and 4.
