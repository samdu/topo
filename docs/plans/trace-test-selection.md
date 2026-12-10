# Trace-based test selection inside the suites

`scripts/ci-select-suites.sh` chooses which suites a commit runs from the paths it changes. This plan picks the test classes inside `topo_unit` and `topo_ui` the same way. Each class keeps a record of the source files it executed on a recent whole run (its trace). A draft push then runs the classes whose trace includes a changed file, plus an always-run list, and posts the result under a context of its own that nothing gates on. Every head a PR is marked ready at, and every head the janitor validates, runs whole as it does today.

**What it would save, in one line:** on the last four weeks' PRs, the most it could have saved is about 11 hours of buddybox slot time, if selection had skipped every eligible test. The realistic figure is 3–6 hours, against a recording cost that has to be kept under an hour. Phase 0 and phase 1 measure both before anything is skipped.

Every figure names its source. "The kept runs" are the 13 run directories under `/Users/buddy/Library/Logs/topo-validate` on 2026-12-10: 11 commits, all validated that day, because the directory keeps only the ten newest commits. One, `cfc76fe1`, was still running and is left out. One, `b16dc219`, has a genuine red `topo_unit` (6 failures) and is used for timings only. Statuses were posted for 8 of the 11 commits; a red run on a commit that was never pushed posts none. So the timing sample is one day.

## Global Constraints

- `scripts/ci-select-suites.sh`: "It fails toward running, never toward skipping: no changed paths at all selects every suite, since an empty list is as likely a diff that could not be read as a change that touches nothing." Every fallback below runs more.
- `docs/testing.md`: "**Every test case passes: none is skipped and none is an expected failure.** `scripts/ci-require-tests.sh` reads the result bundle and fails a case whose result is `Skipped` or `Expected Failure` as it fails a red one, since neither proves what it names." A class that selection leaves out is not run at all (`-only-testing`). It is never marked skipped.
- `docs/testing.md`: "A commit runs only the suites its paths need, chosen the same way in both places." The class list is computed once, by `validate-and-push.sh` on buddybox, and handed to whichever Mac runs the suite.
- `docs/testing.md`: "**`topo_unit` runs on a one-thread cooperative pool.** Its runner's environment carries `TEST_RUNNER_LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`". Recording keeps that environment.
- `docs/testing.md`: "Nothing runs the suites on main on a schedule". Reminder 13e8e285 assumed "the full lanes still run on main". Here they do not, so the backstop for selection is a PR's own whole run at its ready head.
- `docs/testing.md`: "**A merge that brought only what no suite reads carries the green result.**"
- `docs/testing.md`, `test`: it "requires a `success` under each context `select` said the PR needs, on the PR's head commit, and `local/real_ear` when the lane is not `fast`."
- CLAUDE.md: "A PR that changes `.github/`, `scripts/review-*` or `scripts/ci-select-*` validates itself, so the janitor never merges it: it needs an admin merge pinned to its reviewed head." Phases 1 and 2 add `scripts/ci-select-tests.sh` and a `SUITE_RULES` line for it, so both need one.

## Review Focus

Each entry is pinned to the test in the implementing PR that would catch it.

