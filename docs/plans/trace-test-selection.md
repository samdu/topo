# Trace-based test selection

`scripts/ci-select-suites.sh` chooses which suites a commit runs from the paths it changes. This plan makes that choice read what a change does rather than which file it touches, and adds a second, finer choice: the test classes inside `topo_unit` and `topo_ui`, picked by the source files each class executed when it last ran (its trace). Every validation selects, a ready PR's and the janitor's included. Every suite runs whole, on the full lane, once per sprint: at the main commit the sprint's TestFlight build is cut from, and the cut waits for it.

**What it would save, in one line:** the four weeks to 2026-12-10 held 254 validations that ran `topo_unit` and `topo_ui`, about 135 hours of buddybox slot. Better project and package rules take 22 of them off the iOS suites, about 12 hours, with no traces at all. Selection could act on 172 more; what it saves there depends on the share of each run it skips, which is unmeasured for the app bundles, and gives 17–48 hours. Less the cut's whole runs and the cost of recording, the net is about 19–56 hours per four weeks, or 14–42%.

Every figure names its source. "The sample" is the 98 PRs merged from 2026-11-13 to 2026-12-10 (`gh pr list --state merged`), each replayed through today's `SUITE_RULES` with `ci-select-suites.sh`. A validation is a `local/topo_unit` status on any of a PR's commits that is neither pending nor described as carried (`gh api …/commits/<sha>/statuses`); the PRs hold 254 of them, and as many `local/topo_ui`. A suite's minutes are the medians of those statuses' descriptions: `topo_unit` 13 (11–17 from the 10th to the 90th percentile, 249 statuses), `topo_ui` 19 (18–20, 248), `others` 11 (10–16, 253). So a run's iOS suites take about 32 minutes of slot.

## Global Constraints

- Sam, 2026-12-10: "It seems to me that we shouldn't rerun everything just because project.yml was changed. That's just bad tracing. Likewise, we shouldn't do the backstop every time a PR is ready. We should do the backstop before we cut a build. And likewise, we should devise some tests for TopoMind so that we can test it in isolation."
- Sam, 2026-12-10: "Let's not do the backstop nightly. Let's do it at the conclusion of the sprint […] when they're all in, we cut a build to go to a testing audience. Lately, just directly to the public test flight. That's when we should run all the tests, when we cut that build at the end of the sprint."
- `scripts/ci-select-suites.sh`: "It fails toward running, never toward skipping: no changed paths at all selects every suite, since an empty list is as likely a diff that could not be read as a change that touches nothing." Every classifier and fallback below runs more when it cannot read what it was given.
- `docs/testing.md`: "**Every test case passes: none is skipped and none is an expected failure.**" A class selection leaves out is not run at all (`-only-testing`); it is never marked skipped.
- `docs/testing.md`: "**`topo_unit` runs on a one-thread cooperative pool.**" Recording keeps that environment.
- `docs/testing.md`: "A commit runs only the suites its paths need, chosen the same way in both places." The new classifiers run inside `ci-select-suites.sh`, so the workflow's `select` and `validate-and-push.sh` still agree.
- CLAUDE.md: "A PR that changes `.github/`, `scripts/review-*` or `scripts/ci-select-*` validates itself, so the janitor never merges it: it needs an admin merge pinned to its reviewed head." Phases R, 1 and 2 each change `SUITE_RULES` or `scripts/ci-select-*`, so each needs one.

## Review Focus

Each entry is pinned to the test in the implementing PR that would catch it.

