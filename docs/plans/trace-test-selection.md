# Trace-based test selection

`scripts/ci-select-suites.sh` chooses which suites a commit runs from the paths it changes. This plan makes that choice read what a change does rather than which file it touches, and adds a second, finer choice: the test classes inside `topo_unit` and `topo_ui`, picked by the source files each class executed when it last ran (its trace). Every validation selects, a ready PR's and the janitor's included. Every suite runs whole, on the full lane, once per sprint: at the main commit the sprint's TestFlight build is cut from, and the cut waits for it.

**What it would save, in one line:** Phase R takes about 10 hours of buddybox slot off every four weeks with no traces. Selection, with launch files ignored and TopoMascot out of instrumentation, adds about 9.5 hours net on the replayed sample (12.1 saved, less 1.5 for the cut and 1.1 for recording). That is just under Sam's bar of 10 over Phase R, by less than the estimate's own error; *What it would save* says what would reach it, and *The choice* what Sam has to settle.

Every figure names its source. "The sample" is the 98 PRs merged from 2026-11-13 to 2026-12-10 (`gh pr list --state merged`), each replayed through today's `SUITE_RULES` with `ci-select-suites.sh`. A validation is a `local/topo_unit` status that is neither pending nor described as carried (`gh api …/commits/<sha>/statuses`), counted once per commit: a commit stacked PRs share is counted under the lowest PR. There are 226; every one ran `topo_ui` beside it. A suite's minutes are the medians of the statuses' descriptions: `topo_unit` 13 (11–17 from the 10th to the 90th percentile, 249 statuses), `topo_ui` 19 (18–20, 248), `others` 11 (10–16, 253). So a run's iOS suites take about 32 minutes of slot.

## Global Constraints

- Sam, 2026-12-10: "It seems to me that we shouldn't rerun everything just because project.yml was changed. That's just bad tracing. Likewise, we shouldn't do the backstop every time a PR is ready. We should do the backstop before we cut a build. And likewise, we should devise some tests for TopoMind so that we can test it in isolation."
- Sam, 2026-12-10: "Let's not do the backstop nightly. Let's do it at the conclusion of the sprint […] when they're all in, we cut a build to go to a testing audience. Lately, just directly to the public test flight. That's when we should run all the tests, when we cut that build at the end of the sprint."
- Sam, 2026-12-12, on phase 0's first pass (decision card b5d94504): "Design selection that ignores launch files and takes Mascot out of instrumentation, then measure again." The bar is 10 hours net per four weeks over Phase R.
- `scripts/ci-select-suites.sh`: "It fails toward running, never toward skipping: no changed paths at all selects every suite, since an empty list is as likely a diff that could not be read as a change that touches nothing." Every classifier and fallback below runs more when it cannot read what it was given.
- `docs/testing.md`: "**Every test case passes: none is skipped and none is an expected failure.**" A class selection leaves out is not run at all (`-only-testing`); it is never marked skipped.
- `docs/testing.md`: "**`topo_unit` runs on a one-thread cooperative pool.**" Recording keeps that environment.
- `docs/testing.md`: "A commit runs only the suites its paths need, chosen the same way in both places." The workflow's `select` runs on `vm-linux`, whose image recipe (dotfiles `tools/vm-runner`) installs no Swift and no XcodeGen, so the classifiers read the files themselves, with `jq`, which the workflow's other `vm-linux` jobs already run, and a `yq` binary fetched at a pinned checksum, in both places.
- CLAUDE.md: "A PR that changes `.github/`, `scripts/review-*` or `scripts/ci-select-*` validates itself, so the janitor never merges it: it needs an admin merge pinned to its reviewed head." Phases R, 1 and 2 each change `SUITE_RULES` or `scripts/ci-select-*`, so each needs one.

## Review Focus

Each entry is pinned to the test in the implementing PR that would catch it.