1. **A selected result satisfies `test` or the carry.** A selected run posts `local/topo_unit_selected` and `local/topo_ui_selected`, never `local/topo_unit` or `local/topo_ui`. So `local/<suite>` success keeps meaning "every class ran", and nothing gates on the selected contexts. A head whose newest run was selected has no `local/<suite>` and its `test` is red. Pin: `validate-and-push-test.sh`, where a selected run posts only the selected context and the carry does not match it. Also `suite-gate-test.sh`: `test` reads no `_selected` context.
2. **A path that should run whole selects.** The cases are `--no-push` (the janitor's revalidation, `scripts/janitor.py`), `--suites`, `--lane`, a PR that is not a draft, and a PR state that cannot be read. Pin: `validate-and-push-test.sh`, one case each, expecting no class list.
3. **A changed Swift file that no trace includes selects nothing.** Examples: a new file, a file of declarations only, code run only by the host's launch. The rule is to run the suite whole. Pin: `ci-select-tests-test.sh`.
4. **A stale trace is used.** The set records the Xcode build, the simulator runtime, the lane and the hashes of `project.yml` and `Package.resolved`; a mismatch runs whole. Pin: `ci-select-tests-test.sh`, one case per field.
5. **A short trace is kept.** That covers a class that failed, skipped a test or was cut off by the bound. It also covers a trace exported from images other than the ones that ran: DerivedData rebuilt between the run and the export, which `llvm-cov` reports as nothing but a warning. Pin: `mac-suite-test.sh`, where a fake result bundle with one failed class leaves that class with no trace, and an export run against images copied at the end of the test action.
6. **Shadow mode skips something.** Pin: `mac-suite-test.sh`, where the shadow flag leaves the xcodebuild line with no class list.
7. **A miss is lost.** In shadow, a class that fails on a whole run but would not have been selected is written to the run's log and to `misses.jsonl`. Pin: `mac-suite-test.sh`, where a fake failing class outside the selection gives one miss line.
8. **The lane's own deselection is undone.** `SmartTurnRealTests` is deselected on the fast lane (`REAL_TURN_TEST`). The class list is intersected with what the lane runs before `-only-testing` is built, and `topo_ui`'s quiet part gets the list with `MIC_CLASS` taken out, replacing its `-only-testing:TopoUITests`. Pin: `mac-suite-test.sh`, for the fast lane and the quiet and mic parts.

## Where the minutes are

| What | Figure | Source |
|---|---|---|
| `topo_unit` | 13–14 min on buddybox, 17 min once on thicc-boi | `local/topo_unit` status descriptions on the 8 commits with statuses |
| `topo_ui` | 19–20 min on buddybox; once split, 19 min on thicc-boi + 4 on buddybox | `local/topo_ui` statuses |
| `others` | 15 min on buddybox, 16–19 min on thicc-boi | `local/others` statuses |
| End to end, from run start to statuses posted | 53–83 min, median 62 min, over the 7 runs that ran all three suites unsplit, slot waits included | run directory name (UTC start) against the statuses' `created_at` |
| `topo_unit` test execution | 766–783 s for 2,758–2,768 tests; the per-test durations sum to 748–762 s | `Topo-unit.xcresult` start and finish, and per-test durations (`xcresulttool get test-results`), 11 bundles |
| `topo_ui` test execution | 1,119–1,168 s for 63–64 tests; the durations sum to 1,098–1,144 s | `Topo-ui.xcresult`, 11 bundles |
| Package tests inside `others` | 1.8–2.4 min per run: TopoMind 44–59 s, TopoMascot 30–50 s, TopoProxy 17–19 s, TopoLink 9–14 s, the other three about 6 s together | each package log's "Test run with N tests … after X seconds" |

The tests themselves are about 12.8 of `topo_unit`'s 13 minutes and about 19 of `topo_ui`'s 20, run one class at a time. In the kept runs the suites ran in sequence: `topo_unit` and `topo_ui` on buddybox, then `others` on thicc-boi, which started 2–5 s after `Topo-ui.xcresult` was written (its `host.pid`) in all 9 runs that used it. thicc-boi refused `topo_unit` in 10 of the 11 finished runs (`refusal-thicc-boi`) because its session was locked.

The time is concentrated. In `topo_unit`, 21 of 192 classes are 80% of the time: `MascotGeometryTests` 126 s, `ConversationTests` 109 s, `MarkdownRenderTests` 61 s, `ConnectionsScreenshots` 40 s and `GuestVaultMountTests` 33 s lead. In `topo_ui`, 8 of 15 classes are 80%, led by `DraftRowTests` 175 s and `MicrophonePressTests` 147 s. These are medians over the 11 bundles. Selection pays only when it leaves out some of those classes.

## What it would save

**Which validations could select.** The PR sample is the last 80 merged PRs, #754 to #900, merged 2026-11-13 to 2026-12-10, each run through the current `SUITE_RULES` (`gh pr list --state merged`, `ci-select-suites.sh`). A validation is counted as a `local/topo_unit` status on any of a PR's commits that is not described as carried (`gh api …/commits/<sha>/statuses`). Runs that posted nothing are not counted, which undercounts slightly in this plan's favour.

| PR's diff | PRs | Validations that ran `topo_unit` |
|---|---|---|
| No product suite (harness or docs only) | 34 | 0 |
| A script the suites run (`mac-suite.sh`, the audio lane), no product code | 3 | 14 |
| Product code plus such a script | 4 | 10 |
| Project, package manifest, plist or entitlements | 18 | 105 |
| Swift sources and tests, with or without a package test fixture | 21 | 87 |
| **Total** | 80 | 216 |

The rules below decide what remains. Some of the 21 Swift PRs run whole anyway, because they change TopoUserland's tests or a fixture of theirs (`topo_unit` runs those), or a source that no iOS trace can include (TopoMind is linked only by the hub). Once those are counted, 14 PRs with 51 validations could select in both suites, and 3 PRs with 12 in `topo_ui` alone. This classification and the counts in this paragraph are from the pre-PR review's recount against the same rules.

**Only draft heads select.** The PR timelines show 41 `ready_for_review` transitions across the 21 PRs. By the same recount, of the 87 validations 10 ran while the PR was ready and 34 were of heads then marked ready. That leaves 43 intermediate draft runs, of which 18 could select in both suites and 5 in `topo_ui` alone. A run's start was taken as its status time less 60 minutes; ±30 minutes moves the 43 to between 43 and 45. A ready head is pushed whole directly (`--whole`), so it is not run twice.

**How much of an eligible run is skipped (*f*).** For the app bundles this has not been measured; phase 0 and phase 1 measure it. Real traces exist for three packages, recorded outside the tree: each of TopoMind's 23, TopoCore's 33 and TopoLink's 12 suites was run alone with `swift test --enable-code-coverage --filter`, and `llvm-cov export` listed the files it executed. A suite's trace covers 3–45% of its own package's sources, with a median of about 23%. Of the PRs that touch those packages, TopoMind's suites would have run 0%, 0%, 7%, 65% and 100% of their time (#894, #764, #833, #780, #831), TopoCore's 0–11% and TopoLink's 0–100%. The replay uses today's traces against older diffs, so it is approximate. The app bundles host and launch the whole app, so their traces are expected to be wider. Every `topo_ui` class launches the app, and its selection is expected to be coarse.

**The bound, in buddybox slot time per four weeks.** The ceiling is *f* = 1: 18 × 32 min + 5 × 19 min = 671 min, about 11 h.

| *f* | saved per four weeks |
|---|---|
| 0.3 | 3.4 h |
| 0.5 | 5.6 h |
| 1 | 11 h |

**What recording costs.** Coverage slows the run it instruments. At 10% on every whole run, about 190 runs × 32 min × 0.1, it would cost about 10 h per four weeks, which is the whole ceiling. So a trace set is recorded on one whole run in ten, about 20 per four weeks, or about 1 h at 10%. Each eligible run takes the nearest set, measured as the tree diff (rule 1 below). Sparser sets mean wider diffs and more classes selected, and phase 1 measures that too.

**Go or no-go.** After 30 eligible validations in shadow, the item goes to phase 2 if the measured *f* and the measured recording overhead give a net saving of at least 3 h per four weeks at that period's own counts, with no miss. Otherwise it stops at phase 1, the recording is removed, and the PM hears the figures.

The larger lever is the build-config row: 105 validations run whole because the project changed, often only to add a file. That is outside this plan (*Considered and not done*).

## How a trace is recorded

**What a trace is.** One file per test class, named `Target/Class` as `-only-testing` takes it. It lists the repository paths of every Swift file with at least one executed line while that class ran. It records files only, without lines or functions, because a change is a path.

**What the platform gives.** Xcode has `xcodebuild -enableCodeCoverage YES` and `xccov`, whose reports cover a test action per target, per file and per function. `-only-testing` and `-skip-testing` choose classes. Nothing attributes coverage to a test. SwiftPM has `--enable-code-coverage` and `--filter`, also per run. So coverage is the platform's and the attribution to a class is Topo's.

**`topo_unit`.** It is three XCTest bundles: TopoTests, hosted by the app, and TopoUserlandTests and TopoUserlandBrakeTests (`project.yml`). None imports Swift Testing. The recording run is built with `-enableCodeCoverage YES`. A test observer (`XCTestObservation`) in each bundle does two things for each class. At `testSuiteWillStart` it resets the profile counters with `__llvm_profile_reset_counters`, from LLVM's profile runtime. At `testSuiteDidFinish` it writes them to the class's own file with `__llvm_profile_set_filename` and `__llvm_profile_write_file`. What the host's launch runs before the first class is written once, as `launch`. The built app carries several instrumented images: `Topo`, `Topo.debug.dylib` and the embedded frameworks. Each may hold its own copy of the runtime and its own counters, and each copy would have to be reset and written; this is unverified and is phase 0's first question. Before the slot is let go, the profiles and copies of the images they came from go into the trace store. The images have to be copied because `llvm-cov` against a rebuilt binary drops files with only a warning. The export (`llvm-profdata merge`, `llvm-cov export -summary-only`) runs in the slot, after the suite, and its time counts in the recording cost.

**`topo_ui`.** A UI test drives a separate app process, launched through `TopoLaunch` (`Tests/ClientUI/TopoLaunch.swift`). In a recording run that launch sets `LLVM_PROFILE_FILE` to the class's directory with `%p%c`: one file per launch, kept current on disk by continuous mode. A class's trace is every launch's profile merged, plus its own test file. One file per class is not enough: with `%c` alone, a second launch overwrites the first. Whether continuous mode holds for this app on the simulator through XCUITest's terminate is phase 0's second question. If it does not, `topo_ui` gets no selection.

**Where and when.** Recording happens on buddybox only, on one whole run in ten of a suite. A lent Mac runs whatever it is handed and records nothing. Sets live in `~/Library/Caches/topo-validate/traces/<suite>/<sha>-<run start>/`, one set per suite and run. Each set is written under a temporary name and renamed when whole, with a `set.json` recording the commit, its tree, the Xcode build, the simulator runtime, the lane, the hashes of `project.yml` and `Package.resolved`, and the classes that ran and passed. The twenty newest sets per suite are kept, and a set still being written is never pruned (the same pid mark the logs use).

**The package suites are not in scope.** Package tests are about 2 minutes of `others`, and the hub's timing-bound tests live there (#902, below).

## How a push selects

`validate-and-push.sh` selects only on a push to a PR that the GitHub API says is a draft, and only for `topo_unit` and `topo_ui`. `--no-push`, `--suites`, `--lane`, `--whole`, a ready PR, a branch with no PR yet, or a state it cannot read: the suites run whole under their usual contexts. Otherwise `scripts/ci-select-tests.sh` returns, per suite, `whole` or a list of classes with a one-line reason. The reason goes in the run's log, and a short form (`N of M classes, set <sha>`) goes in the selected context's description.

1. **The set.** It takes the kept set for that suite whose tree differs least from the commit's in product paths, newest first on a tie. Ancestry does not matter: a set from another branch only adds that branch's paths to the diff, and so selects more. The diff is `git diff --no-renames --name-only <set tree> <commit>`. No set, a set that cannot be read, a `set.json` that differs in Xcode, runtime, lane, `project.yml` or `Package.resolved`, or a set tree no longer in the checkout: whole.
2. **Always-run paths.** A changed path that `SUITE_RULES` sends to this suite runs it whole unless it is a `.swift` file under `Apps/`, `Packages/*/Sources/`, `Tests/Client/` or `Tests/ClientUI/`. So `project.yml`, `Topo.xcodeproj/*`, `Package.swift`, `Package.resolved`, `Info.plist`, entitlements, resources and `models.json`, `THIRD-PARTY`, `patches/ish/*`, every non-Swift file under `Tests/` and `Packages/*/Tests/`, `Packages/TopoUserland/Tests/*`, the suite's own scripts and `pr-validate.yaml` all run it whole.
3. **Untraced Swift.** A changed Swift file that `SUITE_RULES` sends to this suite and that no trace in the set includes runs it whole. So does a changed file in `launch`, because the host's launch sets up the state every class runs in.
4. **Otherwise** it selects every class whose trace includes a changed file. It adds every class in a changed test file, every class the lane runs that has no trace in the set (new, renamed, failed or cut off last time), and the always-run classes. The list is then intersected with what the lane runs. For `topo_ui`'s quiet part, `MIC_CLASS` is taken out and the list replaces `-only-testing:TopoUITests`.
5. A list longer than half the suite's classes runs it whole.

**The always-run classes.** These are classes whose verdict depends on the Mac rather than the tree, or that the lane's own checks need present:

- `topo_unit`: `SileroLoadTests` (the detector from the validation cache); `SmartTurnRealTests` on the full lane only (`REAL_TURN_TEST`); and `AcknowledgementsTests` (it reads `THIRD-PARTY` from its bundle and `patches/ish` by path; under 0.1 s).
- `topo_ui`: `MicrophonePressTests` (`MIC_CLASS`, 147 s), which the audio lane's checks and `local/real_ear` stand on, and `QuietLaneTests` (6 s), which proves the quiet part's hold.

The list lives in the script with one line of reason per class. A class that reads a file outside the build at run time joins it in the PR that adds the class.

**What the selected run proves.** `ci-require-tests.sh` gets a `selected` mode: every chosen class ran and passed, the always-run classes by name, and the targets that had classes chosen. A selected run posts `local/topo_unit_selected` or `local/topo_ui_selected`. These are never required, never carried and never read by `test`.

## Fallback

- Every case in rules 1–3 runs the suite whole.
- **The ready head runs everything.** `test` still requires `local/topo_unit` and `local/topo_ui`, which only a whole run posts. A draft whose newest run was selected has a red `test` until a whole run is posted at its head. That costs nothing, because a draft gets no review. An engineer pushes the head it will mark ready with `--whole`. If it forgets, `validate-and-push.sh --no-push` at that head runs whole. The janitor's revalidation is a `--no-push`, so it always runs whole.
- This backstop catches what traces cannot see: a new overload or extension that changes which code an unchanged call site reaches, and a test that depends on order. It also catches a recording that attributed too little.

## Phases

0. **Spike (no PR, outside the tree).** Four questions:
   - whether each instrumented image needs its own reset and write;
   - whether `%p%c` survives XCUITest's terminate;
   - coverage's overhead on the three heaviest `topo_unit` classes, about 4.9 minutes of tests, run with coverage under `--hold --limit 15m` after a build outside the hold and compared with the medians in the kept runs;
   - how wide `launch` and a typical class trace are.

   If `launch` covers most of the app's sources, *f* for `topo_unit` is near zero. The item then stops and says so to the PM.
1. **Shadow (one PR, admin merge).** Record on one whole run in ten. Compute the selection on every eligible run, skip nothing, and log "would run N of M classes, X of Y s" and any miss. Go or no-go as in *What it would save*.
2. **Select (one PR, admin merge).** The selected contexts, `--whole`, the `selected` mode of `ci-require-tests.sh` and the documentation in `docs/testing.md`.

## The hub timing flakes (#902)

Three of the twelve finished runs had `others` red only on timing-bound hub tests, all on diffs that touch no hub code:

- `5d2cfe05`'s first run: `HubWakeTests` and `HubNudgeTests` in TopoMind, on thicc-boi;
- `7d19951d`'s first run: `HubNudgeTests` in TopoLink, on thicc-boi;
- `70047d87`: `HubStreamTests` in TopoMind, on buddybox.

The source is the TopoMind and TopoLink xunit files in those runs, and #902.

- This plan neither selects nor records inside `others`, so it changes nothing for them. They keep landing on unrelated PRs until #902 is fixed, and every ready head still runs them.
- Selection in the packages would not fix them either. On the traces above, `5d2cfe05`'s diff (`TopoCore/SurfaceWrites.swift`) selects no hub suite, so one of the three reds would have been skipped. The other two diffs change `mac-suite.sh` and the workflow, and run whole. The skip would hide the load sensitivity, not mend it.
- Coverage slows the code under test, and these tests fail on 5 s bounds under load. So no package suite is instrumented while #902 is open.
- The export runs inside the slot, so its `llvm-cov` load never lands under another suite.
- In the throwaway recording, all 68 package suites exited 0 under coverage. That was one suite at a time on an idle Mac, which is not the load that fails them.
- `topo_unit` runs on a one-thread pool, so phase 1's recorded runs are watched for any class that turns flaky. A recorded run gates like any other.

## Proof

- Suite: `ci-select-tests-test.sh` for every rule and fallback (Review Focus 3, 4). `validate-and-push-test.sh` for when to select and for the contexts (1, 2). `suite-gate-test.sh` for `test` reading no selected context (1). `ci-require-tests-test.sh` for the `selected` mode. `mac-suite-test.sh` for recording, shadow, misses and the lane's lists (5–8).
- Simulator: phase 0's measurements, and one recorded set from a real `topo_unit` and `topo_ui` run, under `--hold`.
- No device box. Nothing here reaches the app on a phone: the observer is in the test bundles, and the launch variable is set by the UI tests' launch alone.

## Considered and not done

- **A narrower rule for `project.pbxproj`.** A pbxproj change that only adds files could be treated as those files changing, which would bring much of the 105 build-config validations into reach. It is a separate item, best judged once phase 1 has a figure for *f*.
- **Per-test traces.** Most `topo_ui` classes launch the app once per test anyway, and `-only-testing` by class keeps the bookkeeping small.
- **Selection inside the package suites.** The traces work there, but the package tests are about 2 minutes, and #902's tests live there.
- **One xcodebuild per class for `topo_unit`** (`-only-testing:<class>`, coverage per run). It needs no observer, but costs an install and a launch for each of 192 classes, far more than the run it replaces.
- **Selecting on ready heads too, with a whole run on main after each merge.** That would make main's merge the backstop, but nothing runs on main today, and a regression found after a merge is found on the next PR's head instead of the one that caused it.