1. **A selected green cuts a build.** The cut reads `local/cut` alone, which only `validate-and-push.sh --cut` posts, after every product suite ran whole on the full lane at that commit. Pin: `archive-upload-test.sh`, where `--upload` refuses a commit with green `local/topo_unit`, `local/topo_ui` and `local/others` and no `local/cut`, and one whose `local/cut` is on another commit; `validate-and-push-test.sh`, where `--cut` passes no class list, takes no carry and posts `local/cut` only when all three passed.
2. **A project or manifest change reads as narrower than it is.** A setting of an iOS target, a project-wide option, a package an iOS target reaches, a dump that fails or a manifest that does not parse must all run the three. Pin: `ci-select-suites-test.sh`, one fixture pair per case in *Phase R*, and a `xcodegen` or `swift` that exits non-zero.
3. **A changed Swift file no trace sees selects too little.** A changed file in no trace (declarations only, code only the launch runs) runs the suite whole; a new file selects as *How a push selects* says, and runs whole when it is the change's only product file. Pin: `ci-select-tests-test.sh`.
4. **A stale or short trace is used.** A trace records the Xcode build, the simulator runtime and the hashes of `project.yml`'s dump and `Package.resolved`; a mismatch runs whole. A class that failed, skipped or was cut off keeps its old trace. Pin: `ci-select-tests-test.sh`, one case per field; `mac-suite-test.sh`, a fake bundle with one failed class.
5. **A red at the cut has no suspects.** Each run writes what it selected and why before it posts a status, and the record outlives the logs' ten-commit window. Pin: `validate-and-push-test.sh`, the record present before the status and kept past log pruning; `cut-suspects-test.sh`, a failing class and three merged PRs of which one skipped it.
6. **A PR is blamed for main's red.** A selected class that fails is run once more at the merge base; when it fails there too, the status says so. Pin: `validate-and-push-test.sh`, a fake class red at both commits.
7. **Shadow skips something, or the lane's own deselection is undone.** Pin: `mac-suite-test.sh`, shadow's xcodebuild line carrying no class list; the list intersected with what the lane runs (`REAL_TURN_TEST`, `MIC_CLASS`).

## Real or ours

Every constraint the gate works under, and whether changing it is open.

