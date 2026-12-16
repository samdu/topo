# A hub reply's picture in the phone's chat

This plan is for #989. A reply the hub's mind writes can carry an image as markdown, `![alt](path)`, as the guest's does, but the path is on the Mac. The phone's chat asks its own guest for every reply image path, so a hub reply draws its alternative text with "Not on this device". After this plan, the hub sends the picture beside the reply and the phone draws it.

**The proposal in one line:**

- Once the reply is in the log, the hub finds the reply's images with the phone's own rules. It reads each from beneath the mind's working directory and nowhere else, shrinks it to the size the chat draws, and saves it as an `Attachment` record (the type a phone's file already reaches the hub in), named for the reply's nonce and the image's source.
- The phone, drawing a reply a Mac wrote (its writer's `Device` record says `mac`), fetches that record by ID rather than asking its guest. Until it arrives it draws the alternative text with "On its way from the Mac".
- No new record type and no new field. The `Attachment` type has to be in the Production schema, which slice 1 reads; if it is not, deploying it is the owner's step.

Each claim is marked **(code)** where it was read from main at `ff64e0f8`, and **(guess)** where it is memory or reasoning not yet checked.

## Global Constraints

- **#989, the owner's word, 2026-12-15:** "Do 2 first, and then just do previews as one feature." The issue asks: "how the picture travels (prefer an existing CloudKit asset field over a new record field: say plainly whether a new field is needed, because a Production schema deploy is Sam's own step); size limits; cleanup; what a second device or the Mac app shows; what happens while the picture has not arrived yet; the hub's side of reading a file (safety: a path in a reply must not read arbitrary Mac files)."
- **`docs/chat.md`, a reply's image:**
    - "a regular file of at most 8 MB";
    - "A file that reads and decodes (ImageIO, no larger than 2048 pixels on its long side)";
    - "A web address (`http` or `https` with a host) is never fetched";
    - the reasons drawn under an image's alternative text: "Not on this device", "On the web, so not fetched", "Not a file or a web address".
- **`docs/hub.md`, *Attachments*, how the hub writes a file into the mind's home:** "walked by descriptor with no link followed, written under a hidden name and renamed into place only where nothing stands". The hub's read of a reply's image is held to the same walk.
- **`TurnAttachment`'s own reason for a record of its own (code):** "the turn's record is read by every device with every read of the log and rides in the lease's batch, which a file of up to 20 MB has no place in". The hub deletes a phone's attachment "once its reply is in the log, since the zone's feed carries every field to every device while it stands".
- **CLAUDE.md, *Where the risk lives*, the mind on the hub:** "a call's input or output or a thought's text ... anywhere but the hub's `ReplyCast` and the asking phone's `TurnWork` memory — a mark, a log line, the log ..."; and of attachments, "a file's name or path in a mark or log line".
- **CLAUDE.md, *Invariants*:** "CloudKit is truth, sockets are speed." The picture travels in a record and never only down the nudge's channel.
- **The repo is public:** no person, host or address in code, help or docs.

## Review Focus

Each entry is pinned to the test that catches it, in the slice named.

1. **The hub reading a Mac file outside the mind's home.** A source is taken only as a path beneath `MindHome.work` (absolute, or relative to it), opened by a descriptor walk from that directory with no link followed, and only as a regular file of at most 8 MB that ImageIO decodes. Anything else, `~`, `..` and a link anywhere along the path included, is not read. Pin: `ReplyPicturesTests.readsNothingOutsideTheHome`, with a link planted at the file and at a folder on the path, and paths in `~`, `/etc`, `..` and the config directory (slice 1).
2. **The phone and the hub disagreeing about which runs are images.** The hub uploads exactly the sources the phone will draw. The phone's image finder (`Markdown`'s image blocks, `Apps/Client`) is iOS-only today **(code: the hub compiles `Apps/Shared`, not `Apps/Client`)**. The part that finds a reply's image sources moves to `Apps/Shared` (`ReplyImageSources`), and both call it. Pin: `ReplyImageSourcesTests` over `MarkdownTests`' image fixtures, run in the client suite and the hub's (slice 1).
3. **A picture drawn against the wrong reply.** The record is `reply-image/<reply nonce>-<16 hex of SHA-256 of the source as written>`, and its `name` field holds the source as written. The phone takes a record only when its name is the source it is drawing, it holds one file, and that file is within the limit, as `TurnAttachment.fetch` does today **(code)**. Pin: `HubReplyImageTests.nameMustMatch` (slice 2).
4. **The reply held for its pictures.** The reply goes into the log first and the pictures after, so a slow upload never delays the words or the voice. Pin: `ReplyPicturesTests.replyLandsBeforeAnyUpload` over `HoldingDatabase.holdNextSave` (slice 1).
5. **A path or a picture in a log line.** A mark counts pictures sent, refused and failed, with no path, name or byte. Pin: a `ReplyPicturesTests` case reading the marks (slice 1).
6. **Records left behind, or someone else's deleted.** `Attachment` has no indexed field **(code: `docs/cloudkit.md`)**, so the hub cannot query for its records, and adding an index would be a Production deploy. Instead it keeps a ledger of its own in its Application Support folder: each name it saves, with the time, written before the save. The sweep deletes by ID only the names in that ledger once past retention (question 1). It runs at the hub's launch and after each pass that saved one, and keeps a name whose delete failed so it is tried again. Pin: `ReplyPicturesTests.sweepDeletesOnlyItsLedger`, with a turn's attachment and an unknown `reply-image/` record beside them and the clock handed in (slice 1).
7. **The wrong reader for a reply.** A reply whose turn a Mac wrote (its writer's `Device` record says `kind` `mac`, **(code: `Pairing.swift`)**) goes to the record. Any other reply reads this device's guest, as today. That includes a phone guest's reply seen on a pad, which keeps "Not on this device" rather than waiting on a record no hub will write. A writer whose `Device` record cannot be read is not taken for a Mac. Pin: `HubReplyImageTests.onlyAMacsRepliesFetch` (slice 2).
8. **The record namespace.** A reply's picture is named `reply-image/…`, never `attachment/…`. `AttachmentLine.isNonce` admits letters, digits and dashes **(code)**, so a name under `attachment/` could be a turn's attachment. Pin: `ReplyPicturesTests.neverNamesAnAttachment` (slice 1).

## How the picture travels

- **The record.** It uses the existing `Attachment` type, with fields `name` String, `file` List\<Asset>, `device` String and `at` Date/Time **(code: `docs/cloudkit.md`'s schema table, `TurnAttachment`)**. A reply's picture fills the same four fields: the source as written, one file, the hub's device, and the time. No new field and no new type.
- **The schema.** The table lists `Attachment` among the types each environment must hold, and released hubs on Production already fetch phones' attachments **(code: `docs/hub.md`)**, so it is very likely deployed **(guess)**. Slice 1 reads the Production schema with `cktool export-schema` (`docs/testflight.md`, *4*) before any code. If the type is missing, its deploy is the owner's one step, and the plan says so on the PR.
- **The name.** `reply-image/<nonce>-<hash>`. The reply's nonce is on its turn record **(code: `Turn.nonce`)**, and the hub chooses it before the append (`TurnRunner.replyNonce(for:)`, **(code: `docs/hub.md`)**). The hash keeps two images of one reply apart and makes a retry's save the same record. A save is create-only, as `TurnAttachment.save` is **(code)**, so a save that finds the record already there is taken as done.
- **What is sent.** The file is decoded with ImageIO and, when its long side is over 2048 pixels, shrunk to 2048 and encoded as PNG if it has alpha, otherwise JPEG at 0.85. A file that already fits is sent as it is. The result must be at most 8 MB, the chat's own read limit. A reply sends at most 8 pictures; one past the eighth is not sent and draws as not sent.
- **Order.** The reply is appended first. The pictures are then saved one at a time, within 60 s of the reply, by the hub's own task. A stop, a sleep or the switch going off cancels the task, and an unsent picture is drawn as not sent. The picture is never streamed down the nudge's channel: the record is the only route, so the phone draws it whether or not it is on the LAN.

## The phone

- **Which reader.** `ReplyImage`'s reader, `replyImages` in the environment **(code: `docs/chat.md`)**, is handed the turn's ref with the source. A reply whose writer's `Device` record says `kind` `mac` fetches `reply-image/<nonce>-<hash>` by ID through `AppRecords.database()`, bounded at 25 s as the guest read is. Every other reply reads the guest, as today (Review Focus 7). The bytes go through the same decode (ImageIO, at most 2048 pixels) and the same cache, which is ended at each end of the login.
- **Before it arrives.** The alternative text is drawn behind the quote's bar with the caption "On its way from the Mac". The row asks again each time it is made, and every 5 s while it is on screen, for up to 2 minutes from the reply's `at`. After that the caption is "Not sent from the Mac". A record that is gone (past its retention) reads as "No longer kept".
- **Reasons.** These three captions are added beside the three the chat already has. The phone cannot tell a picture the hub refused from one that never came, so both read "Not sent from the Mac". The mind's own instructions on the hub (`CLAUDE.md` in `MindHome.work`) say that only files under its working directory are sent.

## What other devices show

- **A second phone or a pad on the same Apple ID:** the picture, while the record stands. The fetch by ID does not care which phone asked. This is better than a guest's picture, which a second device draws as "Not on this device" **(code)**.
- **The watch, the television and Womble:** the alternative text, as for any reply image today. They have no reader **(code: `docs/chat.md`)**.
- **The Mac app:** the hub has no transcript **(guess, from `docs/hub.md`, which describes none)**, so there is nothing to draw.
- **A phone answering for itself:** unchanged.

## Size and cleanup

- **Per picture:** at most 8 MB after the shrink. In practice a 2048-pixel JPEG is a few hundred KB **(guess)**. At most 8 per reply.
- **The zone's feed.** The zone's feed "carries every field to every device while it stands" **(code: `TurnAttachment`'s comment)**, and no fetch here names its keys **(code: no `desiredKeys` in the source)**. So every device that reads the feed downloads each picture once while its record stands, up to 8 MB a picture and typically a few hundred KB. That cost is why the retention is short.
- **Retention:** 24 hours (question 1). The hub deletes each record once its retention has passed, sweeping at launch and after each pass that saved one. A delete that fails is tried again at the next sweep. The phone keeps no copy on disk: a row scrolled back after the retention reads "No longer kept".

## The hub reading a file

- **The rule.** Only a regular file beneath the mind's working directory (`MindHome.work`, `~/Library/Application Support/Topo Hub/home`, **(code)**) is read. The path must be absolute and within it, or relative to it. The read walks by descriptor from that directory, one component at a time, with no link followed (the walk `MindAttachments.place` already makes, **(code)**), and refuses anything that is not a regular file within 8 MB that ImageIO decodes.
- **What it is not.** The mind runs Claude Code with permissions bypassed as the Mac user **(code: CLAUDE.md)**, so it can copy any file it can read into its home and send that. The rule keeps the hub itself from reading a path a reply happens to name, whether from a prompt the mind was shown or from a typo. It does not limit what the mind can choose to show. That limit is the mind's reach, reviewed where `docs/hub.md` reviews it.

## Slices

Hours are an engineer's, excluding suite wall time.

1. **The hub's half** (about 9 h): `ReplyImageSources` moved to `Apps/Shared`; `ReplyPictures` in `TopoMind` (find, confined read, shrink, create-only save after the append, marks, the sweep); the hub's mind's `CLAUDE.md` line. Before any code: read the Production schema. Review Focus 1, 2, 4, 5, 6, 8.
2. **The phone's half** (about 6 h): the reader chosen by the turn's device, the fetch by ID, the three captions, the asking again. Review Focus 3, 7. Device box: *with the mind on the hub, ask it to draw a chart and show it. The picture appears in the phone's chat within a few seconds of the words, and on the pad too. Ask it to show `/etc/hosts` as an image, and the chat says "Not sent from the Mac".*

**About 15 h in two PRs;** with a Codex round each and one device round, about 22 h. They can be built in either order, but the device box needs both.

**What needs the owner's Apple step:** nothing, if `Attachment` is in Production (slice 1 checks). If it is not, a schema deploy, which adds no field anyone else is waiting for.

## Questions for the owner

1. **How long a reply's picture stays in iCloud?** Every device on the account downloads each picture once while it stands. Recommendation: 24 hours. A reply scrolled back after that shows "No longer kept".
2. **Only files under the mind's own folder, or anywhere in the Mac user's home?** Recommendation: the mind's folder. The mind can copy anything there it wants to show, so the narrow rule costs it one `cp` and keeps the hub from reading what a reply names by accident.
3. **Should a phone's own reply pictures reach the pad the same way?** Today the pad shows "Not on this device" for them. Recommendation: not in this item. It is the same record, written by the phone, and would make a small follow-up once this has been lived with.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof: the suites named in *Review Focus*, the schema read recorded in slice 1's PR, and the device box in slice 2.
