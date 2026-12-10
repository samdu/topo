# Trace-based test selection inside the suites

`scripts/ci-select-suites.sh` chooses which suites a commit runs from the paths it changes. This plan picks the test classes inside a suite the same way. Each test class keeps a record of the source files it executed on its last full run (its trace). A draft push then runs the classes whose trace includes a changed file, plus an always-run list. The head a PR is marked ready at still runs every class. Phase 0 and phase 1 below decide whether skipping is switched on at all; nothing is skipped before then.

Every figure names its source. "The kept runs" are the 13 run directories under `/Users/buddy/Library/Logs/topo-validate` on 2026-12-10 (11 commits, all validated that day; the directory keeps the ten newest commits). One of them, `cfc76fe1`, was still running and is left out. One, `b16dc219`, has a genuine red `topo_unit` (6 failures) and is used for timings only. So the sample is one day of runs, not a month.

## Global Constraints

- `scripts/ci-select-suites.sh`: "It fails toward running, never toward skipping: no changed paths at all selects every suite, since an empty list is as likely a diff that could not be read as a change that touches nothing." Every fallback below runs more.
- `docs/testing.md`: "**Every test case passes: none is skipped and none is an expected failure.** `scripts/ci-require-tests.sh` reads the result bundle and fails a case whose result is `Skipped` or `Expected Failure` as it fails a red one, since neither proves what it names." A class left out by selection is not run at all (`-only-testing`). It is never marked skipped, and `ci-require-tests.sh` is told which classes were chosen.
- `docs/testing.md`: "A commit runs only the suites its paths need, chosen the same way in both places." The class list is computed once, by `validate-and-push.sh` on buddybox, and handed to whichever Mac runs the suite.
- `docs/testing.md`: "**`topo_unit` runs on a one-thread cooperative pool.** Its runner's environment carries `TEST_RUNNER_LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`". Recording keeps that environment.
- `docs/testing.md`: "Nothing runs the suites on main on a schedule". Reminder 13e8e285 assumed "the full lanes still run on main"; here they do not. So the full run that backstops selection is the PR's own ready head (*Fallback*), not a run on main.
- `docs/testing.md`: "**A merge that brought only what no suite reads carries the green result.**" A selected success carries as selected, never as full.
- `docs/testing.md`, `test`: it "requires a `success` under each context `select` said the PR needs, on the PR's head commit, and `local/real_ear` when the lane is not `fast`."
- CLAUDE.md: "A PR that changes `.github/`, `scripts/review-*` or `scripts/ci-select-*` validates itself, so the janitor never merges it: it needs an admin merge pinned to its reviewed head." Phase 2 changes `pr-validate.yaml` and adds `scripts/ci-select-tests.sh`, so it needs one.

## Review Focus

Each entry pins the failure mode to the test in the implementing PR that would catch it.

1. **A changed Swift file that no trace includes selects nothing.** Examples: a new file, a file of declarations only, code run only while the host app launches. The rule is to run the whole suite. Pin: `ci-select-tests-test.sh`, a case with one changed source absent from every trace, expecting `all`.
2. **A stale trace is used.** The trace set records the Xcode build, the simulator runtime and the hashes of `project.yml` and `Package.resolved`. Any mismatch selects all. Pin: one case per recorded field.
3. **A trace is recorded from a class that failed, skipped a test or was cut off by the bound.** It would be short. No trace is written for that class, and it runs next time. Pin: a fake result bundle with one failed class, after which that class has no trace.
4. **The selected list reaches only some suites.** `ci-require-tests.sh` would then fail a target that ran zero classes, or pass one that ran fewer than it was told to. Pin: `ci-require-tests-test.sh` gets a `selected` mode that requires every chosen class to have run and passed, and the always-run classes by name.
5. **A selected success is read as full.** This could happen in `test` on a ready PR, or in the carried-green rule. Pin: `validate-and-push-test.sh` checks that the status description says `selected`. The `test` job, pinned in `suite-gate-test.sh`, refuses a ready head whose statuses say `selected`.
6. **Shadow mode skips something.** In phase 1, `-only-testing` is never passed. Pin: `mac-suite-test.sh` with the shadow flag asserts the xcodebuild line carries no selection.
7. **A hole is not reported.** In phase 1, a class that fails in a full run but would not have been selected is a miss, and every miss is written to the run's log and to `misses.jsonl`. Pin: a fake run with one failing class outside the selection expects one miss line.

## Where the minutes are