| Constraint | Real or ours | What changing it saves |
|---|---|---|
| A ready head runs every suite whole | Ours (the plan's own backstop) | Moved to the cut: selection reaches every ready head's run and the janitor's revalidation, which were whole by rule |
| `project.yml` and `Topo.xcodeproj/*` run all three suites | Ours (`SUITE_RULES`) | 22 runs off the iOS suites, and 58 more brought within selection's reach (*Phase R*) |
| `Packages/* all` sends TopoMind to the iOS suites | Ours (#907) | 5 runs (#831) |
| Validation builds from a generated project | Real: `mac-suite.sh` runs `xcodegen generate` before every suite and reports its difference from the committed project without gating on it | Nothing; it is why the committed `project.pbxproj` can select nothing |
| Coverage is gathered per test run, not per test | Real (Apple, "Determining how much code your tests cover"; SwiftPM's `--enable-code-coverage` likewise) | Nothing; the attribution to a class is Topo's (*How a trace is recorded*) |
| A UI test drives a separate app process | Real (XCUITest) | Nothing; it is why `topo_ui`'s selection is coarse |
| A status lives on a commit, and `test` reads the head's | Real (GitHub) | Nothing; contexts are ours |
| One suite on buddybox at a time | Ours (`TOPO_VALIDATE_SLOTS`), set by real memory: the house's voice assistant shares buddybox | Wall time only; selection is what cuts slot time |
| thicc-boi refuses `topo_unit` while its session is locked | Ours: `TopoTests` asks for complete file protection, which FileVault withholds from a locked session (`refusal-thicc-boi`, the same reason in every refusal in the kept logs) | Wall time: with the laptop unlocked the iOS suites can run side by side, about 19 minutes where they take 32 in sequence. Not slot time |
| `topo_unit` on a one-thread pool | Ours, on purpose (it catches starvation) | Kept |
| `MicrophonePressTests` in every `topo_ui` | Ours: `real_ear` stands on it on the full lane | On the fast lane it could select like any class: up to 2.5 minutes a run. Not in this plan |
| A script the suites run (`mac-suite.sh`, the audio lane) runs all three | Ours, and kept: the suites are its only proof | 27 sample runs; a rule per function of `mac-suite.sh` could narrow it later |
| Logs keep the ten newest commits | Ours | Nothing here; the selection record has a store of its own (*How a push selects*) |
| Changes to `.github/` and the selectors need an admin merge | Ours (CLAUDE.md) | A click of Sam's per phase; kept, since these PRs change the gate that would judge them |

## Phase R: the suites, read by what changed

These rules need no traces and go first, in one PR.

- **`Topo.xcodeproj/project.pbxproj` and `Topo.xcodeproj/xcshareddata/xcschemes/*` select no suite.** Validation generates the project from `project.yml` before every suite (`mac-suite.sh`, "Generate Xcode projects"), so the committed copy is never what a suite builds. Adding a Swift file changes the pbxproj and not `project.yml`, whose sources are directories; the file itself is in the diff and selects by its own rule. `Package.resolved` under the project is an input and keeps a rule of its own, below.
- **`project.yml` is compared as XcodeGen reads it.** `xcodegen dump --type parsed-json` at the pinned 2.46.0, for both sides of the diff, so a comment changes nothing. Equal dumps select nothing. A difference confined to targets and schemes the Topo scheme does not build or test, and to packages only those targets name, selects `others`. The Topo scheme's targets, with their dependencies, are read from the same dump rather than listed in the script, so a new target lands on the right side by itself. Any other difference — a setting of an iOS target, a project-wide option, a source path the iOS targets gain or lose — selects all three. A dump that fails runs all three.
- **The sign-in scheme is built by `others`.** No suite compiles `TopoSimulatorSignInTests` today, though `Tests/* all` sends `Tests/SimulatorSignIn` to all three. `others` gains a `build-for-testing` of that scheme, and `Tests/SimulatorSignIn/* others` routes it there.
- **A `Package.swift` is compared as SwiftPM reads it.** `swift package dump-package` on both sides. Equal dumps select nothing; a package no iOS target reaches selects `others` (with #907's `Packages/TopoMind/* others`, TopoMind and TopoLink); otherwise all three.
- **`Package.resolved` is compared by pin.** Without `originHash`, as `mac-suite.sh` already compares it. A changed pin of a package `project.yml` names only for targets outside the Topo scheme selects `others`; any other pin, a transitive one included, selects all three.
- **`pr-validate.yaml` is compared by job.** A difference confined to the lists in `SUITE_RULES` and `VOICE_PATHS`, whose tests are in `scripts`, and to the review jobs, selects `scripts`. Anything else in the file selects all three.
- An entitlements file or `Info.plist` follows its directory's rule: the hub's are already `others`; the app's run all three.

**What it saves, from the sample.** The 24 PRs whose diff touched the project, a manifest, a plist or entitlements had 124 validations (the old plan counted 105 for 18 PRs from #754 to #900; the same replay finds 104 there). Read hunk by hunk:

| What the change was | PRs | Runs | Under Phase R |
|---|---|---|---|
| pbxproj alone, beside Swift (#680, #721, #735, #777, #805, #807, #824, #829) | 8 | 46 | Selectable: the Swift decides |
| Comments only, in `project.yml` or a `Package.swift` (#789, #813) | 2 | 12 | Selectable |
| Targets outside the Topo scheme: the sign-in scheme (#759, #771), the hub (#826, #830, #834, #837) | 6 | 32 | #759, #771 and #830, 17 runs, leave the iOS suites. #826 and #837 keep them for their Swift; #834 for `mac-suite.sh` |
| A setting, dependency or build phase the app is built with (#738, #741, #751, #779, #790, #855, #858, #885) | 8 | 34 | All three, as now |

Phase R by itself takes 22 runs off `topo_unit` and `topo_ui` (the 17 above, and #831's 5 under #907): 22 × 32 minutes, about 12 hours per four weeks.

## How a trace is recorded

**What a trace is.** One file per test class, named `Target/Class` as `-only-testing` takes it, listing the repository paths of every Swift file with an executed line while that class ran, beside the tree it was recorded at. Files only: a change is a path.

**What the platform gives.** `xcodebuild -enableCodeCoverage YES` and `xccov` report a test action per target, file and function; nothing attributes coverage to a test, so the attribution to a class is Topo's.

**`topo_unit`.** Three XCTest bundles (TopoTests, TopoUserlandTests, TopoUserlandBrakeTests). A test observer (`XCTestObservation`) in each resets LLVM's profile counters at `testSuiteWillStart` for a class (`__llvm_profile_reset_counters`) and writes them to the class's own file at `testSuiteDidFinish` (`__llvm_profile_set_filename`, `__llvm_profile_write_file`). What the host's launch runs before the first class is written once, as `launch`. Test sources are instrumented like product sources, so a shared helper (`Packages/TopoUserland/Tests/Support/Scripted.swift`) is in the trace of every class that calls it. Whether each instrumented image (`Topo`, `Topo.debug.dylib`, the embedded frameworks) needs its own reset and write is phase 0's first question. Profiles and copies of the images they came from are exported in the slot after the suite (`llvm-profdata merge`, `llvm-cov export -summary-only`), since `llvm-cov` against a rebuilt binary drops files with only a warning.

**`topo_ui`.** In a recording run `TopoLaunch` sets `LLVM_PROFILE_FILE` to the class's directory with `%p%c`: one file per launch, kept current by continuous mode. A class's trace is every launch's profile merged, with its own test file. Whether continuous mode survives XCUITest's terminate is phase 0's second question; if it does not, `topo_ui` selects nothing.

**Every run records what it ran.** Each class's trace is replaced whenever the class passes, on a whole run or a selected one, so a trace is as fresh as the last run of its class. A trace is kept per class with its own tree rather than as a set from one run. Recording on every run means the validation build is always the instrumented one, so there is no second DerivedData to keep warm. If phase 0 finds coverage costs `topo_unit` or `topo_ui` more than 5% of its test time, that suite records on one run in ten instead, into a DerivedData of its own (`build/coverage`), and phase 0 times that build too. Traces live in `~/Library/Caches/topo-validate/traces/<suite>/<Target>/<Class>/`, written under a temporary name and renamed when whole, each with a `trace.json` naming its commit, tree, Xcode build, simulator runtime and the hashes of `project.yml`'s dump and `Package.resolved`. Recording is on buddybox and on a lent Mac alike, with the traces copied back with the logs.

**What recording costs, measured where it is cheap.** On the packages, as a proxy: `swift test` with coverage ran TopoMind's 183 tests in 46.4 s against 47.0 s without, and TopoCore's in 2.8 s against 3.0 s; the instrumented build after a plain one took 6.0 s and 7.6 s, and 1.4–1.5 s after one file changed (buildbot run `bb-scratch-test-20261210T233608Z-QJZwam`, one run each, an idle Mac). TopoMind's tests are dominated by waits, so this says little about `topo_unit`'s CPU-bound classes (`MascotGeometryTests`, 126 s); phase 0 measures those.

## How a push selects

Selection runs on every validation: a draft's, a ready PR's, and the janitor's revalidation (`--no-push`). `--whole`, `--suites`, `--lane` and `--cut` run whole. After Phase R's rules have chosen the suites, `scripts/ci-select-tests.sh` returns, per suite, `whole` or a list of classes with a one-line reason.

1. **Staleness.** A trace whose `trace.json` differs from the commit in Xcode, runtime, `project.yml`'s dump or `Package.resolved` is not a trace. More than a quarter of a suite's classes with none runs it whole.
2. **The diff, per class.** For each class, the paths changed between its trace's tree and the commit (`git diff --no-renames --name-only`), grouped by tree so each distinct tree is diffed once. A tree no longer in the checkout is no trace.
3. **Always-run paths.** A changed path Phase R sends to this suite that is not Swift runs it whole, except where a rule below names the classes: `THIRD-PARTY` selects `AcknowledgementsTests`; a fixture under `Tests/` or a package's `Tests/` selects the classes whose test files name it by file name, and runs whole when none does.
4. **Untraced Swift.** A changed Swift file that exists in a trace's tree and is in no trace runs the suite whole, and so does a file in `launch`. A new Swift file is in no trace by definition. A new test file selects its own classes. A new product file selects the classes whose traces include the other files the change touches, and, for each `extension` it declares, the classes whose traces include the file declaring the extended type; a new product file with no other changed product file beside it runs the suite whole.
5. **Otherwise** it selects every class whose trace includes a path changed since that trace's tree, every class in a changed test file, every class the lane runs with no trace, and the always-run classes, then intersects the list with what the lane runs. For `topo_ui`'s quiet part, `MIC_CLASS` is taken out and the list replaces `-only-testing:TopoUITests`.
6. A list longer than half the suite's classes runs it whole.

**The always-run classes.** `topo_unit`: `SileroLoadTests`; `SmartTurnRealTests` on the full lane; `AcknowledgementsTests`. `topo_ui`: `MicrophonePressTests` (`MIC_CLASS`, 147 s) and `QuietLaneTests`. Each has one line of reason in the script; a class that reads a file outside the build at run time joins in the PR that adds it.

**What a selected run posts.** `local/topo_unit` and `local/topo_ui`, as now, and `test` reads them as now: a selected green is a green. The description says which it was (`selected 41 of 192 classes` or `whole`). The carry is unchanged and carries either. `ci-require-tests.sh` gains a `selected` mode: every chosen class ran and passed, the always-run classes by name.

**A selected red that is main's.** A chosen class that fails is run once more alone at the merge base with origin/main, in the same slot. When it fails there too, the status says `fails on main too` with the class, and the run's log names it: the PR is still red, and the PM, the arbiter of a red that is not the PR's, rules.

**The record.** Before any status is posted, the run writes `~/Library/Caches/topo-validate/selections/<sha>.json`: the suites, per suite whole or the classes chosen, the reasons, and the trees each class was compared from. Records are kept 120 days, past the logs' ten-commit window, because the cut reads them weeks later.

## The cut

**What runs.** `scripts/validate-and-push.sh --cut` validates origin/main's head: it checks the commit out in a validation checkout, runs `topo_unit`, `topo_ui` with the audio lane, and `others` whole on the full lane, records traces, pushes nothing, and posts `local/cut` on that main commit: `success` only when every suite passed and `local/real_ear` with them. It refuses any commit but origin/main's head, and takes no carry. It is the one validation of main; `validate-and-push.sh` still refuses main otherwise.

**What enforces it.** `scripts/archive-upload.sh --upload` reads `local/cut` on the commit it archives and refuses with no `success` there, naming the command to run. `--validate` without `--upload` does not ask. The TestFlight build is the cut, and `docs/sprints.md`'s close gains the step: when the work order's last item has merged, the PM asks for `--cut`, and the build is uploaded from that commit once it is green.

**What else ships, and when.** The janitor republishes the install page and cuts a hub release on merges today (`decide_publish`, `decide_hub_release`), and this plan leaves both ungated, as Sam's choice:

- *The hub release* ships to every Mac running the hub, unasked. Selection takes nothing from what proves the hub: its packages' tests and its build are in `others`, which always runs whole, and no iOS class tests hub code. Gating it on the cut would hold a hub fix up to a sprint. Recommendation: ungated.
- *The install page* puts each merge on Sam's iPhone and iPad within fifteen minutes (`docs/install.md`), and the app's suites are what selection thins. Gated on the cut, Sam's devices would carry only cut builds and lose the daily build; ungated, a miss can reach them before the cut finds it. Recommendation: ungated, since his devices are the first testing audience and a miss he feels there is found sooner than at the cut.

**A red cut.** The cut's run writes, for each failing class, its suspects: every PR merged since the last `local/cut` success whose last validation did not run that class (from the records), ranked by whether the PR's diff meets the class's trace. Each suspect is confirmed by running the failing class alone at the PR's merge commit and its first parent under `--hold`, a few minutes each. The PM opens a `discovered` item in the sprint, `Follow-up to #<suspect>`, and dispatches a fresh engineer (a session that has shipped a PR takes no further item), or rules a revert when the fix would hold the cut too long. The cut waits for the fix and runs again whole. A red that the confirmation reproduces on no suspect is a flake or the environment, and goes to the PM as any such red does.

## TopoMind

**What the iOS suites covered of it: nothing.** TopoMind's `Package.swift` names macOS alone, and only the hub's sources import it (`Apps/TopoHub`, seven files); no iOS target links it, so neither iOS suite compiles a line of it. A TopoMind change ran them only because `Packages/* all` said so, and #907's `Packages/TopoMind/* others` is the fix. Its own suites are already the isolated tests Sam asked for: 183 tests in 23 suites, 94% of its 4,427 lines (`llvm-cov report` on the run above).

**What is missing, and what would cover it.**

- *The wire between the hub and the phone.* `ReplyCast` emits `ReplyFrame` lines and the phone's `Harness.followHub` draws them, but each side's tests build their own frames (`HubStreamTests` in TopoMind, `NudgeChannelTests` in TopoTests). A change to what the hub sends passes both. The test: a fixture of the lines `ReplyCast` sends for a scripted turn (the `fake-claude` fixture's), under `Tests/Fixtures/hub-wire/`, which a TopoMind test compares its output with and a TopoTests class feeds through `Harness.followHub`. Changing what the hub sends then changes the fixture, which runs `topo_unit` by its path.
- *The hub app's own glue.* `Apps/TopoHub` (`HubModel`, `HubKeeping`, `HubUpdates` and the rest) has no test target; `others` only builds it. A macOS unit bundle, `TopoHubTests`, run in `others`, for the decisions that live there: the menu's switch from `SMAppService.status`, the update's hand-back, the start's ordering.
- *`MindHome`*, at 59% of 58 lines, the one file under 89%: the `claudeMdExcludes` it writes for each memory file above the working directory.

These are items of their own, not this plan's.

## What it would save

| | Runs | Slot per four weeks | Source |
|---|---|---|---|
| All iOS-suite runs in the sample | 254 | 135 h | statuses × 32 min |
| Phase R: off the iOS suites | 22 | 11.7 h saved | *Phase R* |
| Whole by Phase R's remaining rules (a build setting, `mac-suite.sh`, the audio lane, an app plist or entitlement) | 60 | 0 | the sample's diffs |
| Selection can act on | 172 (39 PRs) | 13 *f*ᵤ + 19 *f*ᵢ minutes a run | the rest |
| The cut | ~2 | −1.5 h | one whole run, about 43 min of slot, per sprint |
| Recording | all | −1.6 to −8 h | 2% to 10% of the test time left; unmeasured for the app |

*f*ᵤ and *f*ᵢ are the shares of `topo_unit`'s and `topo_ui`'s test time a selected run skips. `topo_ui`'s always-run classes cap *f*ᵢ at 0.87, and every class launching the app makes it coarse. For three packages, traces recorded outside the tree covered 3–45% of their package's sources, median about 23%; the app bundles host the whole app, so their traces will be wider.

| *f*ᵤ, *f*ᵢ | selection saves | net, with Phase R, the cut and recording |
|---|---|---|
| 0.3, 0.1 | 16.6 h | about 19 h (14%) |
| 0.5, 0.25 | 32.3 h | about 38 h (28%) |
| 0.7, 0.4 | 47.9 h | about 56 h (42%) |

Selection's slot saving is also wall time for the engineer: a selected run waits less in the line and runs shorter.

## The risk, and what a miss costs

**The risk** is a regression no trace can see, merged on a selected green: a new extension or overload changing which code an unchanged call site reaches (rule 4 narrows this, it does not close it), a test that depends on order, a file read at run time that no rule maps, or a trace that attributed too little. The sample cannot say how often: the kept runs held one genuine red `topo_unit` in 11 commits, and none was a skip. Phase 1 measures it.

**What a miss costs.** It sits on main until the sprint's cut: so far between 2.5 days (sprint 2026-11-24) and four weeks (2026-11-11, still open). Meanwhile:

- the install page carries it to Sam's devices, if he leaves the page ungated;
- a later PR whose change selects the class goes red; the re-run at the merge base says `fails on main too`, and the PM rules;
- at the cut, the suspects come from the records in minutes, confirmation is a few minutes of slot per suspect, and the fix is an ordinary item: about half a day to a day with its validation and a review round, by which the cut slips, and then one more whole run, about an hour.

So the trade is a slip of up to a day at a cut, perhaps once a sprint, against 19–56 hours of slot every four weeks.

## Phases

- **R. The rules (one PR, admin merge).** *Phase R*, with #907's rule and the sign-in scheme's build in `others`. No traces. It stands alone if the rest stops.
- **0. Spike (no PR, outside the tree).** Whether each instrumented image needs its own reset and write; whether `%p%c` survives XCUITest's terminate; coverage's overhead on `MascotGeometryTests`, `ConversationTests` and `MarkdownRenderTests` (about 4.9 minutes) and on one `topo_ui` class, under `--hold --limit 15m`; the instrumented build's time; and how wide `launch` and a typical class trace are. If `launch` covers most of the app's sources, *f*ᵤ is near zero, and the item stops at Phase R and says so to the PM.
- **1. Shadow (one PR, admin merge).** Every run records and runs whole, computes the selection, and logs "would run N of M classes, X of Y s" and any class that failed outside it (`misses.jsonl`). After 30 runs, about half a week at the sample's rate of some 60 a week, it goes to phase 2 when the measured *f* and overhead give at least 10 hours net per four weeks over Phase R, with no miss. A miss stops it and goes to the PM with the class and the change.
- **2. Select (one PR, admin merge).** Selection on every validation, the records, the re-run at the merge base, `--cut` and its check in `archive-upload.sh`, the step in `docs/sprints.md`, and `docs/testing.md`.

## The hub timing flakes (#902)

`others` is neither selected nor recorded, so its timing-bound hub tests (`HubWakeTests`, `HubNudgeTests`, `HubStreamTests`, red on three of twelve runs on 2026-12-10 on diffs touching no hub code) run as now until #902 is fixed. Coverage slows the code it instruments and those tests fail on 5 s bounds under load, so no package is instrumented while #902 is open. `topo_unit` runs on a one-thread pool, so phase 1 watches for a class that turns flaky under coverage.

## Proof

- Suite: `ci-select-suites-test.sh` for each Phase R rule against fixture dumps (Review Focus 2); `ci-select-tests-test.sh` for every selection rule and fallback (3, 4); `validate-and-push-test.sh` for where selection runs, `--cut`, the record and the re-run at the merge base (1, 5, 6); `archive-upload-test.sh` for the cut's check (1); `cut-suspects-test.sh` (5); `ci-require-tests-test.sh` for the `selected` mode; `mac-suite-test.sh` for recording, shadow, misses and the lane's lists (4, 7).
- Simulator: phase 0's measurements, and one recorded `topo_unit` and `topo_ui` run under `--hold`.
- No device box. Nothing here reaches the app on a phone: the observer is in the test bundles, and the launch variable is set by the UI tests' launch alone.

## Considered and not done

- **A nightly whole run on main.** Sam ruled it out: the whole run is the cut's.
- **Classifying the pbxproj's diff.** It is generated, and validation regenerates it; reading `project.yml` is reading the input.
- **Per-test traces.** Most `topo_ui` classes launch the app once per test anyway, and classes keep the bookkeeping small.
- **Selection inside the package suites.** They are about 2 minutes of `others`, and #902's tests live there.
- **One xcodebuild per class for `topo_unit`.** It needs no observer, but costs an install and a launch for each of 192 classes, far more than the run it replaces.