1. **A build ships what the cut did not test.** The cut reads `local/cut` alone, the newest status of that context on the commit, which only `validate-and-push.sh --cut` posts, at origin/main's head, after every product suite ran whole on the full lane with `local/real_ear`, and after `xcodegen generate` left the committed project unchanged. Pin: `archive-upload-test.sh`, where `--upload` refuses a commit with green `local/topo_unit`, `local/topo_ui` and `local/others` and no `local/cut`, one whose `local/cut` is on another commit, and one whose newest `local/cut` is a failure under an older success; `validate-and-push-test.sh`, where `--cut` refuses a commit that is not origin/main's head, passes no class list, takes no carry, and posts `failure` for a red `real_ear` or a project that generation changes; `hub-release-test.sh`, refusing a project that generation changes.
2. **A project, manifest or workflow change reads as narrower than it is.** A setting of an iOS target, a project-wide option, a package an iOS target links, a manifest whose code or `swift-tools-version` directive (not its comments) changed, a change to the workflow outside the rule lists and the review jobs, and a file that does not parse must all run the three. Pin: `ci-select-suites-test.sh`, one fixture pair per case in *Phase R*, keys reordered in one of each pair, a manifest whose only change is its tools-version directive (all three for an app-linked package such as TopoCore, `others` for TopoMind), a `project.yml` with an anchor (all three), a change under `Tests/Fixtures/hub-wire/` alone (`topo_unit`, `topo_ui` and `others`), and a `yq` that exits non-zero.
3. **A changed Swift file no trace sees selects too little.** A changed file in no trace runs the suite whole, a launch file that no class's own trace names included in `topo_unit`; in `topo_ui` a launch file no class owns selects the always-run classes. A new file selects as *How a push selects* says, and runs whole when it is the change's only product file. A change under `Packages/TopoMascot/Sources`, which has no counters, runs both suites whole. Pin: `ci-select-tests-test.sh`, one case each, among them a change to `KeychainItem.swift` alone, which the bare launch executes and no class owns, selecting `topo_ui`'s always-run classes and not the whole suite; the same shape in `topo_unit`, a launch file in no class's trace, running it whole; and a `ChatView.swift` change selecting every `topo_ui` class that drives the chat.
4. **A stale or short trace is used.** A trace records the Xcode build, the simulator runtime, and hashes of the iOS side of `project.yml` as Phase R reads it and of the pins; a mismatch is no trace, and a comment or a hub-only edit is none. A class that failed, skipped or was cut off keeps its old trace, and a run under `--hold` or a re-run at the merge base writes none. Pin: `ci-select-tests-test.sh`, one case per field, and a comment-only `project.yml` change leaving every trace usable; `mac-suite-test.sh`, a fake bundle with one failed class, and a held run leaving the traces as they were.
5. **A red at the cut has no suspects.** Each run writes what it selected and why before it posts a status, under its commit and its start, and a carried head gets the record of the head it carried from; records outlive the logs' ten-commit window. Pin: `validate-and-push-test.sh`, the record present before the status, two runs of one commit kept apart, a carried head's record, and a record kept past log pruning; `cut-suspects-test.sh`: a failing class and three merged PRs of which one skipped it; a class B that fails after A and passes alone, found by the sequence and not called a flake; a regression whose culprit ran the class in its own selected run, found by the bisect though no suspect names it; and a failure that does not reproduce at the cut commit, called a flake.
6. **A PR is blamed for main's red.** A selected class that fails is run once more at the merge base; when it fails there too, the status says so and stays red. Pin: `validate-and-push-test.sh`, a fake class red at both commits (marked) and red at the head alone (not marked).
7. **Shadow skips something, or the lane's own deselection is undone.** Pin: `mac-suite-test.sh`, shadow's xcodebuild line carrying no class list; the list intersected with what the lane runs (`REAL_TURN_TEST`, `MIC_CLASS`), in both of `topo_ui`'s forms: the quiet and microphone parts, and the one call on buddybox.

8. **An instrumented build counts what it should not, or misses what it should.** TopoMascot's counters come back (the class runs four to five times slower), or the setting that leaves it out leaves out another target, whose files are then in no trace. Pin: `mac-suite-test.sh`, the build line carrying the xcconfig; and the recording step itself, which fails the recording, never the suite, when `nm` finds a TopoMascot counter in the app's main executable, or no counter of any one of the other packages the app links.

## Real or ours

Every constraint the gate works under, and whether changing it is open.

