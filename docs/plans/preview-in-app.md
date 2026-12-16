# Previewing an activity or a widget before it goes live

This plan is for #987: Topo draws a Live Activity or a widget slot without starting or setting it, the person sees the picture in the chat, asks for changes, and Topo looks at the same picture to check its own layout. Nothing goes live until the mind runs `topo activity start` or `topo widget set` with the document it previewed.

**The proposal in one line:**

- `topo activity preview [SLOT] JSON` and `topo widget preview [SLOT] JSON` judge the document exactly as `start` and `set` do, draw every region or family it fills with the extension's own views through `ImageRenderer`, and write one labelled PNG into the guest's home, printing its path.
- The mind reads the PNG itself (Claude Code's Read shows it the image) and shows it to the person as a reply image, `![Preview](/home/topo/previews/…png)`, which the chat already draws from the guest (`GuestImages`, `docs/chat.md`).
- No new transcript mechanism, no new record, no Apple step.

Each claim below is marked **(code)** where it was read from main or from #971's branch, and **(guess)** where it is memory or reasoning not yet checked. #971's render test (`WatchRenderTests`, commit `63c8f21e`) is on its engineer's local branch and not yet pushed to the PR's head (`c186bd83`); it is read from there.

## Global Constraints

- **#987, the owner's word, 2026-12-15:** "I think we probably need to bake in a way to preview these in the app itself so that we don't have to push it live and see what it looks like. Also that, you know, Topo won't have to push it live. You can iterate on it in a thing or in the chat."
- **#987's questions:** widgets as well as activities; which sizes; reuse "the drawing code and the render test #971's engineer used (`ActivityRegionView` through `ImageRenderer` at the watch's Smart Stack sizes), so preview and live cannot drift apart"; what it cannot show faithfully; how the picture reaches the chat and the guest.
- **CLAUDE.md, *Where the risk lives*, the widget as a document:** "a value reaching `WidgetNodeView` unchecked — a number not finite or out of its range, a name not a case, a symbol the system lacks — or one bad field or node taking more than itself down with it". A preview is drawn from the same reading, so the same words hold of it.
- **The same section, a Live Activity's document:** "a start or an update sent without `ActivityPayload` judging the attributes and the state together", "a poll that follows a redirect, reads past its cap or outlives its deadline", and "a listing, a start, an update or an end acting under any login but the one its call carries (`ToolCall.context`)". A preview is held to these as a start is.
- **`docs/guest.md`, a file the app writes into the guest's home:** through `HomeFile`, "a descriptor walked down from the home one name at a time with no link followed, and the file written under a hidden name and given its own with a hard link, which is made only where nothing is" (as `topo screen look` and `topo photos` do).
- **`docs/chat.md`, a reply's image:** a guest path in `![alt](path)` is read through the guest, "a regular file of at most 8 MB", decoded "no larger than 2048 pixels on its long side".
- **`RemoteCallRunner.allowed`'s own comment:** a hub may not ask for `files`, `screen`, `open-url` or `photos`, "which need the person at the screen or write into the guest's home". The list names `activity` and `widget` **(code)**, so a `preview` subcommand would be reachable from the hub unless refused.
- **The repo is public:** no person, host or address in code, help or docs.

## Review Focus

Each entry is pinned to the test that catches it, in the slice named.

1. **Preview and live judging differently.** A document that previews must be the one `start` would send, and one `start` refuses must not preview. `start` and `preview` share one preparation (`ActivityTool.prepare`: read, poll, `ActivityPayload.fit`), and the picture is drawn from the fitted state, not the asked one. Pin: `ActivityPreviewTests.everyExamplePreviewsAsItStarts`, each of `ActivityTool.examples` and an over-budget document through both (slice 2).
2. **Preview and live drawing differently.** Every layout wrapper the extension puts round a region (the lock screen's `.padding()`, the expanded island's `.padding(.horizontal, 4)`) and the background colour move into `Apps/Shared`, and both call them. The extension keeps only the system's chrome calls (`.activityBackgroundTint`, `.keylineTint`, `.widgetURL`, `.containerBackground`), fed by the shared colour. Pin: `scripts/tests/widget-extension-layout-test.sh` fails if `Apps/Widgets/TopoActivity.swift` or `TopoWidgets.swift` puts a layout modifier (`padding`, `frame`, `clipShape`, `background`, `offset`) on a shared view (slice 1). That is the whole of the drift guarantee: the same views and the same wrappers, with the system's chrome outside them.
3. **A preview that does something.** A preview starts no activity, writes no slot, record or app-group file, makes no cue and runs no control. Pin: `ActivityPreviewTests.previewTouchesNothing` and `WidgetPreviewTests.previewTouchesNothing` over the fake host and `SurfaceStore` (slices 2, 3).
4. **A preview under an ended login.** Judged before and after the poll, as `start` is. Pin: `ActivityPreviewTests.endedLoginWritesNothing` (slice 2).
5. **The file.** Written only through `HomeFile` under `previews/`, a name of the tool's own making (UTC time and slot), never over an existing file; old previews swept by age. Pin: `PreviewFileTests` with a link planted at `previews` and at the name (slice 2).
6. **A preview asked for from the hub.** `RemoteCallRunner` refuses `activity preview` and `widget preview` (exit 2, "preview is the phone's own") before the tool runs, for the reason its comment gives `photos` and `screen`: it writes into the guest's home. Pin: `RemoteCallRunnerTests.previewIsRefused` (slice 2, and slice 3 for `widget`).
7. **A picture that reads as the real thing.** Every tile carries its region's name, its size in points and the word *approximate* where *What it cannot show* says so. Pin: `PreviewSheetTests.everyTileIsLabelled` reads the sheet's layout, not its pixels (slice 2).

## 1. Scope

**Both.** Activities first, widget slots second: they draw from the same node grammar through `WidgetNodeView` **(code)**, so the second costs the sheet layout and a reader, not a renderer. Controls (Control Center) are out: the system draws a control from a symbol and a title, so there is nothing of Topo's to preview **(code: `ControlDocument`)**.

## 2. Sizes

The sheet draws every region or family the document fills, plus the fallback a region would show where it fills nothing (`ActivityRegionView.source`) **(code)**.

| Surface | Size, points | Drawable | Source |
|---|---|---|---|
| Lock screen activity | 361 wide (393-pt phone), height its own up to 160 | yes | width and ceiling **(guess: HIG, from memory)** |
| Island expanded | 361 wide, bottom region only, as the extension declares | yes, shape approximate | region use **(code)**, size **(guess)** |
| Island compact leading, trailing | 52.33 × 36.67, drawn as a pair either side of a black pill | yes, pill approximate | `ActivityRegionView.compactBound` **(code)** |
| Island minimal | 45 × 36.67 | yes | `minimalBound` **(code)** |
| Watch small (Smart Stack) | 165 × 72.5 (41 mm), 184 × 80.5 (45 mm) | yes | #971's `WatchRenderTests.sizes` **(code)** |
| `systemSmall`, `systemMedium`, `systemLarge` | 158², 338 × 158, 338 × 354 | yes | **(guess: HIG, from memory)** |
| `accessoryCircular`, `accessoryRectangular`, `accessoryInline` | 72², 160 × 72, one line 160 wide | yes, colour approximate | **(guess)** |
| Watch `accessoryRectangular`, `accessoryCircular`, `accessoryInline` | per 41/45 mm | drawn with the phone's code, approximate | **(guess)** |
| Watch `accessoryCorner` | — | **no**: its curved label is the watch face's; the tile says "not drawable here" | **(code: watch-only family)** |

Slice 2 reads the guessed sizes from Apple's *Live Activities* and *Widgets* specifications (`apple-doc`) before any code, and the table in `docs/widgets.md` cites the page.

## 3. Reuse: the same code, so they cannot drift

**What is already callable from the app (code):**

- `ActivityRegionView`, `TrackerView`, `WidgetNodeView` and the documents are in `Apps/Shared`, which the `Topo` target compiles whole (`project.yml`). `ActivityRegionView`'s own comment says the app's host draws it, and `ActivityDocumentTests` already renders it through `ImageRenderer`.
- `SurfaceProvider.swift` is in the `Topo` target.
- The render path is #971's: `ImageRenderer(content: ActivityRegionView(region:slot:state:).frame(width:height:))`, scale 2, the tint or a dark grey behind it, clipped to the card.

**What must change:**

- **The activity's frame moves to `Apps/Shared`.** `TopoActivityWidget.Presentation`, the expanded island's padding and `tint(_:)` live in `Apps/Widgets/TopoActivity.swift`, which the app does not compile. They become `ActivityPresentation.region(_:state:stale:)` and `.background(_:)` in `Apps/Shared`; the extension keeps only ActivityKit's calls (`ActivityConfiguration`, `DynamicIsland`, `.activityBackgroundTint`, `.keylineTint`).
- **The widget's body moves to `Apps/Shared`.** `SurfaceEntryView`'s `.drawn` case is in `Apps/Widgets/TopoWidgets.swift`, extension only. Its body becomes a shared view; the extension keeps `.widgetURL` and `.containerBackground`, whose colour comes from one shared function the preview also calls.
- **A surface from a document, not the store.** `SurfaceProvider.surface(slot:family:at:store:)` reads the slot from the app group. Its middle becomes `surface(document:images:family:at:)`, which the provider and the preview both call. A previewed document's images are the slot's existing ones by name, where the slot has them; any other draws as the missing-image glyph `WidgetNodeView` already draws **(code)**.
- **One preparation for start and preview.** `ActivityTool.start` reads, polls and fits inline **(code)**; the read-poll-fit becomes `prepare`, which `start` and `preview` both call. `WidgetTool`'s reading is shared the same way.

## 4. What it cannot show faithfully, and how the picture says so

- **The system's chrome.** `ImageRenderer` draws no `containerBackground`, no `activityBackgroundTint` and no system material **(guess)**. The preview draws the document's tint, or a dark grey for the system's material, as #971's test does **(code)**.
- **The island's shape.** Drawn as a black pill round the compact pair and a rounded rectangle round the expanded region, not the hardware cutout.
- **System margins and the lock screen's layout.** A widget's content margins and where the lock screen places an activity are the system's; the tile uses Apple's published margin where there is one **(guess)**.
- **Tint and vibrancy.** Lock-screen accessories and watch complications are drawn by the system in its rendering mode (vibrant, accented); the tile draws full colour. `ImageRenderer` does not apply `.saturation` and draws a `ProgressView` in system grey **(code: `ComposerRenderTests`, `DraftTests` comments)**; `WidgetNodeView` draws bars as `Gauge` for that reason **(code)**, whose render is checked in slice 2 **(guess that it draws)**.
- **Off the screen.** A preview asked during a turn that continues behind the lock renders with Topo not in front; that `ImageRenderer` draws then is **(guess)**, checked in slice 2, and a render that draws nothing is a failure the mind reads ("preview drew nothing"), not an empty file.
- **Time.** A `timer` or `relative` text and a bar's caret are drawn as at the moment of the preview.
- **The watch's card.** The Smart Stack's corners and background are approximated as in #971 (radius 22, dark) **(code)**; the watch's own controls draw with the phone's code.

**How it says so:** each tile is captioned with the region or family, its size in points and, where any of the above applies, "approximate: <what>"; the sheet's footer says "Preview, drawn on the phone; not live". The tool's text output repeats the caveats and the reader's notes, so the mind can tell the person.

## 5. The surface

**In the chat:** the person asks for an activity or a widget; the mind writes the document, runs `topo activity preview tea '<json>'`, gets `previews/20261216T0307Z-tea.png` and the notes, opens the PNG with Claude Code's Read to check its layout (a picture handed to the mind by path, as `topo screen look` does: **(code: `docs/guest.md`)**; that Read shows the guest's Claude Code the image is **(guess)**, checked in slice 2), and replies with `![Preview of the tea activity](/home/topo/previews/20261216T0307Z-tea.png)` and a line saying what is approximate. The person says "make the bar thicker"; the mind edits the document and previews again. "Put it live" is the mind running `start` or `set` with the last document. The preview is stateless: the mind holds the document, as it does for `set` today.

