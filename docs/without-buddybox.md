# Without buddybox

What waits for buddybox, and what goes on without it, when it is busy or away. Validation's part is in `docs/testing.md` (`scripts/validate-host.sh here off`, the lent laptops). This page is everything else buddybox does for Topo. Nothing here moves a key, a certificate, a profile or an Apple account to another Mac: where a step needs one that only buddybox holds, it waits for buddybox.

| What | Why it is buddybox's | Without buddybox |
|---|---|---|
| The janitor (`docs/janitor.md`) | It is buddybox's fifteen-minute job, and the only thing that merges. | Nothing merges, revalidates, sweeps or reports. A ready, green PR waits; the first pass back takes it. Running the janitor on a laptop would mean a scheduled job in a person's session, and its publish and release steps would still need buddybox's signing (below). |
| The install page: main's build (janitor step 3) and `publish-topo.sh --dev <PR>` (`docs/install.md`) | It dev-signs with the Apple Development identity in buddybox's login keychain, from a GUI-session shell, and copies onto the `ota` pod with `kubectl`. | Waits. A laptop would need the profiles the build signs with, and fetching them there is provisioning, which is the repo owner's call. The page keeps serving the last build, and the first pass back publishes main. |
| TestFlight (`scripts/archive-upload.sh`, `docs/testflight.md`) | Its archive signs with `-allowProvisioningUpdates` and the App Store Connect key, which makes Distribution signing assets on the Mac that archives. | Waits. The key is in the vault, but running it on a laptop makes signing assets there, which is the repo owner's call. |
| The hub's release (janitor step 3, `scripts/hub-release.sh --publish`) | The Developer ID identity's private key is in `topo-release.keychain-db` on buddybox alone; the vault holds that keychain's password, not the key. The "Topo Hub Developer ID" profile is installed there too. | Waits, and nothing about it moves. The janitor releases from origin/main on its first pass back, so one release covers every hub merge made meanwhile. |
| A push to a device (`docs/install.md`) | The phones and the watch are paired with buddybox. | The install page and TestFlight serve a phone without buddybox; the watch takes its app from the phone. |
| The queue pane (`zone.hexagon.topo-queue`) | It reads buddybox's validation cache. | It shows buddybox's line alone. A run started on another Mac is in that Mac's own line, seen in its log. |
| Codex transcript archiving (`codex-upload`) | It decrypts the review's `codex-rollout` artifact with a key on buddybox alone. | Waits. The artifact is kept 14 days, so an absence shorter than that loses nothing: the backlog is archived on return. |
| The signed-in simulator | The one iCloud-signed-in simulator is on buddybox, for signed-in and `--talk` runs. | Waits. The PR check does not use it. Signing a simulator in takes a person and an Apple ID. |
| The PR check's Linux jobs (`vm-linux`) | — | Go on: the pool's VMs run on both laptops as well as buddybox (`docs/testing.md`). |

## Starting a validation from a laptop

A run started on a laptop validates that laptop's own tree, keeps its line and logs in that laptop's cache, and posts statuses with the `gh` sign-in already there; it pushes nothing (`--no-push`). A real push comes from a checkout whose own credentials push. The run needs somewhere to send its suites: the other laptop, which takes the first laptop's ssh key, or the laptop itself, which skips the lend's `--check`. Today neither is so: flat-boi does not take thicc-boi's key, and thicc-boi does not run its own suites, so a validation is started from buddybox.
