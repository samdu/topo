# Things

A Thing is something Topo made for the person that stays open beside the chat: a list, a tracker, a board, or a live page they want kept there. `Apps/Client/Things.swift` is the model and the desk, `ThingsBeside.swift` the layout, `ThingsView.swift` the shelf, `ThingPage.swift` the web view, `ThingDetails.swift` its details, `Apps/Topo/Tools/ThingTool.swift` the tool.

## Invariants

- A page of the memory's own loads nothing from elsewhere: its scheme serves that Thing's files alone, its policy names no other source, and the navigation delegate refuses every address but its own. What it asks through `topo.fetch` the app sends, to the addresses `thing.json` names and no other.
- A key goes to the address the person gave it for, for the Thing they gave it to, and is never in the memory, in a page or in a tool's answer.
- A page writes one file, its own `data.json`, and never over text it had not read.
- An agent's transcript is kept without the credentials the app can tell in it (`ThingAgent.withoutSecrets`), is never sent to the store, and a page is not handed one.
- The folder is read and written only by `Memory`, through `VaultMirror`; a page is served from the snapshot it holds.
- `topo.save` is done only when the save is in the file.
- `thing` is not on `RemoteCallRunner.allowed`.

## What one is

A folder in the memory, `things/<slug>/`, so it syncs as the memory does and is there in airplane mode. `thing.json` holds `title`, `symbol` (an SF Symbol) and, for a live page, `url`. Without a `url` the page is `index.html`, with any text files beside it, one level deep: the mirror carries text only. `ThingsSkill` in TopoTools tells the mind how to make one.

`AGENTS.md` is its brief: what it is for, what was decided and how its data is laid out. Every Thing is to have one, and one without is shown all the same; `topo thing` says it is missing. Changing it does not load the page again.

The skill has Topo hand the work on a Thing to one agent, in the background, so the conversation stays free. Topo chooses whether that is a fork of itself or a new agent, and its model and effort. What the agent reports goes to Topo and not to the chat.

**Transcripts.** `agents/` in a Thing's folder holds the two files Claude Code keeps of each agent that worked on it, by their own names. An agent is a Thing's by the description it was started with, `things/<slug>: <what for>`, which the skill asks for (`ThingAgent`); one started without it is not kept. `Memory` copies them out of the guest's home (`ThingAgents`) at most once a minute, once the agent is done or its transcript has lain still for a minute, which is how one cut off with its process is kept. `VaultMirror` leaves `agents/` out of the store both ways, since transcripts run to many megabytes; a move of the memory's folder carries it.

A transcript has every command and what it printed, and the memory can be in iCloud Drive, so what is kept has each credential of a known form hidden (`GuestResident.redacted`) and what `topo secret` and `topo github token` answered left out. A password with no form of its own that a command printed some other way is kept. The transcript in the guest's home, which is in no backup and not in Files, is whole.

**Its details** (`ThingDetails`), from the info button on its page, are the brief, what it connects to and its agents, newest first. An agent opens to its transcript read as a conversation (`AgentConversation`): what Topo asked, what the agent said, and its tool calls folded into the chat's work rows. What Claude Code writes there for itself is left out.

`topo thing resume` puts an agent back in the folder of the session the guest is in, where `SendMessage` finds it by its id. A fork's transcript begins with a reference to the conversation it came from and not with its words, so it remembers that conversation only on a device that still has its transcript; the brief is what carries the rest. Seen with Claude Code 2.1.358 on Linux. The layout is not one Claude Code documents.

**A page of its own** is at `topo-thing://<slug>/`, an origin no other Thing shares. `topo.load()`, `topo.save(value)`, the `topo:data` event and `topo.fetch` are its whole bridge. Each save carries the text the page had read, since a newer one on its way to the page has not been seen, and one made from anything but what the Thing holds is refused. One that is taken is drawn from at once and written at once (`Memory.keep`), whatever a pass is waiting on; `topo.save` is done when it is in the file. A save the folder cannot take yet, one being moved or out of reach, waits for the pass that finds it can. If the file changed meanwhile, the file stands, the save is refused and the page is handed what stands. A page has seen a change when it has looked at the event's `detail`; one that does not is loaded again, once for the same text until it takes one in or a save of its own is kept. One refused again over the same text is handed what stands once a second.

Its content policy names no source but its own address, and a rule list blocks a connection made ahead of a request, which the policy does not refuse (`ThingHost.wall`); a page is not opened until the list is on. A peer connection (WebRTC) is the one way off a page that neither covers. It is left open: a page holds only its own Thing's files and what it has fetched, and what closes it, Lockdown Mode, takes WebGL, WebAssembly, Web Audio and `FileReader` with it. A link off the page asks the person first.

**What it connects to** is `connects` in `thing.json`, a list of `https` hosts with what each is for (`ThingReach`), read again at each request. The list is the guard, and nobody is asked about it: a page cannot write `thing.json`, so a script that comes in with an answer or in a saved value can ask nowhere but where the Thing already goes, and a question about a host name would be answered without being read. The Thing's details show the list (`ThingConnections`). What the list does not guard against is a mind misled into naming an address, which could reach it without a Thing; the skill tells it not to.

`topo.fetch` posts the request to the app, which sends it (`ThingFetch`): no cookies, at most 5 MB each way, eight at once, no answer kept. A redirect comes back as a request of its own against the same list, so nothing follows one off it. An address may take a key, whose name and header `thing.json` gives. The first request for one asks the person (`ThingKeySheet`), saying the address from the request itself; one they do not give is not asked for again until the page is loaded again. `ThingKeys` holds each under the Thing's folder name and the exact address, in iCloud Keychain, so a `thing.json` that names another address has no key there and the person is asked. Each is an item of its own, so two devices giving keys at once lose neither. A synced key stays at a sign-out, as a connection's token does, and is there for the next login on the same Apple Account; one on this device alone goes. A key outlives a Thing whose folder is deleted, and a new Thing of the same name asking the same address has it.

**A live page** is an `https` address in a web view. Every live page shares one store that is not kept (`ThingSession`), so a sign-in on one lasts until Topo is closed or the login ends. The main frame stays on its host. An address that only sends on to another host says so in place of a blank page.

## Where it goes

Both fit where the screen's narrower side is 600 points or more: an open iPhone Duo and an iPad. They are side by side, the Things leading, or stacked with the Things above on an upright Duo, and meet at the crease (`reservedRegions(kind: .division)`, iOS 27.1). A launch there has both. Everywhere else, a closed Duo included, one is in front, a launch is the chat, and the button in each one's bar goes to the other; where both fit, that button gives the chat the whole screen and brings the Things back. On a screen narrower than `ThingsPlan.leastBar` the chat's bar has not the room for that button and a long notice, so the button is out of the bar while it holds a failure, a turn with others behind it or a line of over 40 characters, and stays beside a short one (`ChatNotices.Notice.isShort`). The composer's `+` has *Show Things* whatever the bar holds. The Thing last open is open again at the next launch (`ThingsDesk.open`), and one whose folder has gone says so, with the way back to the shelf; a sign-out forgets it. The two views stay in one tree through every fold and turn, which is why this is a `Layout` and not an `ArrangementView`: that shows its primary alone on a closed Duo on its side, with no way to choose the other.

## Both sides

The phone half is built; the hub half is next (#1183). For the hub's mind to make Things, Topo Hub needs a copy of the memory, which it runs no mirror of yet, and a way to say which Thing to open on the phone. A viewer holds no memory (`docs/memory.md`), so an iPad beside a primary phone shows no Things until it has a read-only copy of them.