**How Topo gets the picture back:** the path in the tool's output, read with Claude Code's own Read. No new channel. The sheet is at most 2048 pixels on its long side (the chat's decode limit) at scale 2 **(code: `docs/chat.md`)**.

**In a Thing:** Things (#936) do not exist yet. The preview is a file in the guest's home, which is what a Thing would show; a Thing that re-renders the document live is designed with Things, not here.

**The guest:** `topo help activity` and `topo help widget` gain `preview` and the loop above. Nothing else in the guest changes.

**The hub:** the hub compiles `Apps/Shared` but `WidgetNodeView`, `TrackerView` and `ActivityRegionView` are `#if os(iOS)` (and watchOS) **(code)**, and `RemoteCall`'s answer is text up to 16,000 characters **(code)**, so a phone render cannot come back by remote call without a new asset field and a production schema deploy. The Mac can run `ImageRenderer`, but macOS's text styles are smaller than iOS's (body 13 against 17 points) **(guess, from memory)**, so a Mac render of the same view draws text the wrong size unless the shared views map styles to iOS sizes on macOS. And a hub reply's image names a path on the Mac, which the phone's chat cannot read: it reads the phone's guest only **(code: `docs/chat.md`, "there is no guest: a second device")**. So a hub preview could serve the mind's own check, not the person's eyes. The phone cannot draw it for the hub either: `RemoteCallRunner` refuses `preview` (Review Focus 6), and a hub reply naming a phone's `previews/` path would be read through the phone's guest, which need not be running while a hub answers. Question 2.

## 6. Slices

Hours are an engineer's, excluding suite wall time.

1. **Shared presentation** (about 4 h). The activity frame and the widget body move to `Apps/Shared`; `surface(document:…)`; `ActivityTool.prepare`. No behaviour change: the existing render suites and #971's watch tests pass unchanged. Review Focus 2. No device box. Waits on #971 merging, since it moves the same code.
2. **`topo activity preview`** (about 8 h). `PreviewSheet` (sizes, tiles, captions, footer), the HomeFile write and sweep under `previews/`, help. Review Focus 1, 3, 4, 5, 6, 7. Device box: *the tea example and a tracker, previewed in the chat and then started: the lock screen, the island and the watch's Smart Stack look like the picture, apart from what the picture says is approximate.*
3. **`topo widget preview`** (about 5 h). Every family the document fills, the slot's images. Review Focus 3, 6. Device box: *a widget previewed in the chat and then set: a home-screen widget and a lock-screen rectangular one look like the picture, apart from what it says is approximate.*
4. **The hub's half** (about 10 h, if question 2 says build it): a 2 h spike first comparing a Mac render with the phone's at fixed sizes; then the views compiled for macOS with the text-style map, `topo activity preview` and `topo widget preview` on the hub writing into the mind's home. No device box: the hub's suite can compare the Mac's tiles with fixtures from the phone's.

**About 17 h for the phone (slices 1–3) in three PRs, 27 h with the hub;** with a Codex round each and two device rounds (about 3 h each), about 30 h and 42 h.

**What needs the owner's Apple step:** nothing. No new target, App ID, entitlement or record type.

## 7. Questions for the owner

1. **Widgets in the first cut, or activities only?** Recommendation: both, activities first (slices 2 then 3); the widget half is about 5 h on the same renderer.
2. **The hub's half: build the Mac render now, or leave it out until a hub reply's image can reach the phone's chat?** Recommendation: leave it out for now, with that reason written in `docs/widgets.md`, and open the hub-reply-image item separately; a Mac picture only the mind sees, with text sizes mapped by hand, is 10 h for the least-used half.
3. **In a Thing: wait for Things?** Recommendation: yes. The chat gets it now; the file a preview writes is what a Thing will show, and the Thing's own design (#936) decides whether it re-renders live.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof: the suites named in *Review Focus*, the renders looked at, and the device boxes in slices 2 and 3 comparing the picture with the live surface.
