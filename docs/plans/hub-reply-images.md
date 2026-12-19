# A hub reply's picture in the phone's chat

This plan is for #989. A reply the hub's mind writes can carry an image as markdown, `![alt](path)`, as the guest's does. But the path is on the Mac, and the phone's chat asks its own guest for every reply image, so a hub reply draws its alternative text with "Not on this device". After this plan, the hub sends the picture beside the reply and the phone draws it.

**The proposal in one line:**

1. **The hub reads.** Before it appends one of its own replies, the hub finds the reply's images with the phone's own rules (one finder in TopoCore). It reads each from beneath the mind's working directory and nowhere else, and shrinks it to the size the chat draws, all in memory.
2. **The hub saves.** After the append, it saves each picture as an `Attachment` record (the type a phone's file already reaches the hub in), named `reply-image/<reply nonce>-<hash of the source>`.
3. **The phone draws.** Drawing a reply whose writer is a Mac, the phone fetches that record by ID rather than asking its guest. Until it arrives, it draws the alternative text with "On its way from the Mac".
4. **No mirror copies.** The zone's mirror on every device stops keeping an `Attachment`'s bytes, so a standing picture is not held and rewritten everywhere.
5. **No new record type, field or zone.** `Attachment` has to be in the Production schema, which slice 1 reads. If it is not there, its deploy is the owner's step.

Each claim is marked **(code)** where it was read from main at `bd04b3b2` (`fetch` by ID going to the server, `records(ofType:)` needing no index, `letAttachmentsGo`, `mindRoot`, Womble's files and the hub's `mac` registration checked by this plan's engineer), and **(guess)** where it is memory or reasoning not yet checked.

## Global Constraints

**The owner's word on #989, 2026-12-15:**

- "Do 2 first, and then just do previews as one feature."
- The issue asks for:
    - "how the picture travels (prefer an existing CloudKit asset field over a new record field: say plainly whether a new field is needed, because a Production schema deploy is Sam's own step)";
    - "size limits; cleanup";
    - "what a second device or the Mac app shows";
    - "what happens while the picture has not arrived yet";
    - "the hub's side of reading a file (safety: a path in a reply must not read arbitrary Mac files)".

**`docs/chat.md`, a reply's image:**

- "a regular file of at most 8 MB";
- "A file that reads and decodes (ImageIO, no larger than 2048 pixels on its long side)";
- "A web address (`http` or `https` with a host) is never fetched";
- the reasons drawn under an image's alternative text: "Not on this device", "On the web, so not fetched", "Not a file or a web address".

**`TurnAttachment`'s reason for a record of its own (code):**

- "the turn's record is read by every device with every read of the log and rides in the lease's batch, which a file of up to 20 MB has no place in";
- the hub deletes a phone's attachment "once its reply is in the log, since the zone's feed carries every field to every device while it stands".

**CLAUDE.md, *Invariants*:**

- "CloudKit is truth, sockets are speed." The picture travels in a record and never only down the nudge's channel.
- "One container, `iCloud.zone.hexagon.topo`, private database, custom zone `Topo`. Every bundle reads and writes that one."

**CLAUDE.md, *Where the risk lives*:**

- **The mind on the hub:** "a call's input or output or a thought's text (a step, `StepContent`) anywhere but the hub's `ReplyCast` and the asking phone's `TurnWork` memory — a mark, a log line, the log, `MindLedger`, `hub-status.json`, the disk, CloudKit or the diagnostics". A reply's own picture, which the reply names, is none of these. A file the mind made while working is sent only when its reply names it.
- **The same entry:** "a write of the lease or the log sent after the switch goes off, the Mac's will-sleep has been handled, or a stop".
- **The share sheet, the attachment's file on the hub**, which the hub's read is held to: "a file read from the guest's home through a link ... a file written into the mind's home through a link, under a name that is a path or hidden ... or a file's name or path in a mark or log line".
- **The transcript log:** "append-only: one record per turn ... Anything that can overwrite, skip or duplicate a turn." The hub's deletes touch `reply-image/` names alone.
- **A reply's words:** "a word of a reply that is in the log and not on the screen". The alternative text is always drawn until the picture is.

**The repo is public:** no person, host or address in code, help or docs.

## Review Focus

Each entry is pinned to the test that catches it, in the slice named. "TopoCore's suite" and "TopoMind's suite" are `swift test` of those packages, which run on macOS (`docs/testing.md`).

1. **The hub reading a Mac file outside the mind's home.**
    - A source is taken only as a path beneath the configuration's working directory: `MindHome.work`, or the in-memory store's root on such a hub **(code: `HubModel.mindRoot`)**.
    - The path is absolute within that directory or relative to it, and percent-decoded once, as the phone decodes it.
    - It is opened by a new read walk modelled on `HomeFile`'s: `openat` from a descriptor of the directory, one component at a time, each with `O_NOFOLLOW`. The directory itself is opened with `O_NOFOLLOW | O_DIRECTORY`.
    - Only a regular file of at most 8 MB that ImageIO decodes is taken.
    - Pin: `ReplyPicturesTests.readsNothingOutsideTheHome` in TopoMind's suite (slice 1). Its refused cases:
        - a link at the file, at a folder on the path, and at the home itself;
        - `~`, `/etc`, `..`, a percent-encoded `..`, and the sibling `home2/`;
        - a FIFO, and a file over 8 MB.
    
    It also has positive cases: a nested PNG and a relative path.
2. **The hub and the phone disagreeing about which runs are images, or about a picture's record name.**
    - The finder and the name live in TopoCore (`ReplyImageSources.find(in:)`, `ReplyImageSources.recordID(nonce:source:)`). The source is the percent-decoded path the reader is handed **(code: `Markdown.swift`'s image sources)**.
    - `Markdown.blocks` takes its image sources from that finder, and the hub calls the same one.
    - Pins:
        - `ReplyImageSourcesTests` in TopoCore's suite, over `MarkdownTests`' image fixtures, a path with a space and a percent-escape included (slice 1);
        - `MarkdownTests.imagesAreTheFindersImages` in the client suite, which asserts that `Markdown.blocks`' images and record names equal the finder's for every fixture (slice 1).
3. **A picture drawn against the wrong reply.**
    - The phone takes a record only when its `name` field is the decoded source, it holds one file, and that file is within 8 MB, as `TurnAttachment.fetch` does today **(code)**.
    - The phone's store of fetched pictures is keyed by record ID, never by path. A miss is not kept, so asking again finds a picture that has since landed.
    - Pin: `HubReplyImageTests.nameMustMatch` and `.twoRepliesNamingOnePathDrawTheirOwn` (slice 2).
4. **The reply held, or the wrong bytes sent.**
    - The pictures are read and shrunk in memory at the end of `NativeBrain.answer`, before the runner appends, bounded at 5 s altogether **(code: `answer` returns the reply to the runner)**. They are held by the reply's nonce until the append is known. They are saved after the append, so a slow upload never delays the words or the voice, and a file rewritten after the reply cannot reach that reply's record.
    - Only the hub's own replies, `reply.ref.device` being this Mac, send anything. That includes a reply owed from an earlier pass and settled in a later one, which does not reach `replied` today **(code: `TurnRunner`'s settling of owed replies)**. Slice 1 gives that path the same hook, a change to `TopoTurn` if it must be.
    - A crash or a stop between the append and the save means the picture is not sent. That is accepted: the reply's words are whole, and the picture says "Not sent from the Mac".
    - Pins (slice 1):
        - `ReplyPicturesTests.replyLandsBeforeAnyUpload` over `HoldingDatabase.holdNextSave`;
        - `.bytesAreReadBeforeTheAppend`;
        - `.anotherDevicesReplySendsNothing`;
        - `.anOwedReplySendsItsPictures`.
5. **Uploads that outlive a stop.**
    - The upload task is held by `HubMind`, beside the pass, and is cancelled by a stop, the will-sleep and the switch going off, as a pass is.
    - The task is not retained today: `replied` runs in a bare `Task` **(code: `HubMind.swift`)**.
    - Pin: `ReplyPicturesTests.stopCancelsUploads`, a save held and the switch turned off (slice 1).
6. **A path or a picture in a log line.** A mark counts the pictures sent, refused and failed, with no path, name or byte. Pin: a `ReplyPicturesTests` case reading the marks (slice 1).
7. **Records left behind, or another record deleted.**
    - The hub lists `Attachment` records from its own zone mirror (`records(ofType:)`), which needs no index **(code: `RecordDatabase`, `CloudKitRecordDatabase`)**.
    - It deletes, one record per call as `NativeBrain.letAttachmentsGo` does **(code)**, only records that meet all three of these:
        - the name begins `reply-image/`;
        - `at` is past the retention;
        - it is any Mac's, so a retired Mac's pictures do not stand for ever. Two hubs deleting one record is harmless: a delete of a record already gone is not an error **(code: `CloudKitRecordDatabase`)**.
    - The sweep runs at launch and every hour while the hub runs, so the retention holds whether or not another picture is sent. Nothing it deletes is named from a file anyone else can write.
    - Pin: `ReplyPicturesTests.sweepDeletesOnlyItsOwnOldPictures` (slice 1). It plants a turn's attachment and a fresh `reply-image/` record beside old ones of this Mac's and another's, and hands in the clock and the hourly tick.
8. **A picture held and rewritten on every device.**
    - The zone mirror keeps every record of every type, in memory and in a file it rewrites whole after each read that changed anything **(code: `ZoneMirror`)**. On the hub that is about every 5 s (measured by this plan's review, read-only, from the hub's marks).
    - The mirror keeps an `Attachment`'s fields but not its `file`'s bytes. A fetch by ID, which goes to the server **(code: `CloudKitRecordDatabase.fetch`)**, is the only way to the bytes. That also takes `TurnAttachment`'s files out of every mirror.
    - Every store answers alike: a listing (`records(ofType:)`) never carries an `Attachment`'s bytes and a fetch by ID always does, on `InMemoryRecordDatabase`, the journal and CloudKit's mirror. The suites therefore pass only on the semantics the real store has.
    - Pins: `ZoneMirrorTests.attachmentBytesAreNotKept`, in memory and in the file, and a `RecordDatabaseContract` case over every store (slice 1).
9. **The wrong reader for a reply.**
    - A reply whose writer's `Device` record says `kind` `mac` **(code: `Pairing.swift`; the hub registers as `mac`, `HubModel`)** goes to the record.
    - A reply this device wrote reads its guest, as today.
    - A reply another phone or pad wrote draws "Not on this device" and reads nothing. That closes a path that today reads this device's guest for another device's path **(code)**.
    - A writer with no `Device` record is not a Mac. Phones may not register one (#371), while the hub registers itself as `mac` **(code: `HubModel`)**.
    - A writer whose record could not be read (iCloud did not answer) is asked again on the row's next appearance and on each 5 s tick for the 2-minute window. It is not taken for a Mac and not given to the guest, and after the window it draws "Not on this device".
    - Pin: `HubReplyImageTests.readerByWriter` (slice 2).

## How the picture travels

**The record:**

- It is the existing `Attachment` type, with fields `name` String, `file` List\<Asset>, `device` String and `at` Date/Time **(code: `docs/cloudkit.md`'s schema table, `TurnAttachment`)**.
- A reply's picture fills the same four fields: the decoded source, one file, the hub's device, and the time.
- There is no new field, type or zone.

**The schema:**

- The table lists `Attachment` among the types each environment must hold, and a released hub reads Production's records **(code: `docs/hub.md`)**. So it is very likely deployed **(guess)**.
- Slice 1 reads the Production schema with `cktool export-schema` (`docs/testflight.md`, *4*) before any code. If the type is missing, its deploy is the owner's one step.

**The name:** `reply-image/<reply nonce>-<16 hex of SHA-256 of the decoded source>` (Review Focus 2).

- The reply's nonce is derived from the log's heads, `answer/` and 64 hex digits **(code: `TurnRunner.replyNonce(for:)`)**, and is on the reply's turn record **(code: `Turn.nonce`)**.
- The hash keeps two images of one reply apart, and makes a retry's save land on the same record.
- A save is create-only, as `TurnAttachment.save` is **(code)**. A save that finds the record already there is taken as done.
- The `reply-image/` prefix keeps the name out of `attachment/`'s namespace.

**What is sent:**

- The file is decoded with ImageIO.
- When its long side is over 2048 pixels, it is shrunk to 2048 and encoded as PNG if it has alpha, or JPEG at 0.85 otherwise. A file that already fits is sent as it is.
- The result is at most 8 MB, the chat's own read limit.
- A reply sends at most 8 pictures. One past the eighth draws as not sent.

**Order:**

1. The pictures are read and shrunk before the append (Review Focus 4).
2. They are saved one at a time after it, by the task Review Focus 5 holds, within 60 s of the reply.
3. A picture not saved by then draws as not sent.
4. The picture is never streamed down the nudge's channel: the record is the only route, so the phone draws it whether or not it is on the LAN.

## The phone

**Which reader:** `ReplyImage`'s reader, `replyImages` in the environment **(code: `docs/chat.md`)**, is handed the turn's ref with the source, and chooses by the writer (Review Focus 9). For a Mac's reply, it fetches `reply-image/…` by ID through `AppRecords.database()`, bounded at 25 s as the guest read is. The bytes then go through the same decode: ImageIO, at most 2048 pixels.

**The store:** a store of its own (`HubReplyImages`), keyed by record ID, with only hits kept. It is emptied at each end of the login, registered with `LoginLife.onEnd`. `GuestImageStore`, which keys by path for 30 s, misses included **(code)**, is not used for these.

**Before it arrives:**

- The alternative text is drawn behind the quote's bar with the caption "On its way from the Mac".
- The row asks again each time it is made, and every 5 s while it is on screen, for 2 minutes from when this device first drew the reply. The clock is the phone's own, so the Mac's clock does not count.
- After that the caption is "Not sent from the Mac". A reply whose `at` is past the retention reads "No longer kept".

**Reasons:** these three captions join the three the chat already has. The phone cannot tell a picture the hub refused from one that never came, so both read "Not sent from the Mac". The hub's skill for its mind (written by `HubTools.install`, **(code)**) says that only files under its working directory are sent.

## What other devices show

- **A second phone or a pad on the same Apple ID:** the picture, while the record stands, since the fetch by ID does not care which device asked.
- **The watch and the television:** the alternative text, as for any reply image today. They have no reader **(code: `docs/chat.md`)**.
- **Womble and the hub's web surfaces:** they draw the reply's raw text, `![alt](path)` as written **(code: `Womble/Sources/UI/TurnCell.swift`, `Womble/Web/womble.js`)**. They are unchanged.
- **The Mac app itself:** it shows no transcript in its menu. It serves the log to the web surfaces above.
- **A phone answering for itself:** unchanged.

## Size and cleanup

**Per picture:** at most 8 MB after the shrink. A 2048-pixel JPEG is typically a few hundred KB **(guess)**. At most 8 pictures per reply.

**The feed:** the zone's feed "carries every field to every device while it stands" **(code)**, and nothing here names its keys **(code: no `desiredKeys` in the source)**. So each device that reads the feed downloads each picture once, over the network. Once Review Focus 8 lands, no device keeps those bytes in its mirror.

**Retention:**

- The recommended retention is 24 hours (question 1).
- The hub's sweep deletes every Mac's pictures once that has passed (Review Focus 7).
- The phone keeps no copy on disk, so a reply scrolled back after the retention reads "No longer kept".

## The hub reading a file

**The rule:** Review Focus 1. Only a regular file beneath the mind's working directory is read, by a descriptor walk with no link followed, within 8 MB, and only if ImageIO decodes it.

**What it is not:**

- The mind runs a native Claude Code as the Mac user **(code: `NativeBrain`)**, so it can copy any file it can read into its home and send that.
- The rule keeps the hub itself from reading a path a reply happens to name, whether that came from a prompt the mind was shown or from a typo.
- It does not limit what the mind can choose to show. That limit is the mind's reach, reviewed where `docs/hub.md` reviews it.

## Slices

Hours are an engineer's, excluding suite wall time.

1. **The hub's half** (about 12 h).
    - Before any code: read the Production schema.
    - `ReplyImageSources` in TopoCore, with `Markdown.blocks` taking its sources from it.
    - The mirror keeping no `Attachment` bytes.
    - `ReplyPictures` in TopoMind: the confined read before the append, the shrink, the held upload task, the create-only save, the marks, the hourly sweep.
    - The skill's line.
    - Docs: `docs/hub.md` (*The mind's reach* gains the picture as a fifth thing that carries past the Mac), `docs/cloudkit.md` (`reply-image/` beside `attachment/`), and CLAUDE.md's *Where the risk lives* for the read and the sweep.
    - Review Focus 1, 2, 4, 5, 6, 7, 8.
2. **The phone's half** (about 7 h).
    - The reader chosen by the writer, the fetch by ID, the store, the three captions, the asking again.
    - `docs/chat.md`.
    - Review Focus 3, 9.
    - Device box: *with the mind on the hub, ask it to draw a chart and show it. The picture appears in the phone's chat within a few seconds of the words, and on the pad too. Ask it to show `/etc/hosts` as an image, and the chat says "Not sent from the Mac".*

**About 19 h in two PRs.** With a Codex round each and one device round, that comes to about 26 h. The slices can be built in either order, but the device box needs both.

**What needs the owner's Apple step:** nothing, if `Attachment` is in Production, which slice 1 checks. If it is not, a schema deploy.

## Questions

These go to the owner through the PM, who asked for them.

1. **How long should a reply's picture stay in iCloud?** Each device on the account downloads each picture once while it stands. Recommendation: 24 hours. A reply scrolled back after that shows "No longer kept".
2. **Only files under the mind's own folder, or anywhere in the Mac user's home?** Recommendation: the mind's folder. The mind can copy anything it wants to show into it, so the narrow rule costs it one `cp`, and it keeps the hub from reading what a reply names by accident.
3. **Should the pictures stay in the `Topo` zone, with the mirror keeping no bytes (this plan), or move to a zone of their own?** A zone of its own would keep them off every device's feed altogether, but it changes CLAUDE.md's one-zone contract. Recommendation: stay in `Topo`. The mirror change is smaller, also helps `TurnAttachment`, and leaves only a one-off download per device per picture.

## Proof

This PR is a plan and changes no code. Each slice's PR carries its own Proof:

- **The suite:** TopoCore's and TopoMind's suites and the client suite, as *Review Focus* names them. The schema read is recorded in slice 1's PR.
- **The simulator:** none needed beyond the client suite. The phone's half is drawn from a stubbed database.
- **The device:** slice 2's box.
