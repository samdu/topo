# Things

A Thing is something Topo made for the person that stays open beside the chat: a list, a tracker, a board, or a live page they want kept there. `Thing` (`Packages/TopoCore`) is the model, `Apps/Client/Things.swift` the desk, `ThingsBeside.swift` the layout, `ThingsView.swift` the shelf, `ThingPage.swift` the web view, `Apps/Topo/Tools/ThingTool.swift` the tool.

## Invariants

- A page of the memory's own reaches no network: its scheme serves that Thing's files alone, its policy names no other source, and the navigation delegate refuses every address but its own.
- A page writes one file, its own `data.json`, and never over text it had not read.
- Topo's own reads and writes of the folder are `Memory`'s on the phone, and on the hub `HubMemory`'s reads, through `VaultMirror`; a page is served from the snapshot `Memory` holds.
- `topo.save` is done only when the save is in the file.
- `thing` is not on `RemoteCallRunner.allowed`.
- The hub links to the vault and never syncs it: the phone's mirror keeps its baseline in that folder, and a second one there would take each one's changes for the other's deletions. Each record environment has a link of its own, since each has a phone, and a folder, of its own.

## What one is

A folder in the memory, `things/<slug>/`, so it syncs as the memory does and is there in airplane mode. `thing.json` holds `title`, `symbol` (an SF Symbol) and, for a live page, `url`. Without a `url` the page is `index.html`, with any text files beside it, one level deep: the mirror carries text only. `ThingsSkill` in TopoTools tells both minds how to make one.

**A page of its own** is at `topo-thing://<slug>/`, an origin no other Thing shares. `topo.load()`, `topo.save(value)` and the `topo:data` event are its whole bridge. Each save carries the text the page had read, since a newer one on its way to the page has not been seen, and one made from anything but what the Thing holds is refused. One that is taken is drawn from at once and written at once (`Memory.keep`), whatever a pass is waiting on; `topo.save` is done when it is in the file. A save the folder cannot take yet, one being moved or out of reach, waits for the pass that finds it can. If the file changed meanwhile, the file stands, the save is refused and the page is handed what stands. A page has seen a change when it has looked at the event's `detail`; one that does not is loaded again, once for the same text until it takes one in or a save of its own is kept. One refused again over the same text is handed what stands once a second.

Its content policy names no source but its own address. Two ways off a page are not the policy's to refuse: a connection made ahead of a request, which a rule list blocks (`ThingHost.wall`), and a peer connection, which Lockdown Mode has none of, in any frame. So these pages run in Lockdown Mode, without WebAssembly, WebGL, Web Audio or `FileReader`. A page is not opened until the rule list is on. A link off the page asks the person first.

**A live page** is an `https` address in a web view. Every live page shares one store that is not kept (`ThingSession`), so a sign-in on one lasts until Topo is closed or the login ends. The main frame stays on its host. An address that only sends on to another host says so in place of a blank page.

## Where it goes

Both fit where the screen's narrower side is 600 points or more: an open iPhone Duo and an iPad. They are side by side, the Things leading, or stacked with the Things above on an upright Duo, and meet at the crease (`reservedRegions(kind: .division)`, iOS 27.1). A launch there has both. Everywhere else, a closed Duo included, one is in front, a launch is the chat, and the button in each one's bar goes to the other; where both fit, that button gives the chat the whole screen and brings the Things back. On a screen narrower than `ThingsPlan.leastBar` the chat's bar has not the room for that button and a long notice, so the button is out of the bar while it holds a failure, a turn with others behind it or a line of over 40 characters, and stays beside a short one (`ChatNotices.Notice.isShort`). The composer's `+` has *Show Things* whatever the bar holds. The Thing last open is open again at the next launch (`ThingsDesk.open`), and one whose folder has gone says so, with the way back to the shelf; a sign-out forgets it. The two views stay in one tree through every fold and turn, which is why this is a `Layout` and not an `ArrangementView`: that shows its primary alone on a closed Duo on its side, with no way to choose the other.

## Both sides

The hub's mind makes Things as the phone's does, in the same folder: with more than one device the vault is in iCloud Drive, and the hub keeps no copy of it. The phone says which folder it is (`VaultPlace`, the record `memory/home`, whose `branch` is the device that said it), a second device whose memory is on itself leaves that standing, and `HubMemory` (`Packages/TopoMind`) links to it from the mind's working directory, as `memory` for a released hub and `memory-development` for a development-signed one. The link is made or moved as the hub starts, as the mind is asked a turn and at each `topo thing`, one ask of iCloud at a time. The hub syncs nothing and writes nothing in the vault's `.topo`, which is the phone's mirror's.

Where there is no folder to link to, `topo thing` says why and the mind tells the person: the vault is still on the phone, and is moved from the Memory screen; no phone has said where it is; its folder has not reached this Mac; macOS or its permissions keep the folder from this Mac, which is never read as an empty one; or something that is not the hub's link has its name, which is left as it is. A link the person made themselves to a folder outside iCloud Drive stands.

A move of the vault does not wait for the hub's mind, as it does for the phone's own, so what the mind writes in a turn running while the vault leaves an iCloud Drive folder can land in the folder it is leaving, or over a file of the same name in the new one, and nothing says so (#1205).

Claude Code judges a write by where a link leads and denies one that leads out of its directories, so wherever the hub makes, moves or takes away the link it puts the vault's folder in the `additionalDirectories` of the mind's `settings.json`, or takes it out (`MindHome.allow`). A running Claude Code reads the file in about a second, but misses one written in the moment it starts, so the hub writes it at every look, changed or not. Entries under iCloud Drive there are the hub's and the rest are left alone; a link of the person's own needs its folder added by them. The link is judged beside a turn and never waited for, so a turn begun just after a move can find the old folder. A folder that is a link, or has one above it up to and with iCloud Drive's own folder (`~/Library/Mobile Documents`), is let go of. A `CLAUDE.md`, and the skills and rules in a `.claude` folder, of the vault's own can load once the mind works there.

Where there is nothing to link to, a file of the hub's has the link's name and says why, since a mind that finds nothing there makes a folder of its own.

The hub's skills give the folder by its whole path, since Claude Code keeps a memory directory of its own and a mind told only of "the memory" writes there. iCloud Drive carries a change in its own time, so what the mind reads can be older than what the person has just ticked.

The hub's mind opens no Thing on the person's phone, since replacing what is on their screen is theirs to do: its `topo thing` has `list` alone, and it tells them the title. The Mac draws no Things, since Topo Hub is a menu-bar app with no chat for one to be beside.

A viewer holds no memory (`docs/memory.md`), so an iPad beside a primary phone shows no Things.