| Constraint | Real or ours | What changing it saves |
|---|---|---|
| A ready head runs every suite whole | Ours | Moved to the cut: selection reaches every ready head's run and the janitor's revalidation |
| `project.yml`, `Topo.xcodeproj/*`, any `Package.swift` and the workflow run all three suites | Ours (`SUITE_RULES`) | 18 runs off the iOS suites, and more within selection's reach (*Phase R*) |
| `Packages/* all` sends TopoMind to the iOS suites | Ours (#907) | 5 runs (#831), counted in the 18 |
| Validation builds from a project it generates, while the archive and the hub release build the committed one | Ours (`mac-suite.sh`, `archive-upload.sh`, `hub-release.sh`), and nothing compares the two: `mac-suite.sh`'s report runs `git status -- '*.xcodeproj'`, a pathspec that matches no file inside the project | A drift gate makes the committed project safe to select nothing in the iOS suites (*Phase R*) |
| Coverage is gathered per test run, not per test | Real (Apple, "Determining how much code your tests cover"; SwiftPM's `--enable-code-coverage` likewise) | Nothing; the attribution to a class is Topo's (*How a trace is recorded*) |
| A UI test drives a separate app process | Real (XCUITest) | Nothing; it is why `topo_ui`'s selection is coarse |
| A status lives on a commit, and `test` reads the head's | Real (GitHub) | Nothing; contexts are ours |
| `select` runs on a Linux VM whose recipe installs no Swift or XcodeGen | Ours (`vm-linux`, dotfiles `tools/vm-runner`) | Kept; the classifiers read YAML and text instead |
| One suite on buddybox at a time | Ours (`TOPO_VALIDATE_SLOTS`), set by real memory: the house's voice assistant shares buddybox | Wall time only; selection is what cuts slot time |
| thicc-boi refuses `topo_unit` while its session is locked | Ours: `TopoTests` asks for complete file protection, which FileVault withholds from a locked session (`refusal-thicc-boi`, the same reason in every refusal in the kept logs) | Wall time: with the laptop unlocked the iOS suites can run side by side, about 19 minutes where they take 32 in sequence. Not slot time |
| `topo_unit` on a one-thread pool | Ours, on purpose (it catches starvation) | Kept |
| `MicrophonePressTests` in every `topo_ui` | Ours: `real_ear` stands on it on the full lane | On the fast lane it could select like any class: up to 2.5 minutes a run. Not in this plan |
| A script the suites run (`mac-suite.sh`, the audio lane) runs all three | Ours, and kept: the suites are its only proof | 27 sample runs; a rule per function of `mac-suite.sh` could narrow it later |
| Logs keep the ten newest commits | Ours | Nothing here; the selection record has a store of its own |
| Changes to `.github/` and the selectors need an admin merge | Ours (CLAUDE.md) | A click of Sam's per phase; kept, since these PRs change the gate that would judge them |

## Phase R: the suites, read by what changed

These rules need no traces and go first, in one PR.

- **The committed project is gated, and selects `others`.** The preparation all three product suites share fails when `xcodegen generate` changes the committed project (`git status --porcelain -- Topo.xcodeproj/project.pbxproj Topo.xcodeproj/xcshareddata/xcschemes`; `Package.resolved`, whose `originHash` a resolution rewrites, has its own rule) (#910), so a file added under `Tests/Client` without the project regenerated is red in `topo_unit` too. `Topo.xcodeproj/project.pbxproj` and `Topo.xcodeproj/xcshareddata/xcschemes/*` changed alone select `others`. Validation builds from the generated project, so the committed copy is not what a suite builds, but it is what `archive-upload.sh` and `hub-release.sh` build; the gate keeps the two the same, and both scripts refuse a tree that generation changes. Today they are the same (a fresh generation at origin/main differs from the committed project in nothing). A path that selects no suite (documentation) cannot change the project, so a stale project reaches main only past the gate; the janitor reports a refused hub release as it reports any failed one, and the fix is a commit of the regenerated project. Adding a Swift file changes the pbxproj and not `project.yml`, whose sources are directories; the file itself is in the diff and selects by its own rule. `Package.resolved` under the project is an input and has its own rule, below.
- **`project.yml` is compared as data.** Both sides go through `yq -o json` and `jq -S`, so comments and key order change nothing. Equal documents select nothing. A difference confined to targets and schemes the Topo scheme does not build or test, and to packages only those targets name, selects `others`. The Topo scheme's targets, with the targets they depend on, are read from the same document, so a new target lands on the right side by itself. Any other difference — a setting of an iOS target, a project-wide option or setting group, a source path the iOS targets gain or lose, an `include` — selects all three, and so does a file `yq` cannot read or one that uses YAML anchors, aliases or merge keys (`&`, `*`, `<<:`), through which an edit under one target can change another; `project.yml` uses none today.
- **A `Package.swift` is compared with its comments taken out.** Lines and trailing comments are removed where no string literal is open on the line; a line it cannot judge is kept, and so is the `// swift-tools-version:` directive, which is SwiftPM's and not a comment: it sets the tools the manifest needs and the default language mode. Equal texts select nothing. A changed manifest of a package no iOS target links selects `others`, read from `project.yml`'s package references with the packages' own `.package(path:)` dependencies followed: today TopoMind alone. Otherwise all three.
- **TopoLink selects all three** (#909). The app has linked it since #826 (`project.yml`, the Topo target's `- package: TopoLink`; `Apps/Topo/TopoApp.swift` calls `HubNudge.send`; `NudgeChannelTests` imports it), but `Packages/TopoLink/* others` still sends it to `others` alone, which fails toward skipping. The rule goes, with its case in `ci-select-suites-test.sh` and the sentences in `docs/testing.md` and the workflow's comment that say the app does not compile it.
- **`Tests/Fixtures/hub-wire/* topo_unit topo_ui others`**, ahead of `Tests/Fixtures/*`: the hub-to-phone fixture (*TopoMind*) has a reader in TopoTests and a producer's test in TopoMind, and a change to it alone runs both.
- **`Packages/TopoMind/* others`** (#907), **`Apps/TopoHubAgent/* others`** (the hub's launch agent, which `Apps/* all` catches today), and **`Tests/SimulatorSignIn/* others`**, with `others` gaining a `build-for-testing` of the `TopoSimulatorSignIn` scheme: no suite compiles it today, though `Tests/* all` sends it to all three.
- **`Package.resolved` is compared by pin**, without `originHash`, as `mac-suite.sh` already compares it. A changed pin of a package that `project.yml` names only for targets outside the Topo scheme selects `others`; any other pin selects all three.
- **`pr-validate.yaml` is compared by job.** A difference confined to the lists in `SUITE_RULES` and `VOICE_PATHS`, whose tests are in `scripts`, and to the review jobs, selects `scripts`; anything else in the file selects all three. A PR that changes a rule is then judged by its own rules, so a rule too broad takes effect on the PR that adds it; today any change to the file runs all three. The admin merge, pinned to a reviewed head, is what holds such a PR.
- An entitlements file or `Info.plist` follows its directory's rule: the hub's are `others`; the app's run all three.

**What it saves, from the sample.** The 24 PRs whose diff touched the project, a manifest, a plist or entitlements, read hunk by hunk (`gh pr diff`):

| What the change was | PRs | Under Phase R |
|---|---|---|
| pbxproj alone, beside Swift (#680, #721, #735, #777, #805, #807, #824, #829) | 8 | Selectable: the Swift decides |
| Comments only, in `project.yml` or a `Package.swift` (#789, #813) | 2 | Selectable |
| Targets outside the Topo scheme: the sign-in scheme (#759, #771), the hub (#830, #834, #837) | 5 | #771 and #830 leave the iOS suites; the rest keep them for their Swift (#759's `DebugRun.swift`) or `mac-suite.sh` (#834) |
| A setting, dependency or build phase the app is built with (#738, #741, #751, #779, #790, #826, #855, #858, #885) | 9 | All three, as now |

Replaying every PR's paths through Phase R's rules takes 18 validations off `topo_unit` and `topo_ui`: #771 (4), #830 (4), #831 (5), and the workflow-only changes of #736, #739 and #905 (5). That is 18 × 32 minutes, about 10 hours per four weeks. TopoLink's rule adds none in the sample: every PR that touched it ran the iOS suites for other paths.

## How a trace is recorded

**What a trace is.** One file per test class, named `Target/Class` as `-only-testing` takes it, holding the repository paths of every Swift file with an executed line while that class ran (in `topo_ui`, of every one it owns, below) and, in the same file, the tree it was recorded at, the Xcode build, the simulator runtime, a hash of the iOS side of `project.yml` as Phase R reads it (the Topo scheme's targets and the project-wide settings, normalised), and a hash of the pins without `originHash`. A trace is written to a temporary name and renamed over the old file, which is atomic for a file.

**What the platform gives.** `xcodebuild -enableCodeCoverage YES` and `xccov` report a test action per target, file and function; nothing attributes coverage to a test, so the attribution to a class is Topo's.

**`topo_unit`.** Two instrumented images are loaded, the app's main executable and the test bundle, and each links a private copy of LLVM's profile runtime that the other cannot reach (`dlsym` finds neither). So the host runs in continuous mode (`LLVM_PROFILE_FILE=<dir>/host-%p%c.profraw`), its counters mapped onto a file, and a test observer (`XCTestObservation`) in TopoTests does the rest: as a class starts it resets its own image through its runtime and the app's by zeroing that image's `__llvm_prf_cnts`; as the class finishes it writes its own profile and copies the host's file. The bundle's `+load` unsets the variable so its runtime does not open the host's file. A reset and a write take a millisecond or two a class, 6 ms at most. What the host's launch runs before the first class is written once, as `launch`, and is no class's own. Launch work that goes on past the reset is counted to the class that runs first, which then selects more, never less: `MascotGeometryTests` run alone, and so first, names 80 files, about 32 of them its own. In a whole run and a selected one alike the first class is `AcknowledgementsTests`, which always runs, so the tail costs nothing there. Test sources are instrumented like product sources, so a shared helper is in the trace of every class that calls it. A value initialised once (a `static let` with a closure) is counted only in the first class that touches it; phase 1 looks for a class that reads such a value and misses its file. TopoUserlandTests and TopoUserlandBrakeTests have no observer and always run (117 s).

**`topo_ui`.** `TopoLaunch` sets `LLVM_PROFILE_FILE` to the class's directory with `%p%c`: one file per launch, which survives XCUITest's terminate. Every class launches the app, so nearly every class executes nearly every launch file, and a trace of files alone would either select all of them for a launch file or, with the launch's files taken out, none. A class's own trace is therefore the files in which it executed a *function* that the bare launch did not; the bare launch is `QuietLaneTests`, which runs in every `topo_ui` and so is recorded in the same run; every file it executed is kept as `launch`. The cost of judging by function is a branch: a class that takes a path the bare launch did not, inside a function the launch did run, does not own that file (*The risk*).

**TopoMascot is not instrumented.** `MascotGeometryTests` draws hundreds of thousands of the engine's frames on every core, and with the engine's counters shared between them it runs four to five times slower. The recording build passes `-enableCodeCoverage YES` and an `-xcconfig` of two lines, since a package's target takes no setting from `project.yml`:

```
TOPO_COVERAGE_TopoMascot = NO
ENABLE_CODE_COVERAGE = $(TOPO_COVERAGE_$(TARGET_NAME):default=YES)
```

Built so, the app has no TopoMascot counter and keeps every other target's. The class itself stays instrumented, with the app's files it draws (`MascotRoost`, `MascotSwim`, `MascotView`), so it is selected like any other and is not on the always-run list; running it uninstrumented and always would cost 127 s on every selected run, about 2.2 hours per four weeks, and a second build. What is lost is TopoMascot's four files from every trace, and a change to them runs both suites whole: one PR in the sample (#813), which runs whole already for its fixture.

**Every validation records what it ran.** A class's trace is written whenever it passes on a validation, whole or selected, and the five newest per class are kept, each with its own tree; selection takes, per class, the one whose tree differs least from the commit in product paths, newest first on a tie. A trace from a sibling branch only adds that branch's paths to the diff, and so selects more; phase 1 measures how often the nearest is still far. A run under `--hold`, and the re-run at a merge base, record nothing. The validation build is always the instrumented one, so there is no second DerivedData to keep warm. Profiles are merged and exported in the slot after the suite (`llvm-profdata merge`, `llvm-cov export`), against the images they came from, since `llvm-cov` against a rebuilt binary drops files with only a warning. Traces live in `~/Library/Caches/topo-validate/traces/<suite>/`; a lent Mac records too, and its traces come back with the logs.

**What recording costs, measured** (2026-12-11 to 2026-12-13, buddybox, the tree of 95d333b3 with the observer added, `test-without-building` under `--hold`; logs in `~/Library/Logs/topo-spike-trace` and `topo-spike-trace2`):

| | Plain | Instrumented, TopoMascot left out |
|---|---|---|
| `MascotGeometryTests`, all its tests, two pairs | 128.7 s, 128.8 s | 137.3 s, 135.6 s (+6.0%, 7.7 s) |
| The same with TopoMascot instrumented | | its pixel tests 4.0–5.3 times slower; the class unfinished after 300 s |
| TopoUserlandTests and TopoUserlandBrakeTests | 117.3 s | 116.0 s |
| `ConversationTests`, `MarkdownRenderTests` (every target instrumented) | 109.2 s, 61.8 s | 110.2 s, 61.6 s |
| The other 156 TopoTests classes (every target instrumented) | 339 s (a kept bundle) | 339 s |
| `topo_ui` less `MicrophonePressTests` | 984 s (kept bundles' medians) | 985 s |
| A clean build | 69 s | 64 s |
| Merging and exporting the traces | | 7 s for 159 unit classes, 4 s for 14 `topo_ui` profiles, six at a time |

So recording adds about 8 s of test time and 11 s of export to a whole run, about 1% of the two suites' 31 minutes, which is why every validation records.

## How a push selects

Selection runs on every validation: a draft's, a ready PR's, and the janitor's revalidation (`--no-push`). `--suites`, `--lane`, `--cut` and a new `--whole` run whole. After Phase R's rules have chosen the suites, `scripts/ci-select-tests.sh` returns, per suite, `whole` or a list of classes with a one-line reason.

1. **Staleness.** A trace whose Xcode build, runtime, iOS side of `project.yml` or pins differ from the commit's is not a trace; a comment, or a change to a target outside the Topo scheme, leaves it one. More than a quarter of a suite's classes with none runs it whole.
2. **The diff, per class.** For each class, the paths changed between its nearest trace's tree and the commit (`git diff --no-renames --name-only`), each distinct tree diffed once. A tree no longer in the checkout is no trace.
3. **Always-run paths.** A changed path Phase R sends to this suite that is not Swift runs it whole, fixtures under `Tests/` and a package's `Tests/` included, since tests read them through helpers by stem (`Recording.lines("tool-turn")`). The one exception is `THIRD-PARTY`, which selects `AcknowledgementsTests` in `topo_unit`; `topo_ui` has no class that reads it, and runs whole for it.
4. **Untraced Swift.** A changed product file, or a test helper (a file under `Tests/Client` or `Tests/ClientUI` that declares no test class), that exists in a trace's tree and is in no trace runs the suite whole, and so does a change under `Packages/TopoMascot/Sources`. In `topo_ui` a file the bare launch executed is not untraced, though no class may own it: the bare launch's own record (`launch`) names it, so it never runs the suite whole under this rule, and rule 5 selects its owners, if any, and the always-run classes. In `topo_unit` the launch's record exempts nothing: a launch file no class's own trace names runs the suite whole. A new Swift file is in no trace by definition. A test file, new or changed, selects its own classes, those of the two userland bundles included, which run in any case. A new product file selects the classes whose traces include the other files the change touches, and, for each `extension` it declares, the classes whose traces include the file declaring the extended type; a new product file with no other changed product file beside it runs the suite whole.
5. **Otherwise** it selects every class whose trace includes a path changed since that trace's tree, every class in a changed test file, every class the lane runs with no trace, and the always-run classes, then intersects the list with what the lane runs. `topo_ui` takes the list in both forms: on buddybox in one call, as `-only-testing` for each class; split, with `MIC_CLASS` taken out of the quiet part's list, which replaces `-only-testing:TopoUITests`.
   **A launch file is not everything.** A changed file that the app's launch executes selects the classes whose own traces name it, as any file does, with the always-run classes. In `topo_unit` that is always somebody: each of the 121 launch files is named by at least one class's own trace, 17 of them by exactly one. In `topo_ui` 67 launch files are owned by no class, since the bare launch runs every function of theirs that any test does; a change to one selects the always-run classes, which launch the app. A crash at launch reds any run, selected or whole: `topo_unit`'s host is the app, and `MicrophonePressTests` and `QuietLaneTests` launch it.
6. A list longer than half the suite's classes runs it whole.

**The always-run classes.** `topo_unit`: TopoUserlandTests and TopoUserlandBrakeTests, whole, since no observer traces them (they do not count towards rule 1's quarter); `SileroLoadTests`; `SmartTurnRealTests` on the full lane; `AcknowledgementsTests`. `topo_ui`: `MicrophonePressTests` (`MIC_CLASS`, 147 s), `QuietLaneTests` (6 s) and `CarryJudgeTests` (under a second; it launches no app, so it has no trace), medians over the 11 result bundles kept on 2026-12-10 (`xcresulttool get test-results`), as #904 measured them. Each has one line of reason in the script; a class that reads a file outside the build at run time joins in the PR that adds it.

**What a selected run posts.** `local/topo_unit` and `local/topo_ui`, as now, and `test` reads them as now: a selected green is a green. The description says which it was (`selected 41 of 192 classes` or `whole`). The carry is unchanged and carries either. `ci-require-tests.sh` gains a `selected` mode: every chosen class ran and passed, the always-run classes by name.

**A selected red that is main's.** A chosen class that fails is run once more alone at the merge base with origin/main, in the same slot. When it fails there too, the status says `fails on main too` with the class: the PR is still red, and the PM, the arbiter of a red that is not the PR's, rules.

**The record.** Before any status is posted, the run writes `~/Library/Caches/topo-validate/selections/<sha>/<run start>.json`: the suites, per suite whole or the classes chosen, the reasons, and the trees each class was compared from. A carried head's record is a copy of the record of the head it carried from. Records are kept 120 days, past the logs' ten-commit window, because the cut reads them weeks later.

## The cut

**What runs.** `scripts/validate-and-push.sh --cut` validates origin/main's head: it checks the commit out in a validation checkout, runs `topo_unit`, `topo_ui` with the audio lane, and `others` whole on the full lane, records traces, pushes nothing, and posts `local/cut` on that main commit: `success` only when every suite passed, `local/real_ear` with them, and generation left the committed project unchanged. It refuses any commit but origin/main's head, and takes no carry. It is the one validation of main; `validate-and-push.sh` still refuses main otherwise.

**What enforces it.** `scripts/archive-upload.sh --upload` reads the newest `local/cut` on the commit it archives and refuses anything but `success`, naming the command to run; `--validate` without `--upload` does not ask. The TestFlight build is the cut. `docs/sprints.md`'s close gains the step: when the work order's last item has merged, the PM asks for `--cut`, and the build is uploaded from that commit once it is green. `docs/testflight.md`'s upload names it.

**What else ships, and when.** The janitor republishes the install page and cuts a hub release on merges (`decide_publish`, `decide_hub_release`). Whether either waits for the cut is Sam's choice; this plan leaves both ungated:

- *The hub release* ships to every Mac running the hub, unasked. The hub's own code is tested in `others`, which always runs whole: TopoMind's and the shared packages' suites and the hub's build. But the hub also compiles `Apps/Shared`, which has no suite of its own and is tested by `topo_unit` classes (`Look`, `SurfaceStore`, `WidgetDocument`, `PhoneTool` among them), and those selection thins. So a selection miss in `Apps/Shared` can reach every hub before the cut finds it. The choices: ungated; `Apps/Shared/*` running `topo_unit` whole (14 PRs in the sample, so about half of the 6.9 hours selection saves in `topo_unit`); or the hub release waiting for the cut (a hub fix waits up to a sprint). Recommendation: ungated, since a hub fix ships at the next merge, and a hub test target (*TopoMind*) is the durable answer.
- *The install page* puts each merge on Sam's iPhone and iPad within fifteen minutes (`docs/install.md`), and the app's suites are what selection thins. Gated on the cut, his devices would carry only cut builds and lose the daily build; ungated, a miss can reach them before the cut finds it. Recommendation: ungated, since his devices are the first testing audience and a miss he feels there is found sooner than at the cut.

**A red cut.** A failing class is first reproduced at the cut commit and at the last commit with a `local/cut` success, under `--hold`: the class alone, and, when it passes alone, the classes the cut ran before it in that bundle in the cut's order (read from its result bundle). A failure that does not reproduce at the cut commit is a flake or the environment, and goes to the PM as any such red does. One that reproduces there and not at the last green cut is a regression, whichever PR it came from: a PR that changed another class, or two PRs each green alone, can cause it. The cut's run lists the merges between the two commits, suspects first: the PRs whose last validation did not run the failing class (from the records), ranked by whether the PR's diff meets the class's trace. The bisect runs over every merge between, the reproduction that failed at each step, in the suspects' order where it has a choice; an order-dependent failure is then narrowed to the class that sets it off by halving the sequence. The PM opens a `discovered` item in the sprint, `Follow-up to #<culprit>`, and dispatches a fresh engineer (a session that has shipped a PR takes no further item), or rules a revert when the fix would hold the cut too long. The cut waits for the fix and runs again whole.

## TopoMind

**What the iOS suites covered of it: nothing.** TopoMind's `Package.swift` names macOS alone, and only the hub's sources import it (`Apps/TopoHub`, seven files); no iOS target links it, so neither iOS suite compiles a line of it. A TopoMind change ran them only because `Packages/* all` said so, and #907's `Packages/TopoMind/* others` is the fix. Its own suites already test it in isolation: 183 tests in 23 suites, 94% of its 4,427 lines (`llvm-cov report`, buildbot run `bb-scratch-test-20261210T233608Z-QJZwam`).

**What is missing, and what would cover it.** Each is in #911.

- *The wire between the hub and the phone.* `ReplyCast` emits `ReplyFrame` lines and the phone's `Harness.followHub` draws them, but each side's tests build their own frames (`HubStreamTests` in TopoMind, `NudgeChannelTests` in TopoTests). A change to what the hub sends passes both. The test: a fixture of the lines `ReplyCast` sends for a scripted turn (the `fake-claude` fixture's), under `Tests/Fixtures/hub-wire/`, which a TopoMind test compares its output with and a TopoTests class feeds through `Harness.followHub`. Changing what the hub sends then changes the fixture, which runs `topo_unit` and `others` by its path (*Phase R*), so neither side's test is left out.
- *The hub app's own code.* `Apps/TopoHub` (`HubModel`, `HubKeeping`, `HubUpdates` and the rest) and the `Apps/Shared` it compiles have no macOS test target; `others` only builds the hub. A macOS unit bundle, `TopoHubTests`, run in `others`, for the decisions that live there (the menu's switch from `SMAppService.status`, the update's hand-back, the start's ordering) and for `Apps/Shared` as the hub compiles it.
- *`MindHome`*, at 59% of 58 lines, the one file under 89%: the `claudeMdExcludes` it writes for each memory file above the working directory.

## What it would save

The replay (`range.py`, over `final.py`, `replay.py` and `uireplay.py`, in `~/Library/Logs/topo-spike-trace2`) takes each sample PR's final diff, weights it by the PR's validations, and runs it through *How a push selects* against traces recorded at 95d333b3. It counts each commit once, under the lowest PR, as the sample does: 225 validations (two commits' statuses could not be read again), 207 after Phase R's 18. 130 of them get past the rules that run a suite whole for a setting, a manifest, a script or a fixture.

| | Validations | Slot per four weeks | Measured or estimated |
|---|---|---|---|
| Phase R: off the iOS suites | 18 | 9.6 h saved | Replayed; the minutes are medians of statuses |
| Selection in `topo_unit` | 63 (15 PRs) | 6.9 h saved | Estimate: measured traces and class times over final diffs, the launch's tail taken out of Mascot's trace, which was recorded alone (6.2 h with it in) |
| Selection in `topo_ui` | 20 (5 PRs) | 5.2 h saved | Estimate, the same way; 12 classes traced |
| Recording | 207 | −1.1 h | Seconds a run measured, times every validation, as if each ran whole |
| The cut | ~2 | −1.5 h | Estimate: one whole run, about 43 min of slot, per sprint |
| **Net over Phase R** | | **about 9.5 h** | **Just under the bar of 10** |

Phase 0's first pass, with a launch file running everything and TopoMascot instrumented, came to at most 1.7 h before recording, which cost about 3 h. Ignoring launch files is what moves `topo_unit`, from 1.0 h to 6.9; it does little for `topo_ui`, where a change to `ChatView`, `Harness` or `DebugRun` is a change to what nearly every class drives, and 48 validations select more than half the classes and so run whole.

**How firm the 9.5 is.** The bar is inside its error. It would be about 10.3 h with one cut in the four weeks rather than two, and 9.8 if files gone by the traces' tree cost nothing; both together, 10.6. It would be about 8.5 h with `topo_ui` traces that own a file by a branch, which closes a gap named in *The risk*, and up to 2 h less if the build penalty under *Not measured* is real.

**What would clear the bar.** Each is replayed the same way, with the cut and recording taken off:

| On top of the two changes | Net | What it gives up |
|---|---|---|
| The untraced-file rule: when every class the observer sees has a current trace, a product file that coverage maps and none of the suite's classes executed selects nothing there | about 11.9 h | Little in principle: the suite never ran the file. But coverage does not see the widget, share and broadcast extensions' own processes, so a file one of those targets compiles, `Apps/Shared`'s included, still runs whole; and it does not see a change to a type with no code of its own. It adds 13 validations from four PRs, and two of them carry the margin (10.6 h without #764, 9.9 without #894, 8.6 without both) |
| That, and no whole run for a list over half the classes | about 13.6 h | 23 more `topo_unit` validations would leave out 14 to 95 classes each, every one open to the miss in *The risk*; the 80 more in `topo_ui` leave out one class at most |
| `topo_ui` traces by file, the launch's files taken out of every class, without the two rows above | about 19.8 h | `topo_ui` for the chat: a change to `ChatView.swift`, `Harness.swift` or `Speaker.swift` would run the microphone and quiet-lane classes and no other until the cut. Not recommended |

With `topo_ui` traces that own a file by a branch, the untraced-file rule nets about 9.5 h rather than 11.9.

**Not measured.** The instrumented build in a warm DerivedData: one sample of each step showed no penalty (one file changed, 24 s against 26; nothing changed, 5 s each) but for the last, the file put back, at 65 s against 29, and a penalty of that size on every validation would be 2 h more. How far a real run's nearest trace is from its commit (the replay's are all at one tree, and a file gone by then counts as whole); the miss rate; `topo_ui`'s `MicrophonePressTests`, which always runs; and `topo_ui` with its real ear and voice, since the traces were taken as its quiet part runs (`TOPO_QUIET_LANE`).

## The choice

Sam's, since the two changes he asked for land just under his bar:

- **Stop at Phase R** (recommended). It keeps its 10 hours with no trace, observer or cut check to maintain. The central estimate does not reach the bar; the untraced-file rule takes it over by about two hours, but on the strength of two PRs, and back to about 9.5 once `topo_ui`'s traces are fine enough to see a branch.
- **Go on to phase 1 with the untraced-file rule added.** Shadow skips nothing, so its cost is the build of it and about 0.2 h of recording, and 30 validations replace the estimate with a count.

## The risk, and what a miss costs

**What ignoring launch files admits.** A launch file's change can break a class that never executes the file itself, because the app's launch did it for the class: `TopoApp` sets `Harness.onLanded` once, at launch, so a change that drops the line selects the 13 classes whose own traces name `TopoApp.swift` and not another that only relies on the closure being there. And in `topo_ui` a break in a branch the bare launch does not take, inside a function it does run, selects only the always-run classes: all 12 traced classes read past `KeychainItem.swift`'s not-found case, `QuietLaneTests` does not, and none of them owns the file. Either regression merges on a selected green and sits on main until the cut. In the sample:

- `topo_unit`: 40 PRs (172 validations) touched a launch file. 13 of them (56 validations) would have run selected, each leaving out between 103 and 150 of the 192 classes, 132 at the median validation.
- `topo_ui`: 5 PRs (20 validations: #721, #744, #764, #796, #837) would have run selected; three of them (#744, #796, #837) the always-run classes alone.

What protects against it is the cut, which runs every class whole before TestFlight, and phase 1, which counts each class that fails outside its selection. Nothing protects the install page or the hub release, which ship from main before the cut (*The cut*). The sample cannot give a rate: a red validation pushes nothing, so few reds reached a status, and the logs of those that did are gone.

**The rest of the risk** is a regression no trace can see, merged on a selected green: a new extension or overload changing which code an unchanged call site reaches (rule 4 narrows this, it does not close it), a test that depends on order, a value initialised once and counted to another class, or a trace that attributed too little. The sample cannot say how often: the 11 commits in the kept logs on 2026-12-10 held one genuine red `topo_unit` (`b16dc219`, six failures). Phase 1 measures it.

**What a miss costs.** It sits on main until the sprint's cut: so far between 2.5 days (sprint 2026-11-24) and four weeks (2026-11-11, still open). Meanwhile:

- the install page carries it to Sam's devices, and a miss in `Apps/Shared` the hub release to every hub, if he leaves them ungated;
- a later PR whose change selects the class goes red; the re-run at the merge base says `fails on main too`, and the PM rules;
- at the cut, the reproduction and a bisect over the sprint's merges (about five steps for some 25 merges) take a few minutes of slot each, and the fix is an ordinary item: about half a day to a day with its validation and a review round, by which the cut slips, and then one more whole run, about an hour.

So the trade is a slip of up to a day at a cut, perhaps once a sprint, against about 9.5 hours of slot every four weeks.

## Phases

- **R. The rules (one PR, admin merge).** *Phase R*: the classifiers in `ci-select-suites.sh` with `yq` fetched at its pin on the VM and in the validation cache, the TopoLink, TopoMind, launch-agent and sign-in rules, the drift gate in the suites' preparation and in `archive-upload.sh` and `hub-release.sh`, and `docs/testing.md` and `docs/process.md` where they say what selects the suites. No traces. It stands alone if the rest stops.
- **0. Spike (no PR, outside the tree).** Done, in two passes: *How a trace is recorded* and *What it would save* are its results. Selection as designed nets about 9.5 h, so the item stops here unless Sam chooses otherwise (*The choice*).
- **1. Shadow (one PR, admin merge).** Every validation records and runs whole, computes the selection, and logs "would run N of M classes, X of Y s" and any class that failed outside it (`misses.jsonl`). After 30 validations, about half a week at the sample's rate of some 55 a week, it goes to phase 2 when the share of test time it would have skipped, and the overhead, give at least 10 hours net per four weeks over Phase R, with no miss. A miss stops it and goes to the PM with the class and the change.
- **2. Select (one PR, admin merge).** Selection on every validation, the records, the re-run at the merge base, `--whole`, `--cut` and its check in `archive-upload.sh`, and the docs that describe them: `docs/testing.md`, `docs/janitor.md`'s revalidation, `docs/sprints.md`'s close and `docs/testflight.md`'s upload.

## The hub timing flakes (#902)

`others` is neither selected nor recorded, so its timing-bound hub tests (`HubWakeTests`, `HubNudgeTests`, `HubStreamTests`, red on three of the twelve finished runs in the kept logs on 2026-12-10, on diffs touching no hub code: the TopoMind and TopoLink xunit files of `5d2cfe05`, `7d19951d` and `70047d87`) run as now until #902 is fixed. Coverage slows the code it instruments and those tests fail on 5 s bounds under load, so `others`' package suites are not instrumented while #902 is open. `topo_unit` runs on a one-thread pool, so phase 1 watches for a class that turns flaky under coverage.

## Proof

- Suite: `ci-select-suites-test.sh` for each Phase R rule against fixture pairs (Review Focus 2); `ci-select-tests-test.sh` for every selection rule and fallback (3, 4); `validate-and-push-test.sh` for where selection runs, `--cut`, the record and the re-run at the merge base (1, 5, 6); `archive-upload-test.sh` and `hub-release-test.sh` for the cut's check and the drift gate (1); `cut-suspects-test.sh` (5); `ci-require-tests-test.sh` for the `selected` mode; `mac-suite-test.sh` for the drift gate in the shared preparation, recording, TopoMascot left out of it, shadow, misses and the lane's lists (1, 4, 7, 8).
- Simulator: phase 0's measurements, and phase 1's first recorded validation read class by class.
- No device box. Nothing here reaches the app on a phone: the observer is in the test bundles, and the profile's variable is set by the test runner and the UI tests' launch alone.

## Considered and not done

- **A nightly whole run on main.** Sam ruled it out: the whole run is the cut's.
- **Running XcodeGen and SwiftPM in `select`.** `vm-linux` has neither, `xcodegen dump`'s JSON is not stable in key order, and `swift package dump-package` embeds the checkout's absolute paths.
- **Matching a fixture to the classes that name it.** Tests read fixtures by stem through helpers, so a match by name selects too few.
- **Per-test traces.** Most `topo_ui` classes launch the app once per test anyway, and classes keep the bookkeeping small.
- **Selection inside the package suites.** They are about 2 minutes of `others`, and #902's tests live there.
- **One xcodebuild per class for `topo_unit`.** It needs no observer, but costs an install and a launch for each of its 192 classes (the kept bundles), far more than the run it replaces.
