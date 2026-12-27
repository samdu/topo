# Things

A Thing is something Topo made for the person that stays open beside the chat: a list, a tracker, a board, or a live page they want kept there. `Apps/Client/Things.swift` is the model and the desk, `ThingsBeside.swift` the layout, `ThingsView.swift` the shelf, `ThingPage.swift` the web view, `Apps/Topo/Tools/ThingTool.swift` the tool.

## Invariants

- A page of the memory's own reaches no network: its scheme serves that Thing's files alone, its policy names no other source, and the navigation delegate refuses every address but its own.
- A page writes one file, its own `data.json`, and never over text it had not read.
- The folder is read and written only by a pass of `Memory`'s, through `VaultMirror`; a page is served from the snapshot the pass left.
- `thing` is not on `RemoteCallRunner.allowed`.

## What one is

A folder in the memory, `things/<slug>/`, so it syncs as the memory does and is there in airplane mode. `thing.json` holds `title`, `symbol` (an SF Symbol) and, for a live page, `url`. Without a `url` the page is `index.html`, with any text files beside it, one level deep: the mirror carries text only. `ThingsSkill` in TopoTools tells the mind how to make one.

**A page of its own** is at `topo-thing://<slug>/`, an origin no other Thing shares. `topo.load()`, `topo.save(value)` and the `topo:data` event are its whole bridge. Each save carries the text the page had read, since a newer one on its way to the page has not been seen; one made from anything but what the Thing holds is refused. One that is kept is drawn from at once and written by the next pass, before that pass asks iCloud for anything; if the file changed meanwhile, the file stands. Either way the page is handed what stands. A link off the page asks the person first.

**A live page** is an `https` address in a web view. Every live page shares one store that is not kept (`ThingSession`), so a sign-in on one lasts until Topo is closed or the login ends. The main frame stays on its host.

## Where it goes

Both fit where the screen's narrower side is 600 points or more: an open iPhone Duo and an iPad. They are side by side, the Things leading, or stacked with the Things above on an upright Duo, and meet at the crease (`reservedRegions(kind: .division)`, iOS 27.1). A launch there has both. Everywhere else, a closed Duo included, one is in front, a launch is the chat, and the button in each one's bar goes to the other; where both fit, that button gives the chat the whole screen and brings the Things back. On a screen narrower than `ThingsPlan.leastBar` the chat's bar has not the room for that button and a long notice, so the button is out of the bar while it holds a failure, a turn with others behind it or a line of over 40 characters, and stays beside a short one (`ChatNotices.Notice.isShort`). The composer's `+` has *Show Things* whatever the bar holds. The Thing last open is open again at the next launch (`ThingsDesk.open`), and one whose folder has gone says so, with the way back to the shelf; a sign-out forgets it. The two views stay in one tree through every fold and turn, which is why this is a `Layout` and not an `ArrangementView`: that shows its primary alone on a closed Duo on its side, with no way to choose the other.

## Both sides

The phone half is built; the hub half is next (#1183). For the hub's mind to make Things, Topo Hub needs a copy of the memory, which it runs no mirror of yet, and a way to say which Thing to open on the phone. A viewer holds no memory (`docs/memory.md`), so an iPad beside a primary phone shows no Things until it has a read-only copy of them.