| What | Figure | Source |
|---|---|---|
| `topo_unit` | 13–14 min on buddybox (17 min once on thicc-boi) | `local/topo_unit` status descriptions on the 11 commits |
| `topo_ui` | 19–20 min | `local/topo_ui` statuses |
| `others` | 15 min on buddybox, 16–19 min on thicc-boi (7 of the 8 `local/others` statuses posted) | `local/others` statuses |
| End to end, run start to statuses posted | 53–83 min, median 62 min (7 runs with all three suites, slot waits included) | run directory name (UTC start) against the statuses' `created_at` |
| `topo_unit` test execution | 766–783 s for 2,758–2,768 tests; the per-test durations sum to 748–762 s | `Topo-unit.xcresult` start and finish, and per-test durations (`xcresulttool get test-results`), 11 bundles |
| `topo_ui` test execution | 1,119–1,168 s for 63–64 tests; the durations sum to 1,098–1,144 s | `Topo-ui.xcresult`, 11 bundles |
| Package tests inside `others` | 1.8–2.4 min per run in all: TopoMind 44–59 s, TopoMascot 30–50 s, TopoProxy 17–19 s, TopoLink 9–14 s, the other three about 6 s together | each package log's "Test run with N tests … after X seconds" |

So the tests themselves are about 12.8 of `topo_unit`'s 13 minutes and about 19 of `topo_ui`'s 20, and they run one class at a time. Those 32 minutes run one after the other on buddybox's single slot, and they are the critical path. `others` mostly runs on a lent Mac alongside them, and its package tests are about 2 minutes of it.

The time is concentrated. In `topo_unit`, 21 of 192 classes are 80% of the time: `MascotGeometryTests` 126 s, `ConversationTests` 109 s, `MarkdownRenderTests` 61 s, `ConnectionsScreenshots` 40 s and `GuestVaultMountTests` 33 s lead. In `topo_ui`, 8 of 15 classes are 80%, led by `DraftRowTests` 175 s and `MicrophonePressTests` 147 s. These are medians over the 11 bundles, from per-test durations. Selection pays only when it leaves out some of those classes.

## What it would save

**Which validations can select at all.** The sample is the last 80 merged PRs, #754 to #900, merged 2026-11-13 to 2026-12-10, each run through the current `SUITE_RULES` (`gh pr list --state merged`, `ci-select-suites.sh`). Validations are counted as each PR's `local/topo_unit` statuses not described as `carried`, on all its commits (`gh api …/statuses`). Measured in validations:

| PR's diff | PRs | Validations that ran `topo_unit` | Can select inside the suites? |
|---|---|---|---|
| No product suite (harness or docs only) | 34 | 0 | nothing to save |
| A script the suites run (`mac-suite.sh`, the audio lane), no product code | 3 | 14 | no: always-run path |
| Product code plus such a script | 4 | 10 | no |
| Project, package manifest, plist or entitlements (`project.yml`, `project.pbxproj`, `Package.swift`, `Info.plist`) | 18 | 115 | no: always-run path |
| Swift sources and tests only | 18 | 69 | yes |
| Swift plus a package test fixture | 3 | 24 | yes, except that the fixture runs whole the suite that runs its package's tests (for #828, TopoUserland's, that is `topo_unit`) |
| **Total** | 80 | 232 | 93 eligible (40%) |

Half of all product validations change the project or a package manifest. Often that is a new file XcodeGen adds to `project.pbxproj`. They run everything under this plan; narrowing that rule is not part of this plan (*Considered and not done*).

