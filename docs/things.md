# Things

A Thing is something Topo made for the person that stays open beside the chat: a list, a tracker, a board, or a live page they want kept there. `Apps/Client/Things.swift` is the model and the desk, `ThingsBeside.swift` the layout, `ThingsView.swift` the shelf, `ThingPage.swift` the web view, `Apps/Topo/Tools/ThingTool.swift` the tool.

## Invariants

- A page of the memory's own reaches no network: its scheme serves that Thing's files alone, its policy names no other source, and the navigation delegate refuses every address but its own.
- A page writes one file, its own `data.json`, and never over text it had not read.
- The folder is read and written only by `Memory`, through `VaultMirror`; a page is served from the snapshot it holds.
- `topo.save` is done only when the save is in the file.
- `thing` is not on `RemoteCallRunner.allowed`.

## What one is

A folder in the memory, `things/<slug>/`, so it syncs as the memory does and is there in airplane mode. `thing.json` holds `title`, `symbol` (an SF Symbol) and, for a live page, `url`. Without a `url` the page is `index.html`, with any text files beside it, one level deep: the mirror carries text only. `ThingsSkill` in TopoTools tells the mind how to make one.

**A page of its own** is at `topo-thing://<slug>/`, an origin no other Thing shares. `topo.load()`, `topo.save(value)` and the `topo:data` event are its whole bridge. Each save carries the text the page had read, since a newer one on its way to the page has not been seen, and one made from anything but what the Thing holds is refused. One that is taken is drawn from at once and written at once (`Memory.keep`), whatever a pass is waiting on; `topo.save` is done when it is in the file. A save the folder cannot take yet, one being moved or out of reach, waits for the pass that finds it can. If the file changed meanwhile, the file stands, the save is refused and the page is handed what stands. A page has seen a change when it has looked at the event's `detail`; one that does not is loaded again, once for the same text until it takes one in or a save of its own is kept. One refused again over the same text is handed what stands once a second.

Its content policy names no source but its own address. Two ways off a page are not the policy's to refuse: a connection made ahead of a request, which a rule list blocks (`ThingHost.wall`), and a peer connection, which Lockdown Mode has none of, in any frame. So these pages run in Lockdown Mode, without WebAssembly, WebGL, Web Audio or `FileReader`. A page is not opened until the rule list is on. A link off the page asks the person first.

**A live page** is an `https` address in a web view. Every live page shares one store that is not kept (`ThingSession`), so a sign-in on one lasts until Topo is closed or the login ends. The main frame stays on its host. An address that only sends on to another host says so in place of a blank page.

## Where it goes

Both fit where the screen's narrower side is 600 points or more: an open iPhone Duo and an iPad. They are side by side, the chat on the left unless Settings, *Chat sits*, has it on the right, or stacked with the Things above on an upright Duo, and meet at the crease (`reservedRegions(kind: .division)`, iOS 27.1), or at the middle. The line where they meet, with a handle at its middle (`ThingsDivider`, drawn from `look.things`) is dragged to give one the other's room, down to 320 points for either (`ThingsPlan.leastHalf`) where there are 640 to split, which a crease near one end does not go under; let go within 16 points of the crease it is on it, and two taps put it back. While a Duo is part folded (the region's `isActive`) the two meet at the crease and the line does not move, but for the room a chat being written in takes under a keyboard; opened again they are as they were. While the chat is being written in on an upright Duo it takes 320 points of what the keyboard leaves, over the crease, and the Things the rest; a Thing being written in has all down to the crease. The side and the chat's share, one for each way they are split, are this device's (`ThingsDesk`) and outlive a login. A launch there has both. Everywhere else, a closed Duo included, one is in front, a launch is the chat, and the button in each one's bar goes to the other; where both fit, that button gives the chat the whole screen and brings the Things back. On a screen narrower than `ThingsPlan.leastBar` the chat's bar has not the room for that button and a long notice, so the button is out of the bar while it holds a failure, a turn with others behind it or a line of over 40 characters, and stays beside a short one (`ChatNotices.Notice.isShort`). The composer's `+` has *Show Things* whatever the bar holds. Going to the Things where one is in front lowers the chat's keyboard (`chatIsShown`), since nothing there would, and keeps what was written. The Thing last open is open again at the next launch (`ThingsDesk.open`), and one whose folder has gone says so, with the way back to the shelf; a sign-out forgets it. The two views stay in one tree through every fold and turn, which is why this is a `Layout` and not an `ArrangementView`: that shows its primary alone on a closed Duo on its side, with no way to choose the other. With the Things between the chat and an open Duo's side strip, the Things' bar holds the chat's buttons too (`docs/chat.md`).

## Both sides

The phone half is built; the hub half is next (#1183). For the hub's mind to make Things, Topo Hub needs a copy of the memory, which it runs no mirror of yet, and a way to say which Thing to open on the phone. A viewer holds no memory (`docs/memory.md`), so an iPad beside a primary phone shows no Things until it has a read-only copy of them.
