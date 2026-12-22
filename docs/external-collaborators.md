# External collaborators

Topo is a public repository (`samdu/topo`, GPL-3.0) built by agent sessions under Sam's process (`docs/process.md`). Nobody outside writes to it today: samdu is its one collaborator, and no PR has come from a fork. This page is what is decided and what is open for the day someone outside files an issue, sends a PR or lends a Mac. Each section marks which is which; nothing here is built beyond what it names as existing.

## Issues and PRs from outside

**Decided.** The janitor never merges an outside author's PR without Sam's or the PM's approval. The PM (`topo-pm`) labels outside issues, orders them in the backlog and the work orders it drafts for Sam (`docs/sprints.md`), and lets a person claim one.

**What tells an outside PR apart today.** Nothing the janitor reads. Its list of open PRs (`scripts/janitor.py`, `open_prs`) asks GitHub for the number, title, draft state, head branch and commit, last update, body, base, labels, review decision and merge state, and no author or head repository; its decision (`decide_pr`) merges a ready PR into `main` that is green, contains main and has no unticked box, and leaves to an admin merge one that touches what validates it (`.github/`, `scripts/review-*`, `scripts/ci-select-*`). The one place it reads an author's standing is a device result on a build issue, which counts only from an `OWNER`, `MEMBER` or `COLLABORATOR` (`RESPONDENTS`). What keeps a fork's PR from merging is the pipeline around it, by side effect rather than by rule:

- `pr-validate.yaml` runs on `pull_request`, never `pull_request_target`, so a fork's run gets no secrets, and its `codex` job runs only when the head repository is this one, so a fork's PR gets no verdict and `review_gate` stays red.
- `test` reads the `local/*` statuses `scripts/validate-and-push.sh` posts after it pushes the commit to its branch here (`docs/testing.md`), and a fork's branch is not here.
- The repository asks for approval before any outside contributor's workflow run, and the `vm-linux` pool's controller (dotfiles `tools/vm-runner`) cancels a fork's run, whose jobs all run on `vm-linux`.

**What has to change.** A fork's PR cannot go green, so what merges is a house copy: once a person in the house has read the outside head, it is pushed to a house branch and opened as a PR of its own, where `validate-and-push.sh` and Codex run on it as on any PR. That copy's author is samdu and its head is in this repository, so `author` and `isCrossRepository` cannot tell it from the house's own; it carries a mark the janitor reads (a branch prefix, a label, or both, naming the outside PR it copies), and the janitor merges a PR so marked only over an approval from Sam or the PM that names the head it approved, since the copy can move after it. `pr-validate.yaml` accepts that a same-repo branch can carry instructions that steer the reviewer because such a branch already means an agent with push rights, so the copy is itself the decision to trust that head, and only the reader makes it.