**How much of an eligible validation is skipped.** For the app bundles this is not measured yet, and phase 1 measures it. Real traces exist for three packages, recorded outside the tree. Each of TopoMind's 23, TopoCore's 33 and TopoLink's 12 suites was run alone with `swift test --enable-code-coverage --filter`, and `llvm-cov export` gave the files each one executed. A suite's trace covers 5–45% of its own package's sources, with a median of about 23%. The eligible PRs were then replayed against these traces, using today's traces against older diffs, so the replay is approximate. Most of the 21 PRs touch none of the three packages. Of those that do with every changed file traced, TopoMind would run 0%, 0%, 7%, 65% and 100% of its suite time (#894, #764, #833, #780, #831), TopoCore 0–11% (#764, #825, #835, #894) and TopoLink 0–100%. The app bundles host the whole app and launch it, so their traces are likely wider than a package's. For `topo_ui`, every class launches the app, and selection is expected to be coarse.

**The bound, in slot time per four weeks.** Each eligible draft validation runs about 32 minutes of tests. The head each PR is marked ready at runs in full (*Fallback*), which leaves about 74 of the 93 eligible validations to select (93 less at least one ready head for each of the 19 eligible PRs that ran `topo_unit`). If selection skips a fraction *f* of the 32 minutes:

| *f* | per eligible validation | per four weeks (74 validations) |
|---|---|---|
| 0.25 | 8 min | 10 h |
| 0.5 | 16 min | 20 h |
| 0.75 | 24 min | 30 h |

That is slot time on buddybox, where every run queues. A single draft push saves *f* × 32 minutes off a median 62-minute validation. Phase 1 finds *f*. The go-ahead to skip anything is *f* ≥ 0.3 at the median over at least 30 eligible validations, with no miss (Review Focus 7). Below that, the item stops at phase 1 and the recording is removed.

## How a trace is recorded

**What it is.** One file per test class (an XCTest class, `Target/Class` as `-only-testing` takes it), listing the repository paths of every Swift file with at least one executed line while that class ran. It records files only, without lines or functions: a change is a path. The set lives under `~/Library/Caches/topo-validate/traces/<sha>/` on buddybox and holds one file per class plus `set.json`. `set.json` records the commit and its tree, the Xcode build, the simulator runtime, the hashes of `project.yml` and `Package.resolved`, the lane, and the classes that ran and passed. The twenty newest sets are kept.

**What the platform gives.** Xcode has `xcodebuild -enableCodeCoverage YES` and `xccov`, which report coverage for a whole test action. It has `-only-testing` and `-skip-testing` to choose classes. Neither attributes coverage to a test. SwiftPM has `--enable-code-coverage` and `--filter`, also per run. So coverage comes from the platform, and the attribution to a class is Topo's own.

**`topo_unit` (XCTest, app-hosted).** The suite is built with `-enableCodeCoverage YES`. A test observer (`XCTestObservation`) in the test bundle does two things. At `testSuiteWillStart` for each class, it resets the profile counters with `__llvm_profile_reset_counters` from LLVM's profile runtime. At `testSuiteDidFinish`, it writes them to that class's own file with `__llvm_profile_set_filename` and `__llvm_profile_write_file`. Because counters reset at each class's start, the host app's launch is charged to no class. The launch is written once, before the first class, as `launch`; a change to a file only it executed falls under Review Focus 1. Spike (phase 0): whether the app image and the test bundle each carry their own copy of the runtime, and so whether each image's copy has to be called through `dlsym` on that image. Each class's profiles are merged with `llvm-profdata` and turned into a file list with `llvm-cov export -summary-only` against both images. That runs after the suite, off the slot.

**`topo_ui` (XCUITest).** A UI test drives a separate app process, launched through `TopoLaunch` (`Tests/ClientUI/TopoLaunch.swift`). In a recording run, that launch sets `LLVM_PROFILE_FILE` to the class's own path with the `%c` continuous mode, so the counters are on disk as they change. The class's trace is everything its launches executed, plus its own test file. Spike (phase 0): whether continuous mode holds for this app on the simulator through XCUITest's terminate. If it does not, recording falls back to one app process per class written at its normal exit, and `topo_ui` gets no selection until one works.

**When it is recorded.** On every validation that runs a whole suite on buddybox: the 60% that change an always-run path, and every ready head. That means no extra runs. The cost is the instrumented build's own DerivedData and coverage's overhead on those runs. Phase 0 measures that overhead on the five heaviest `topo_unit` classes, about 5.5 minutes, with and without coverage, under `validate-and-push.sh --hold --limit 15m`. If coverage adds more than 10% to a run, recording moves to every fifth full run. A lent Mac runs the chosen list and records nothing.

**Packages are not in scope.** Package tests are about 2 minutes of `others`, which mostly runs on a lent Mac and off the critical path. The hub's timing-bound tests are there too (#902, below).

## How a push selects

`scripts/ci-select-tests.sh` takes the commit and returns, per suite, `all` or a list of classes with a one-line reason. `validate-and-push.sh` posts the reason with the status, the way it posts `select`'s reason today.

1. It takes the kept trace set whose tree differs least from the commit's tree, counted in product paths, newest first on a tie. Neither ancestry nor the PR it came from matters: a set recorded on another branch only adds that branch's paths to the diff, and so runs more. The diff is `git diff --no-renames --name-only <trace tree> <commit>`.
2. **Always-run paths** select the whole suite: any changed path that `SUITE_RULES` sends to a product suite and that is not a `.swift` file under `Apps/`, `Packages/*/Sources/`, `Tests/Client/` or `Tests/ClientUI/`. That covers `project.yml`, `Topo.xcodeproj/*`, `Package.swift`, `Package.resolved`, `Info.plist`, entitlements, `Apps/**/Resources/*` and `models.json`, `THIRD-PARTY`, `patches/ish/*`, `Tests/Fixtures/*` and the other non-Swift files under `Tests/`, the suite's own scripts and `pr-validate.yaml`.
3. A changed Swift file in no class's trace, including `launch`, selects the whole suite.
4. Otherwise it selects every class whose trace includes a changed file. It adds every class with no trace in the set (new, renamed, failed or cut off last time), every class in a changed test file, and the always-run classes.
5. A class list that `-only-testing` cannot express, or more than half the suite's classes, runs the suite whole.

**The always-run classes.** These are classes whose verdict depends on the Mac rather than the tree, or that the lane's own checks need present:

- `topo_unit`: `SileroLoadTests` (the detector from the validation cache), `SmartTurnRealTests` on the full lane (`REAL_TURN_TEST`) and `AcknowledgementsTests` (it reads `THIRD-PARTY` and `patches/ish` by path; under 0.1 s).
- `topo_ui`: `MicrophonePressTests` (`MIC_CLASS`, 147 s): the audio lane's before and after checks and `local/real_ear` stand on it. `QuietLaneTests` (6 s): the quiet part's hold is proved there.

The list lives in the script with one line of reason each. A class that reads a file outside the build at run time is added to it when it lands.

## Fallback

- No trace set, a set that cannot be read, a `set.json` that names another Xcode, runtime, `project.yml` or `Package.resolved`, a diff that cannot be read, or a trace tree no longer in the checkout: the suite runs whole, and the reason says which.
- **The ready head runs everything.** A draft push selects. A push to a ready PR, and `--suites`, `--lane` or `--full`, run whole. Before `gh pr ready`, an engineer whose newest statuses say `selected` runs `validate-and-push.sh --no-push --full`. `test` refuses a ready head whose statuses say `selected`, so the head that is reviewed and merged has passed every class. This backstop catches what traces cannot see: a new overload or extension that changes which code an unchanged call site reaches, and a test that depends on order.
- A carried status keeps its `selected` or `full`.

## Phases

0. **Spike (no PR).** Answer the two spike questions above. Measure coverage's overhead on the five heaviest `topo_unit` classes, and record one trace set by hand to see how wide `launch` and a typical class are. If `launch` alone covers most app sources, *f* for `topo_unit` is near zero; the item stops there and says so to the PM.
1. **Shadow (one PR).** Record on full runs, compute the selection on every eligible run, and skip nothing. The log and the status description say "would run N of M classes, X of Y s". Each miss is logged (Review Focus 7). Go or no-go after 30 eligible validations, as in *What it would save*.
2. **Select (one PR, admin merge).** Pass `-only-testing` on draft pushes, with the `test` and `ci-require-tests.sh` changes above, and document it in `docs/testing.md`.

## The hub timing flakes (#902)

Three of the twelve finished runs had `others` red only on timing-bound hub tests in TopoMind and TopoLink (`HubNudgeTests`, `HubWakeTests`, `HubStreamTests`), all on diffs that touch no hub code: `5d2cfe05` and `7d19951d` first runs on thicc-boi, and `70047d87` on buddybox. That is from the TopoMind and TopoLink xunit files in those runs, and #902.

- This plan does not select or record in the package suites, so it changes nothing for those flakes. They keep landing on unrelated PRs until #902 is fixed.
- If package selection were added, the TopoMind and TopoLink traces above select no hub suite for `5d2cfe05`'s diff, which is `TopoCore/SurfaceWrites.swift`. One of the three reds would have been skipped. The other two diffs change `mac-suite.sh` and the workflow and run everything. Even so, the skip would hide the load sensitivity rather than fix it, and the ready head would still run those tests.
- Coverage slows the code under test, and these tests fail on 5 s bounds under load. So package suites are not instrumented on a gating run while #902 is open. In the throwaway recording all 68 suites exited 0 under coverage, but one suite ran at a time on an idle package build, which is not the load that fails them.
- The same applies inside `topo_unit`, which runs on a one-thread pool: phase 1's shadow runs show whether recording makes any class flaky before a recorded run is allowed to gate.

## Proof

- Suite: `ci-select-tests-test.sh` for every rule and fallback above (Review Focus 1, 2, 4). `ci-require-tests-test.sh` for the `selected` mode. `mac-suite-test.sh` and `validate-and-push-test.sh` for the shadow flag, the status descriptions and the ready refusal (5, 6, 7). A fake trace set built from a fake result bundle for the recording (3).
- Simulator: phase 0's measurements and one recorded set from a real `topo_unit` and `topo_ui` run, under `--hold`.
- No device box: nothing here reaches the app's behaviour on a phone. The observer and the launch variable exist only in the test bundle and in a debug launch.

## Considered and not done

- **Per-test rather than per-class traces.** Most `topo_ui` classes launch the app once per test anyway, and `-only-testing` by class keeps the bookkeeping small. Per-test traces are worth revisiting only if phase 1 shows classes as wide as the suite.
- **A narrower rule for `project.pbxproj`.** Treating a pbxproj change that only adds files as those files changing would bring most of the 115 build-config validations into reach. It is its own item once phase 1 has a figure.
- **Selection inside the package suites.** The traces work well there, but the package tests are about 2 minutes of a suite that runs off the critical path, and #902's tests live there.
- **One process per class for `topo_unit`** (an `xcodebuild test-without-building -only-testing:<class>` each). It needs no observer, but costs an app install and launch for each of 192 classes, which is far more than the run it replaces.
