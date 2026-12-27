# Things

A Thing is something Topo made for the person that stays open beside the chat: a list, a tracker, a board, or a live page they want kept there. `Apps/Client/Things.swift` is the model and the desk, `ThingsBeside.swift` the layout, `ThingsView.swift` the shelf, `ThingPage.swift` the web view, `Apps/Topo/Tools/ThingTool.swift` the tool.

## Invariants

- A page of the memory's own reaches no network: its scheme serves that Thing's files alone, its policy names no other source, and the navigation delegate refuses every address but its own.
- A page writes one file, its own `data.json`, and never over text it had not read.
- The folder is read and written only by a pass of `Memory`'s, through `VaultMirror`; a page is served from the snapshot the pass left.
- The hub's copy of the memory is a folder of its own for each record environment: one folder synced to both would take each one's notes for deletions of the other's.

## What one is

A folder in the memory, `things/<slug>/`, so it syncs as the memory does and is there in airplane mode. `thing.json` holds `title`, `symbol` (an SF Symbol) and, for a live page, `url`. Without a `url` the page is `index.html`, with any text files beside it, one level deep: the mirror carries text only. `ThingsSkill` in TopoTools tells both minds how to make one.

**A page of its own** is at `topo-thing://<slug>/`, an origin no other Thing shares. `topo.load()`, `topo.save(value)` and the `topo:data` event are its whole bridge. A save is drawn from at once and written by the next pass, before that pass asks iCloud for anything; if the file changed meanwhile, the file stands and the page is handed it. A link off the page asks the person first.

**A live page** is an `https` address in a web view with a store that is not kept, so a sign-in on it lasts until Topo is closed. The main frame stays on its host.

## Where it goes

Both fit where the screen's narrower side is 600 points or more: an open iPhone Duo and an iPad. They are side by side, the Things leading, or stacked with the Things above on an upright Duo, and meet at the crease (`reservedRegions(kind: .division)`, iOS 27.1). A launch there has both. Everywhere else, a closed Duo included, one is in front, a launch is the chat, and the button in each one's bar goes to the other; where both fit, that button gives the chat the whole screen and brings the Things back. The two views stay in one tree through every fold and turn, which is why this is a `Layout` and not an `ArrangementView`: that shows its primary alone on a closed Duo on its side, with no way to choose the other.

## Both sides

The hub's mind makes Things as the phone's does. `HubMemory` (`Packages/TopoMind`) keeps a copy of the memory in the mind's working directory, `memory` for a released hub and `memory-development` for a development-signed one, through the same `VaultMirror`: at a push of a note or a turn, once a minute while the switch is on, and at each `topo thing`. Where the person has put a link at that name, to a vault of their own that their phone mirrors, the hub reads it there and syncs nothing. The hub's `topo thing show` syncs, then asks the phone's `topo thing` to open it (`RemoteCallRunner.allowed`). The Mac draws no Things, since Topo Hub is a menu-bar app with no chat for one to be beside.

A viewer holds no memory (`docs/memory.md`), so an iPad beside a primary phone shows no Things.