**Open.** The copy's mark; the approval's form (a label, an approving review pinned to a commit, a line the janitor reads), given that every session here acts on GitHub as samdu (`docs/janitor.md`, step 1's merge), so GitHub's identity cannot tell Sam's approval from a session's, and the mark is only as strong as the rule that no session but the PM's writes it; who copies a head across and when; how a claim on an issue is marked and when it lapses; and whether an outside issue reaches the janitor's Sonnet triage as the house's do (`docs/janitor.md`), which already treats an issue's body as data from anyone.

## A contributor agreement

**Decided.** Every outside contribution comes under an agreement from its first commit.

**Why, from what the repo says.** Topo is distributed through the App Store, and GPL-3.0 §10 conflicts with the store's Usage Rules; the conflict is each copyright holder's to raise, so `docs/testflight.md` (*GPL-3.0 and the App Store*) judges it holder by holder. Topo's own code is in the bundle only because Sam is its one copyright holder, and `LICENSE` is the plain GPL-3.0 with no additional permission. The iSH fork is in it because its holders waive the conflict in `LICENSE.IOS`, quoted whole in `THIRD-PARTY`, and the rule there is that nothing under a copyleft licence held by somebody else ships in a bundle without that waiver. An outside contributor holds the copyright in what they wrote, so a merged contribution under the plain GPL-3.0 is GPL code held by somebody else, with no waiver: one contribution without an agreement makes every App Store build theirs to object to. A change to `patches/ish/` is a change to the fork, and the waiver that covers the fork's own contributors is `LICENSE.IOS`, which they publish beside their code; the repo records no such covenant from anyone who writes a patch here.

**Open.** The agreement's form: a covenant in `LICENSE.IOS`'s pattern that each contributor accepts, a grant that lets Sam distribute their code through the store, or something else; how a PR shows it was given (a sign-off line on every commit, a signed record kept outside the repo) and what checks it before review. No legal conclusion is drawn here; the form is Sam's, with advice he chooses.

## Contributed Macs

**Decided.** A contributed Mac runs throwaway macOS VMs as self-hosted runners, in the shape of the `vm-linux` pool: a fresh VM per job, a single-use just-in-time runner, the VM deleted afterwards, its network reaching the internet and nothing of the host's. What it gives is early feedback on an outside PR. The validation that decides a merge stays on the house Macs, and nothing that needs Sam's secrets (the Claude Code setup token a signed-in run uses, the Codex login, the signing and App Store Connect keys, the 1Password token) leaves the house.

**What it could run.** What needs no secret (`docs/testing.md`): `scripts`, which runs against fakes; `topo_unit` and `others`, which build unsigned; and `topo_ui`'s quiet part, against the in-memory store. Not `topo_ui`'s microphone part or `real_ear`, which need the audio lane of buddybox or of a house laptop prepared for it, and not a signed-in simulator run (`docs/simulator.md`). Its results are posted under contexts of their own that `test` does not read, so they can never stand in for the house's.

**Open.**

- A contributed Mac cannot run the pool's controller as it stands: the controller mints each job's runner config with a house GitHub token. The house would have to mint the configs and hand them over, or a scoped GitHub App would.
- Whether the suites' simulators run inside a macOS guest at all is untested here.
- The tension the decision leaves: merge-deciding validation on the house Macs means an outside author's code runs outside any VM, on buddybox as `buddy` in the GUI session with the login keychain and beside the signed-in simulator, and on a lent laptop in its person's own login session (`docs/testing.md`, *The PR check*). Until the house's own validation of an outside head runs in a VM too, a person in the house reads every outside head whole before any of it runs there, at every trust tier, and that read is the copy to a house branch above.

## The cost of an outside PR

Sam: "we'd need to run our own validation of 'external' PRs, our own tests, our own adversarial review pass, it could get quite costly in itself."

**Today's spend per PR.** From the 36 PRs merged 1 to 9 December 2026, read from GitHub (each PR's Codex verdict comments, `<!-- agent-review: codex -->`, and the `local/*` statuses on its commits, whose descriptions give each suite's minutes). A commit carried by more than one PR (19 of the 125 validated) is counted once: the means are the distinct commits' runs over the PRs, and a median gives each commit to the lowest-numbered PR carrying it:

| | Every PR (36) | The 14 with a `topo_unit`, `topo_ui` or `others` status |
|---|---|---|
| Codex verdicts | 2.25 mean, 2 median | 2.43 mean, 2 median |
| Commits validated | 3.5 mean | 4.7 mean |
| Suite minutes on the Macs | 102 mean, 26 median | 224 mean (about 3.7 hours), 194 median |

One validation of a product change is about 50 to 57 suite-minutes split across buddybox and a lent Mac (`topo_unit` 14, `topo_ui` 20 to 25, `others` 17 to 18, on #858's and #885's merged heads). A red run on a head not yet pushed posts no status (`scripts/validate-and-push.sh`), so the minutes are a floor; a red run on a head already pushed posts its failures, and those are counted. Codex's verdicts come out of a weekly allowance (`docs/process.md`, *Why this shape*), and the suites stay off hosted runners because a macOS runner bills at ten times a Linux one (`docs/testing.md`).

The engineer's session, from the Claude Code transcripts of five engineers this sprint on buddybox (the main session's transcript and its sub-agents', each assistant message counted once by its message id, summing its usage's `output_tokens` and `cache_read_input_tokens`): 137k to 435k output tokens and 20M to 80M cache-read tokens a PR (#886 the least, #885 the most, its figure including the TestFlight build its session cut after the merge; #858, #878 and #877 between), on Opus with Haiku for buildbot. No dollar figure is given: the sessions run on a subscription, and what they spend is a share of its allowance, which nothing in the repo records per PR.

**An outside PR, estimated.** The author does the engineering, so the engineer's session is not the house's cost. What the house adds, each an estimate:

- A steward session that reads the head whole before anything runs (*Contributed Macs*), runs the one adversarial pass Sam names, copies the head across and relays the verdicts: estimated at a third to a half of an engineer's tokens, since it reads and judges but does not build.
- Validation at the heads it copies, not at every push: one to three full runs, about one to three hours of Mac time, against today's 3.7 for a product PR.
- Codex at today's rate, two to three verdicts, from the same weekly allowance as the house's own PRs.
- An approval from Sam or the PM, which is attention rather than tokens.

So an outside PR is estimated to cost the house about what a house PR costs in Codex and less in Mac time and engineering, with a fixed overhead of reading and approval that does not shrink with the size of the change.

**Open: what makes it cheaper.** Proposals, none decided:

- **Trust tiers that grow with a record.** A first PR gets the whole treatment; an author with several merged PRs and none reverted gets a steward without the adversarial pass and validation at the final head alone. The read before anything runs on a house Mac stays at every tier, and so does Sam's or the PM's approval to merge.
- **Contributed Macs take the iteration.** The author's pushes run on their own Mac or the contributed pool, and the house validates only the heads the author marks final.
- **The smallest lane that covers the change.** A PR in `docs/` selects no suite, and most of `scripts/` selects the `scripts` suite alone, usually 6 to 11 minutes in the statuses (`SUITE_RULES` in `pr-validate.yaml`, read by `scripts/ci-select-suites.sh`).
- **An issue first.** A PR that answers a claimed issue with an agreed approach spends fewer Codex rounds than one that arrives unannounced; a PR that answers no issue can be closed unread.
