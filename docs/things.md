# Things

A Thing is something Topo made for the person that stays open beside the chat: a list, a tracker, a board, or a live page they want kept there. `Thing` (`Packages/TopoCore`) is the model, `Apps/Client/Things.swift` the desk, `ThingsBeside.swift` the layout, `ThingsView.swift` the shelf, `ThingPage.swift` the web view, `Apps/Topo/Tools/ThingTool.swift` the tool.

## Invariants

- A page of the memory's own reaches no network: its scheme serves that Thing's files alone, its policy names no other source, and the navigation delegate refuses every address but its own.
- A page writes one file, its own `data.json`, and never over text it had not read.
- Topo's own reads and writes of the folder are `Memory`'s on the phone and `HubMemory`'s on the hub, through `VaultMirror`; a page is served from the snapshot `Memory` holds.
- A link where the hub's folder goes is never synced: what it leads to is another mirror's.
- `topo.save` is done only when the save is in the file.
- The hub's copy of the memory is a folder of its own for each record environment: one folder synced to both would take each one's notes for deletions of the other's.

## What one is

A folder in the memory, `things/<slug>/`, so it syncs as the memory does and is there in airplane mode. `thing.json` holds `title`, `symbol` (an SF Symbol) and, for a live page, `url`. Without a `url` the page is `index.html`, with any text files beside it, one level deep: the mirror carries text only. `ThingsSkill` in TopoTools tells both minds how to make one.

**A page of its own** is at `topo-thing://<slug>/`, an origin no other Thing shares. `topo.load()`, `topo.save(value)` and the `topo:data` event are its whole bridge. Each save carries the text the page had read, since a newer one on its way to the page has not been seen, and one made from anything but what the Thing holds is refused. One that is taken is drawn from at once and written at once (`Memory.keep`), whatever a pass is waiting on; `topo.save` is done when it is in the file. A save the folder cannot take yet, one being moved or out of reach, waits for the pass that finds it can. If the file changed meanwhile, the file stands, the save is refused and the page is handed what stands. A page has seen a change when it has looked at the event's `detail`; one that does not is loaded again, once for the same text until it takes one in or a save of its own is kept. One refused again over the same text is handed what stands once a second.

Its content policy names no source but its own address. Two ways off a page are not the policy's to refuse: a connection made ahead of a request, which a rule list blocks (`ThingHost.wall`), and a peer connection, which Lockdown Mode has none of, in any frame. So these pages run in Lockdown Mode, without WebAssembly, WebGL, Web Audio or `FileReader`. A page is not opened until the rule list is on. A link off the page asks the person first.

**A live page** is an `https` address in a web view. Every live page shares one store that is not kept (`ThingSession`), so a sign-in on one lasts until Topo is closed or the login ends. The main frame stays on its host. An address that only sends on to another host says so in place of a blank page.

## Where it goes

Both fit where the screen's narrower side is 600 points or more: an open iPhone Duo and an iPad. They are side by side, the Things leading, or stacked with the Things above on an upright Duo, and meet at the crease (`reservedRegions(kind: .division)`, iOS 27.1). A launch there has both. Everywhere else, a closed Duo included, one is in front, a launch is the chat, and the button in each one's bar goes to the other; where both fit, that button gives the chat the whole screen and brings the Things back. On a screen narrower than `ThingsPlan.leastBar` the chat's bar has not the room for that button and a long notice, so the button is out of the bar while it holds a failure, a turn with others behind it or a line of over 40 characters, and stays beside a short one (`ChatNotices.Notice.isShort`). The composer's `+` has *Show Things* whatever the bar holds. The Thing last open is open again at the next launch (`ThingsDesk.open`), and one whose folder has gone says so, with the way back to the shelf; a sign-out forgets it. The two views stay in one tree through every fold and turn, which is why this is a `Layout` and not an `ArrangementView`: that shows its primary alone on a closed Duo on its side, with no way to choose the other.

## Both sides

The hub's mind makes Things as the phone's does. `HubMemory` (`Packages/TopoMind`) keeps a copy of the memory in the mind's working directory, `memory` for a released hub and `memory-development` for a development-signed one, through the same `VaultMirror`: as the mind is asked a turn, which does not wait for it, after each reply, at a push of a note or a turn, once a minute, and at each `topo thing`, which does wait. The hub's skills give the folder by its whole path, since Claude Code keeps a memory directory of its own and a mind told only of "the memory" writes there. The mind runs `topo thing list` before it reads what the person has ticked. With the switch off only `topo thing` syncs, and the copy stays on the Mac. Where the phone keeps the vault in iCloud Drive, the hub works in that folder and syncs nothing: the phone says which folder it is (`VaultPlace`, the record `memory/home`), and at each sync the hub links the name to it once it has reached this Mac, follows it when it moves, and takes the link away when the memory is back on the phone. A name that already holds a real folder, or a link of the person's own that leads outside iCloud Drive, is left as it is. The phone's mirror is the only one over that folder, and the hub writes nothing in its `.topo`. When two devices change one `data.json` before either has the other's, the one that syncs last keeps the name and the other's text stands beside it as a conflict copy.

The hub's `topo thing show` syncs, then asks the phone's `topo thing` to open it (`RemoteCallRunner.allowed`). A push can run that with Topo in the background, and the reply then says it is not on the screen. Where the vault is in iCloud Drive the call carries `--arriving`, and the phone looks for the Thing for up to 15 s before it says it has not arrived. The Mac draws no Things, since Topo Hub is a menu-bar app with no chat for one to be beside.

A viewer holds no memory (`docs/memory.md`), so an iPad beside a primary phone shows no Things.
