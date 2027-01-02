#!/usr/bin/env bash
# Holds scripts/ci-select-suites.sh against the rules as .github/workflows/pr-validate.yaml declares
# them (the `SUITE_RULES` of the select job's `Choose the suites` step), against a list of the rules
# this test writes out for itself: the two lists are equal line for line and in order, since the
# first match wins, so a rule deleted, added or moved in the workflow fails here rather than
# silently changing what runs. Then each rule is exercised with a path under it, and the cases
# that matter by name — a documentation change runs nothing, a hub, watch, Womble, TopoMind
# change, the generated project or a product check runs `others` alone, a change to the harness alone (the janitor, the
# push script, the host switch, the selectors, the reviewer's scripts, a script no product suite
# runs, and their tests) runs `scripts` alone, a change to the app, a package the app links, the
# tests, the project, a guest patch, the workflow or a script a build or a product suite runs runs
# the three that cover the product, a path no rule names runs those three, `scripts` is never
# chosen beside `others`, every file in scripts/tests alone runs `scripts` alone, every other file
# in scripts/ has a rule or is one the test names as kept at the three — and every way the inputs can be
# missing runs those three or fails, never fewer. Then it
# runs the select step itself out of the workflow on a pull_request event in scratch repositories,
# a diff producer that fails among them, and the fetcher of yq present and absent. Then the paths
# read by their content (project.yml, a package's manifest, the pins, this workflow) in fixture pairs
# made from the repository's own files: for every rule that selects less, the case it narrows and a
# neighbouring case that still runs all three, and every way the reading can fail — no yq, a yq
# that exits non-zero, prints nothing or is not the pin, a file that does not parse, an anchor, a
# side missing — running all three. And no rule sends to fewer than the three a package or a
# directory the Topo scheme's targets link or compile (the TopoLink class, #909).
#
#   scripts/tests/ci-select-suites-test.sh
#   WORKFLOW=/path/to/other/pr-validate.yaml scripts/tests/ci-select-suites-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../ci-select-suites.sh"
workflow="${WORKFLOW:-$here/../../.github/workflows/pr-validate.yaml}"
[ -f "$workflow" ] || { echo "no workflow at $workflow" >&2; exit 2; }

rules="$(ruby -ryaml -e '
  w = YAML.load_file(ARGV[0])
  step = w.fetch("jobs").fetch("select").fetch("steps").find { |s| s["id"] == "suites" } or abort "no step with id suites in the select job"
  print step.fetch("env").fetch("SUITE_RULES")
' "$workflow")" || exit 2

# The rules as this test expects them, in order, written out here rather than read from the
# workflow, so a rule changed there is a difference here and not a rule that silently stops being
# tested.
expected=(
  '.github/workflows/pr-validate.yaml read'
  '.github/workflows/redraft.yaml scripts'
  '.github/* none'
  'Apps/TopoHub/* others'
  'Apps/TopoHubAgent/* others'
  'Apps/TopoTV/* none'
  'Apps/TopoWatch/* others'
  'Apps/TopoWatchWidgets/* others'
  'Apps/* all'
  'Packages/*/Package.swift read'
  'Packages/TopoMind/* others'
  'Packages/TopoUserland/Tests/* topo_unit'
  'Packages/*/Tests/* others'
  'Packages/* all'
  'Tests/Watch/* others'
  'Tests/Client/WidgetDocumentTests.swift topo_unit others'
  'Tests/Client/Widgets/* topo_unit topo_ui'
  'Tests/Client/* topo_unit'
  'Tests/ClientUI/* topo_ui scripts'
  'Tests/Fixtures/smartturn-mel-chirp.bin all'
  'Tests/Fixtures/hub-wire/* topo_unit topo_ui others'
  'Tests/Fixtures/* topo_unit topo_ui'
  'Tests/SimulatorSignIn/* others'
  'Tests/* all'
  'project.yml read'
  'Topo.xcodeproj/project.pbxproj others'
  'Topo.xcodeproj/xcshareddata/xcschemes/* others'
  'Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved read'
  'Womble/* others'
  '.claude/agents/buildbot.md scripts'
  'scripts/tests/buildbot-test.sh scripts'
  'docs/* none'
  '*.md none'
  '.claude/hooks/review-dispatch.py scripts'
  'scripts/tests/review-dispatch-test.sh scripts'
  '.claude/hooks/ledger-recall.py scripts'
  'scripts/tests/ledger-recall-test.sh scripts'
  '.claude/* none'
  'Distribution/TopoTest.xcconfig others'
  'Distribution/* none'
  'scripts/archive-upload.sh scripts'
  'scripts/plan-review.sh none'
  '.gitignore none'
  'scripts/janitor.py scripts'
  'scripts/tests/janitor* scripts'
  'scripts/validate-and-push.sh scripts'
  'scripts/tests/validate-and-push-test.sh scripts'
  'scripts/validate-host.sh scripts'
  'scripts/tests/validate-host-test.sh scripts'
  'scripts/ci-select-suites.sh scripts'
  'scripts/tests/ci-select-suites-test.sh scripts'
  'scripts/ci-select-lane.sh scripts'
  'scripts/tests/ci-select-lane-test.sh scripts'
  'scripts/fetch-yq.sh scripts'
  'scripts/tests/fetch-yq-test.sh scripts'
  'scripts/review-cap.sh scripts'
  'scripts/tests/review-cap-test.sh scripts'
  'scripts/review-carry.sh scripts'
  'scripts/tests/review-carry-test.sh scripts'
  'scripts/review-prompt.sh scripts'
  'scripts/review-redact.py scripts'
  'scripts/tests/review-prompt-test.sh scripts'
  'scripts/hub-dev-build.sh scripts'
  'scripts/tests/hub-dev-build-test.sh scripts'
  'scripts/hub-release.sh scripts'
  'scripts/ed-public.swift scripts'
  'scripts/tests/hub-release-test.sh scripts'
  'scripts/hub-mind.sh scripts'
  'scripts/tests/hub-mind-test.sh scripts'
  'scripts/hub-preview-measure.sh topo_unit scripts'
  'scripts/tests/hub-preview-measure-test.sh scripts'
  'scripts/review-verdicts.sh scripts'
  'scripts/tests/review-verdict-test.sh scripts'
  'scripts/review-lib.sh scripts'
  'scripts/tests/review-doubles.sh scripts'
  'scripts/simulator-run.sh scripts'
  'scripts/tests/simulator-run-test.sh scripts'
  'scripts/tests/ci-audio-lane-test.sh scripts'
  'scripts/tests/ci-require-tests-test.sh scripts'
  'scripts/agent-simulator.sh scripts'
  'scripts/tests/agent-simulator-test.sh scripts'
  'scripts/tests/archive-upload-test.sh scripts'
  'scripts/asc-pem.sh scripts'
  'scripts/tests/asc-pem-test.sh scripts'
  'scripts/asc-key.sh scripts'
  'scripts/check-app-ids.sh scripts'
  'scripts/tests/check-app-ids-test.sh scripts'
  'scripts/check-identity.py others'
  'scripts/tests/check-identity-test.sh scripts'
  'scripts/tests/build-ish-test.sh scripts'
  'scripts/check-built-assets.sh others'
  'scripts/tests/check-built-assets-test.sh scripts'
  'scripts/check-built-plist.sh others'
  'scripts/tests/check-built-plist-test.sh scripts'
  'scripts/tests/fetch-phonon-test.sh scripts'
  'scripts/tests/mac-suite-test.sh scripts'
  'scripts/tests/maps-opens-nothing-test.sh scripts'
  'scripts/tests/widget-extension-layout-test.sh scripts'
  'scripts/tests/places-no-call-test.sh scripts'
  'scripts/model-manifest.sh others'
  'scripts/tests/model-manifest-test.sh scripts'
  'scripts/perf-run.sh scripts'
  'scripts/tests/perf-run-test.sh scripts'
  'scripts/phonon-bundles.sh scripts'
  'scripts/tests/phonon-bundles-test.sh scripts'
  'scripts/ear-bundle.sh scripts'
  'scripts/tests/ear-bundle-test.sh scripts'
  'scripts/smartturn-mel.py scripts'
  'scripts/vendor/whisper_features.py scripts'
  'scripts/tests/smartturn-mel-test.sh scripts'
  'scripts/tests/suite-gate-test.sh scripts'
  'scripts/tests/lib.sh scripts'
)

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

declared=()
while IFS= read -r line; do
  line="$(tr -s ' \t' ' ' <<<"$line" | sed 's/^ //; s/ $//')"
  [ -z "$line" ] || [ "${line:0:1}" = "#" ] || declared+=("$line")
done <<< "$rules"
if [ "$(printf '%s\n' "${declared[@]}")" = "$(printf '%s\n' "${expected[@]}")" ]; then
  echo "ok   the workflow's SUITE_RULES are the ${#expected[@]} rules this test expects, in order"
else
  fail "the workflow's SUITE_RULES differ from this test's: $(diff <(printf '%s\n' "${expected[@]}") <(printf '%s\n' "${declared[@]}"))"
fi

# selects <topo_unit> <topo_ui> <others> <case> <paths, one per line> [scripts] — runs the
# script with the workflow's rules. Each flag is `true` or `false`; `scripts` is `false` unless
# a sixth argument says otherwise.
selects() {
  local unit="$1" ui="$2" others="$3" name="$4" paths="$5" scripts="${6:-false}" out status got
  out="$(printf '%s' "$paths" | SUITE_RULES="$rules" "$script" 2>&1)" && status=0 || status=$?
  got="$(sed -n 's/^topo_unit=//p' <<<"$out") $(sed -n 's/^topo_ui=//p' <<<"$out") $(sed -n 's/^others=//p' <<<"$out") $(sed -n 's/^scripts=//p' <<<"$out")"
  if [ "$status" != 0 ] || [ "$got" != "$unit $ui $others $scripts" ]; then
    fail "$name: wanted topo_unit topo_ui others scripts = $unit $ui $others $scripts, got exit $status: $out"
  elif ! grep -q '^reason=.' <<<"$out"; then
    fail "$name: no reason line: $out"
  else
    echo "ok   $name → $got ($(sed -n 's/^reason=//p' <<<"$out"))"
  fi
}

# Each rule with a path under it, alone: the suites it names.
for rule in "${expected[@]}"; do
  glob="${rule%% *}"; want=" ${rule#* } "
  example="${glob//\*/Nested/Example.swift}"
  case "$want" in
    " all ") selects true true true "$glob alone ($example)" "$example"$'\n' ;;
    # Read by its content, which paths on stdin do not carry: every suite (the pairs below judge it).
    " read ") selects true true true "$glob alone, with no commits to read it at ($example)" "$example"$'\n' ;;
    " none ") selects false false false "$glob alone ($example)" "$example"$'\n' ;;
    " scripts ") selects false false false "$glob alone ($example)" "$example"$'\n' true ;;
    *)
      flags=()
      for suite in topo_unit topo_ui others; do
        case "$want" in *" $suite "*) flags+=(true) ;; *) flags+=(false) ;; esac
      done
      case "$want" in *" scripts "*) flags+=(true) ;; *) flags+=(false) ;; esac
      selects "${flags[0]}" "${flags[1]}" "${flags[2]}" "$glob alone ($example)" "$example"$'\n' "${flags[3]}" ;;
  esac
done

# Nothing: documentation, the other workflows, tooling no suite covers.
selects false false false "documentation and root markdown" $'docs/design.md\nREADME.md\nCLAUDE.md\nDesign/README.md\n'
selects false false false "the automerge workflow" $'.github/workflows/automerge.yaml\n'
selects false false false "the TV's own folder, which no suite builds" $'Apps/TopoTV/TVRootView.swift\nApps/TopoTV/TopoTVApp.swift\n'
# Its script runs in review-prompt-test.sh, which `scripts` runs.
selects false false false "the redraft workflow" $'.github/workflows/redraft.yaml\n' true
selects false false false "agent hooks and the plan review and TestFlight configuration" $'.claude/settings.json\nscripts/plan-review.sh\nDistribution/ExportOptions.plist\n'

# `others` alone: what only the hub, watch, Womble and TopoMind compile.
selects false false true "TopoMind, which only the hub links" $'Packages/TopoMind/Sources/TopoMind/HubMind.swift\ndocs/hub.md\n'
selects false false true "TopoMind's tests" $'Packages/TopoMind/Tests/TopoMindTests/HubStreamTests.swift\n'
selects false false true "the hub's launch agent" $'Apps/TopoHubAgent/zone.hexagon.topo.hub.agent.plist\n'
selects false false true "the hub's entitlements and Info.plist" $'Apps/TopoHub/TopoHub.entitlements\nApps/TopoHub/Info.plist\n'
selects false false true "the simulator's sign-in, which others compiles" $'Tests/SimulatorSignIn/SignInTests.swift\n'
selects false false true "the generated project, which the drift gate holds to project.yml" $'Topo.xcodeproj/project.pbxproj\n'
selects false false true "a generated scheme" $'Topo.xcodeproj/xcshareddata/xcschemes/Topo.xcscheme\n'
selects false false true "the hub and the watch" $'Apps/TopoHub/HubApp.swift\nApps/TopoWatch/WatchApp.swift\n'
selects false false true "the watch's widgets and its suite" $'Apps/TopoWatchWidgets/Info.plist\nApps/TopoWatch/WatchSurfaces.swift\nTests/Watch/WatchCueTests.swift\n'
selects false false true "Womble, its README and its web page included" $'Womble/Sources/App/AppDelegate.swift\nWomble/README.md\nWomble/Web/index.html\n'

# `scripts` alone: the harness, whose own tests fake everything it touches.
selects false false false "the janitor and its test" $'scripts/janitor.py\nscripts/tests/janitor_test.py\nscripts/tests/janitor-test.sh\ndocs/janitor.md\n' true
selects false false false "the push script and its test" $'scripts/validate-and-push.sh\nscripts/tests/validate-and-push-test.sh\n' true
selects false false false "the host switch and its test" $'scripts/validate-host.sh\nscripts/tests/validate-host-test.sh\n' true
selects false false false "the selectors and their tests" $'scripts/ci-select-suites.sh\nscripts/ci-select-lane.sh\nscripts/tests/ci-select-suites-test.sh\nscripts/tests/ci-select-lane-test.sh\n' true
selects false false false "the reviewer's scripts and their tests" $'scripts/review-cap.sh\nscripts/review-prompt.sh\nscripts/review-redact.py\nscripts/review-verdicts.sh\nscripts/tests/review-cap-test.sh\nscripts/tests/review-prompt-test.sh\nscripts/tests/review-verdict-test.sh\n' true
# The simulator run's and the audio lane's tests fake their whole world, so a change to a test
# alone is the harness's. The audio lane is what topo_ui runs on; the simulator run is run by
# hand and by the talk lane, which no PR suite is, so its test is all that proves it.
selects false false false "the simulator run's and the audio lane's tests alone" $'scripts/tests/simulator-run-test.sh\nscripts/tests/ci-audio-lane-test.sh\n' true
selects false false false "the simulator run's script beside its test" $'scripts/simulator-run.sh\nscripts/tests/simulator-run-test.sh\n' true
selects false false false "the agent's simulator reservation, which only its test runs" $'scripts/agent-simulator.sh\n' true
selects false false false "the TestFlight upload, which only its test runs" $'scripts/archive-upload.sh\n' true
# The product checks run in `others` alone, on the builds it makes, beside their own tests.
selects false false true "a product check alone" $'scripts/check-built-plist.sh\n'
selects false false true "a product check beside its test" $'scripts/check-built-assets.sh\nscripts/tests/check-built-assets-test.sh\n'
selects true true true "the manifest's script beside the manifest the app bundles" $'scripts/model-manifest.sh\nApps/Topo/Resources/models.json\n'
selects false false false "the suite gate's test alone" $'scripts/tests/ci-require-tests-test.sh\n' true
selects true true true "the suite gate beside its test" $'scripts/ci-require-tests.sh\nscripts/tests/ci-require-tests-test.sh\n'
selects false false false "a build script's test alone" $'scripts/tests/build-ish-test.sh\n' true
selects true true true "the build script beside its test" $'scripts/build-ish.sh\nscripts/tests/build-ish-test.sh\n'
selects true true true "the audio lane's script beside its test" $'scripts/ci-audio-lane.sh\nscripts/tests/ci-audio-lane-test.sh\n'
# Every file in scripts/tests, alone, is the harness's: each is a script test the scripts suite
# runs, or a helper only they read, so a test added with no rule falls to no rule and fails here.
tests_in_dir=0
for file in "$here"/*; do
  [ -f "$file" ] || continue
  tests_in_dir=$((tests_in_dir + 1))
  selects false false false "scripts/tests/${file##*/} alone, a file in scripts/tests" "scripts/tests/${file##*/}"$'\n' true
done
[ "$tests_in_dir" -gt 0 ] || fail "no file found in $here to hold to a rule"
# Every other file git has in scripts/ is named by a rule, or is one the product suites run and so is
# left to the three on purpose: these, which a build, a product suite or its lane runs. A script
# added with neither falls to no rule and fails here.
kept_at_three=(
  build-ish.sh ci-audio-feeder.swift ci-audio-lane.sh ci-audio-meter.swift ci-require-tests.sh
  ear-bundle.json embed-bundles.sh fetch-ear-models.sh fetch-phonon.sh fetch-pinned.sh mac-suite.sh secret-env.sh
)
scripts_in_dir=0
while IFS= read -r relative; do
  scripts_in_dir=$((scripts_in_dir + 1))
  out="$(printf '%s\n' "$relative" | SUITE_RULES="$rules" "$script" 2>&1)"
  if [[ " ${kept_at_three[*]} " == *" ${relative#scripts/} "* ]]; then
    selects true true true "$relative alone, a script the product suites run" "$relative"$'\n'
  elif grep -q '(no rule)' <<<"$out"; then
    fail "$relative falls to no rule: give it the suite that tests it, or add it to kept_at_three"
  fi
done < <(git -C "$here/../.." ls-files -- scripts ':!scripts/tests')
[ "$scripts_in_dir" -gt 0 ] || fail "no file found in scripts/ to hold to a rule"

# Everything: the app, what it links, the tests, the project, and the CI itself.
selects true true true "the app's client code" $'Apps/Client/SettingsView.swift\n'
selects true true true "the shared code" $'Apps/Shared/LookDocument.swift\n'
selects true true true "the widgets, which the phone and the watch both build" $'Apps/Widgets/TopoMoment.swift\n'
selects true true true "the iOS target's glue" $'Apps/Topo/TopoApp.swift\n'
selects true true true "a markdown file the app bundles" $'Apps/Topo/Resources/skill.md\n'
for package in TopoAuth TopoCore TopoLink TopoMascot TopoProxy TopoTurn TopoUserland; do
  selects true true true "$package, which the app links" "Packages/$package/Sources/$package/File.swift"$'\n'
done
selects true true true "the talk suite, which no PR suite runs" $'Tests/ClientTalk/TalkTests.swift\n'
selects true true true "the project, with no commits to read it at" $'project.yml\n'
selects true true true "the generated project beside the app" $'Topo.xcodeproj/project.pbxproj\nApps/Client/Ear.swift\n'
selects true true true "the resolved packages, with no commits to read them at" $'Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved\n'
selects true true true "the project's other files" $'Topo.xcodeproj/project.xcworkspace/contents.xcworkspacedata\n'
selects true true true "the app's entitlements and Info.plist" $'Apps/Topo.entitlements\nApps/Topo/Info.plist\n'
selects true true true "the talk suite beside the sign-in" $'Tests/SimulatorSignIn/SignInTests.swift\nTests/ClientTalk/TalkTests.swift\n'
selects true true true "the hub-to-phone fixture, which both sides' tests read" $'Tests/Fixtures/hub-wire/reply.jsonl\n'
selects true true true "a guest patch" $'patches/ish/0004-guest-mount-real-refused.patch\n'
selects true true true "the bundled licences" $'THIRD-PARTY\nLICENSE\n'
selects true true true "the icon the targets bundle" $'Design/topo-mark.svg\n'
selects true true true "this workflow, with no commits to read it at" $'.github/workflows/pr-validate.yaml\n'
selects true true true "the Mac suites' script" $'scripts/mac-suite.sh\n'
selects true true true "the audio lane's script" $'scripts/ci-audio-lane.sh\n'
selects true true true "the script that reads the suites' results" $'scripts/ci-require-tests.sh\n'
selects false false false "a script's test, which the scripts suite runs" $'scripts/tests/suite-gate-test.sh\n' true
selects false false false "the script tests' shared helpers" $'scripts/tests/lib.sh\n' true
selects true true true "a build script" $'scripts/build-ish.sh\n'
selects true true true "a path no rule names" $'Somewhere/New.swift\n'

# A test file alone: only the suites that compile or load it.
selects true false false "the unit tests" $'Tests/Client/LookToolTests.swift\n'
selects false true false "the UI tests, and the scripts' test that scans them" $'Tests/ClientUI/MicrophonePressTests.swift\n' true
selects true false true "the widget document's tests, which the watch's suite compiles too" $'Tests/Client/WidgetDocumentTests.swift\n'
selects true true false "a widget's layout, which the UI tests take as a resource" $'Tests/Client/Widgets/systemSmall.json\n'
selects true true false "a widget's reference image" $'Tests/Client/Widgets/References/systemSmall.png\n'
selects true true false "the licence texts, which both iOS suites bundle" $'Tests/Fixtures/licences/MIT.txt\n'
selects true true false "the ear's fixture" $'Tests/Fixtures/purple-elephants.wav\n'
selects true true true "the Smart Turn chirp, which a script's test reads" $'Tests/Fixtures/smartturn-mel-chirp.bin\n'
selects false false true "a package's tests" $'Packages/TopoCore/Tests/TopoCoreTests/TurnLogTests.swift\n'
selects true false false "the guest's tests, which the Topo scheme runs" $'Packages/TopoUserland/Tests/TopoUserlandTests/RootfsTests.swift\n'
selects true true true "TopoCore's test double, which is source" $'Packages/TopoCore/Sources/TopoCoreTesting/HoldingDatabase.swift\n'
selects true true true "a package's manifest, with no commits to read it at" $'Packages/TopoCore/Package.swift\n'
selects true true false "the unit and UI tests together" $'Tests/Client/LookToolTests.swift\nTests/ClientUI/MicrophonePressTests.swift\n' true
selects true false true "the unit tests beside a package's" $'Tests/Client/LookToolTests.swift\nPackages/TopoProxy/Tests/TopoProxyTests/DNSForwarderTests.swift\n'
selects true true true "a test beside the app" $'Tests/Client/LookToolTests.swift\nApps/Client/Ear.swift\n'

# A union: each path's suites.
selects false false true "TopoMind beside documentation" $'docs/design.md\nPackages/TopoMind/Sources/TopoMind/HubMind.swift\n'
selects true true true "Womble beside the app" $'Womble/Sources/App/AppDelegate.swift\nApps/Client/Ear.swift\n'
# `others` runs the scripts' tests, so `scripts` is never chosen beside it.
selects false false true "the push script beside the hub" $'scripts/validate-and-push.sh\nApps/TopoHub/HubApp.swift\n'
selects true true true "the push script beside the app" $'scripts/validate-and-push.sh\nApps/Client/Ear.swift\n'
selects true true true "the push script beside the suites' script" $'scripts/validate-and-push.sh\nscripts/mac-suite.sh\n'
selects false false false "the push script beside documentation" $'scripts/validate-and-push.sh\ndocs/testing.md\n' true

# Nothing read: every suite, since an empty list is as likely a diff that failed.
selects true true true "no changed paths" ""

# A broken rule list exits 2 with no selection.
broken() {
  local name="$1" list="$2" out status
  out="$(printf 'docs/design.md\n' | SUITE_RULES="$list" "$script" 2>&1)" && status=0 || status=$?
  if [ "$status" = 2 ] && ! grep -q '=true\|=false' <<<"$out"; then
    echo "ok   $name exits 2 with no selection"
  else
    fail "$name: exit $status: $out"
  fi
}
broken "an empty SUITE_RULES" ""
broken "a rule naming no suite" $'docs/*\n'
broken "a rule naming a job that does not exist" $'docs/* topo_docs\n'
broken "a rule mixing all with a job" $'docs/* all others\n'

# The select step itself, extracted from the workflow and run in scratch repositories.
step_run="$(ruby -ryaml -e '
  w = YAML.load_file(ARGV[0])
  print w.fetch("jobs").fetch("select").fetch("steps").find { |s| s["id"] == "suites" }.fetch("run")
' "$workflow")" || exit 2
scratch="$(mktemp -d -t ci-select-suites-test)"
trap 'rm -rf "$scratch"' EXIT

# run_step <case> <repo> <expected "unit ui others scripts"> <expected reason pattern>
run_step() {
  local name="$1" repo="$2" want="$3" match="$4" out status got reason
  : > "$scratch/output"
  out="$(cd "$repo" && SUITE_RULES="$rules" \
    RUNNER_TEMP="$scratch" GITHUB_OUTPUT="$scratch/output" GITHUB_STEP_SUMMARY="$scratch/summary" \
    bash -eo pipefail -c "$step_run" 2>&1)" && status=0 || status=$?
  got="$(sed -n 's/^topo_unit=//p' "$scratch/output") $(sed -n 's/^topo_ui=//p' "$scratch/output") $(sed -n 's/^others=//p' "$scratch/output") $(sed -n 's/^scripts=//p' "$scratch/output")"
  reason="$(sed -n 's/^reason=//p' "$scratch/output")"
  if [ "$status" != 0 ] || [ "$got" != "$want" ] || ! grep -q -- "$match" <<<"$reason"; then
    fail "step, $name: wanted $want and a reason matching '$match', got exit $status, $got, reason=$reason: $out"
  elif ! grep -q "Suites: " <<<"$out"; then
    fail "step, $name: no Suites notice in the log: $out"
  else
    echo "ok   step, $name → $got ($reason)"
  fi
}

repo "$script" "$scratch/docs" docs/design.md README.md
run_step "a documentation change" "$scratch/docs" "false false false false" "none of the 2 changed paths needs a suite"
repo "$script" "$scratch/hub" Apps/TopoHub/HubApp.swift
run_step "a hub change" "$scratch/hub" "false false true false" "others for Apps/TopoHub/HubApp.swift"
repo "$script" "$scratch/app" Apps/Client/Ear.swift
run_step "an app change" "$scratch/app" "true true true false" "topo_unit, topo_ui, others for Apps/Client/Ear.swift"
repo "$script" "$scratch/harness" scripts/validate-and-push.sh scripts/tests/validate-and-push-test.sh
run_step "a harness change" "$scratch/harness" "false false false true" "scripts for scripts/"
repo "$script" "$scratch/shallow"
run_step "a diff producer that fails (no HEAD^1)" "$scratch/shallow" "true true true false" "changed paths are unknown"

# A rename out of the app: the source is the path that needs the suites.
repo "$script" "$scratch/rename" Apps/Client/Ear.swift
mkdir -p "$scratch/rename/docs"
git -C "$scratch/rename" mv Apps/Client/Ear.swift docs/Ear.swift
git -C "$scratch/rename" -c user.name=t -c user.email=t@t commit -qm rename
run_step "an app file renamed into docs" "$scratch/rename" "true true true false" "Apps/Client/Ear.swift"

# --- Read by content: fixture pairs made from the repository's own files -------------------------
# Each pair is a repository whose first commit holds this checkout's project.yml, workflow,
# manifests and pins, and whose second commit makes one edit; the selector runs over the two with
# the pinned yq, as the select step does. Each rule that selects less has its case and a neighbour
# that still runs all three, so a reader that cannot judge today's files fails here too.
yq_dir="${TOPO_YQ_DIR:-$HOME/Library/Caches/topo-validate/yq}"
if ! yq_real="$("$here/../fetch-yq.sh" "$yq_dir")"; then
  fail "yq could not be fetched into $yq_dir; the pairs below need it"
  yq_real=/nonexistent
fi
real="$here/../.."
pins=Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
unknown_pin='{"identity":"swift-collections","kind":"remoteSourceControl","location":"https://github.com/apple/swift-collections.git","state":{"revision":"0","version":"1.1.0"}}'
pairs=0

# Doubles for the yq the selector is given: one that answers the pin's version and then fails, one
# that answers it and prints nothing, and the real one answering another version.
mkdir -p "$scratch/yq"
printf '#!/bin/sh\ncase "$1" in --version) echo "yq (https://github.com/mikefarah/yq/) version v4.54.3" ;; *) exit 1 ;; esac\n' > "$scratch/yq/fails"
printf '#!/bin/sh\ncase "$1" in --version) echo "yq (https://github.com/mikefarah/yq/) version v4.54.3" ;; *) exit 0 ;; esac\n' > "$scratch/yq/silent"
printf '#!/bin/sh\ncase "$1" in --version) echo "yq (https://github.com/mikefarah/yq/) version v4.0.0" ;; *) exec "%s" "$@" ;; esac\n' "$yq_real" > "$scratch/yq/other"
printf '#!/bin/sh\ncase "$1" in --version) echo "yq (https://github.com/mikefarah/yq/) version v4.54.3" ;; *) echo "{not: [json" ;; esac\n' > "$scratch/yq/garbage"
printf '#!/bin/sh\ncase "$1" in --version) echo "yq (https://github.com/mikefarah/yq/) version v4.54.3" ;; *) echo '"'"'{"read":[1,"a"]}'"'"'; exit 1 ;; esac\n' > "$scratch/yq/lies"
printf '#!/bin/sh\nfor a; do last="$a"; done\nif [ -f "$last" ]; then "%s" "$@"; exit 1; fi\nexec "%s" "$@"\n' "$yq_real" "$yq_real" > "$scratch/yq/files-fail"
chmod +x "$scratch/yq/fails" "$scratch/yq/silent" "$scratch/yq/other" "$scratch/yq/garbage" "$scratch/yq/lies" "$scratch/yq/files-fail"

# pair <case> <want "unit ui others scripts"> <reason pattern> <edit> — the edit is a bash snippet run
# in the repository with YQ set to the real yq; YQ_GIVEN, when set, is the yq the selector is given.
pair() {
  local name="$1" want="$2" match="$3" change="$4" dir out status got reason
  pairs=$((pairs + 1))
  dir="$scratch/pair-$pairs"
  mkdir -p "$dir"
  # The archive is a file, not a pipe between the two tars: the reading tar stops at the end-of-archive
  # marker and closes the pipe, and a writer still flushing the padding after it fails with "Write
  # error", which pipefail makes the pair's.
  { (cd "$real" && git ls-files -z -- project.yml .github/workflows/pr-validate.yaml 'Packages/*/Package.swift' "$pins" | tar cf "$dir.tar" --null -T -) \
    && tar xf "$dir.tar" -C "$dir"; } || { fail "pair, $name: the fixture could not be made"; return; }
  git -C "$dir" init -q -b scratch
  git -C "$dir" config core.hooksPath /dev/null
  git -C "$dir" -c user.name=t -c user.email=t@t add -A
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm base
  (cd "$dir" && YQ="$yq_real" bash -euo pipefail -c "$change") || { fail "pair, $name: the edit failed"; return; }
  git -C "$dir" -c user.name=t -c user.email=t@t add -A
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm change >/dev/null || { fail "pair, $name: the edit changed nothing"; return; }
  out="$(cd "$dir" && YQ="${YQ_GIVEN-$yq_real}" SUITE_RULES="$rules" "$script" --git HEAD^1 HEAD 2>/dev/null)" && status=0 || status=$?
  got="$(sed -n 's/^topo_unit=//p' <<<"$out") $(sed -n 's/^topo_ui=//p' <<<"$out") $(sed -n 's/^others=//p' <<<"$out") $(sed -n 's/^scripts=//p' <<<"$out")"
  reason="$(sed -n 's/^reason=//p' <<<"$out")"
  if [ "$status" != 0 ] || [ "$got" != "$want" ] || ! grep -q -- "$match" <<<"$reason"; then
    fail "pair, $name: wanted $want and a reason matching '$match', got exit $status, $got, reason=$reason"
  else
    echo "ok   pair, $name → $got ($reason)"
  fi
}
ALL="true true true false"
OTHERS="false false true false"
NONE="false false false false"
SCRIPTS="false false false true"
yq_set() { printf '"$YQ" -i %q %q' "$1" "$2"; }  # yq_set <expression> <file> — an edit as a snippet

# project.yml: comments, layout and order are not a change.
pair "project.yml, a comment added" "$NONE" "none of the 1 changed paths" 'printf "# a comment\n" >> project.yml'
pair "project.yml, every mapping's keys reversed" "$NONE" "none of the 1 changed paths" \
  "$(yq_set '(.. | select(tag == "!!map")) |= (to_entries | reverse | from_entries)' project.yml)"
# A target the Topo scheme does not reach: others. Its neighbours, which it does reach, the three.
pair "project.yml, a setting of the hub" "$OTHERS" "target or scheme TopoHub" "$(yq_set '.targets.TopoHub.settings.base.TOPO_UPDATE_FEED = "x"' project.yml)"
pair "project.yml, the hub's setting with every key reversed" "$OTHERS" "target or scheme TopoHub" \
  "$(yq_set '.targets.TopoHub.settings.base.TOPO_UPDATE_FEED = "x" | (.. | select(tag == "!!map")) |= (to_entries | reverse | from_entries)' project.yml)"
pair "project.yml, the sign-in's target" "$OTHERS" "TopoSimulatorSignInTests" "$(yq_set '.targets.TopoSimulatorSignInTests.settings.base.X = "y"' project.yml)"
pair "project.yml, the TV's target" "$OTHERS" "TopoTV" "$(yq_set '.targets.TopoTV.settings.base.X = "y"' project.yml)"
pair "project.yml, the hub's scheme" "$OTHERS" "TopoHub" "$(yq_set '.schemes.TopoHub.run.config = "Debug"' project.yml)"
pair "project.yml, a new target nothing names" "$OTHERS" "TopoNew" "$(yq_set '.targets.TopoNew = {"type": "tool", "platform": "macOS", "sources": ["Apps/TopoNew"]}' project.yml)"
pair "project.yml, a setting of the app" "$ALL" "the target Topo," "$(yq_set '.targets.Topo.settings.base.X = "y"' project.yml)"
pair "project.yml, the unit tests' target" "$ALL" "the target TopoTests," "$(yq_set '.targets.TopoTests.settings.base.X = "y"' project.yml)"
pair "project.yml, the watch, which the app embeds" "$ALL" "the target TopoWatch," "$(yq_set '.targets.TopoWatch.settings.base.X = "y"' project.yml)"
pair "project.yml, the watch's widgets, which the watch embeds" "$ALL" "TopoWatchWidgets" "$(yq_set '.targets.TopoWatchWidgets.settings.base.X = "y"' project.yml)"
pair "project.yml, a new target the app depends on" "$ALL" "TopoNew" \
  "$(yq_set '.targets.TopoNew = {"type": "framework", "platform": "iOS"} | .targets.Topo.dependencies += [{"target": "TopoNew"}]' project.yml)"
pair "project.yml, a hub target the app comes to depend on" "$ALL" "the target Topo," "$(yq_set '.targets.Topo.dependencies += [{"target": "TopoHub"}]' project.yml)"
pair "project.yml, the Topo scheme" "$ALL" "the Topo scheme" "$(yq_set '.schemes.Topo.run.config = "Release"' project.yml)"
pair "project.yml, a project-wide setting" "$ALL" "project-wide key settings" "$(yq_set '.settings.base.X = "y"' project.yml)"
pair "project.yml, an option" "$ALL" "project-wide key options" "$(yq_set '.options.createIntermediateGroups = false' project.yml)"
pair "project.yml, an include" "$ALL" "uses include, templates" "$(yq_set '.include = ["other.yml"]' project.yml)"
pair "project.yml, a target given several platforms" "$ALL" "several platforms" "$(yq_set '.targets.TopoTV.platform = ["tvOS", "iOS"]' project.yml)"
# A scalar spelt differently is a difference: XcodeGen's reader may not agree that it is the same value.
pair "project.yml, a value of the unit tests' quoted" "$ALL" "the target TopoTests," \
  "$(yq_set '(.targets.TopoTests.settings.base."EXCLUDED_ARCHS[sdk=iphonesimulator*]") style="double"' project.yml)"
pair "project.yml, a version spelt 0.10 for 0.1" "$ALL" "project-wide key settings" "perl -0pi -e 's/MARKETING_VERSION: 0\.1\n/MARKETING_VERSION: 0.10\n/' project.yml"
# Packages: one only the hub names is others; one the app names, or one no target names, the three.
pair "project.yml, a package only the hub names" "$OTHERS" "package Sparkle" "$(yq_set '.packages.Sparkle.exactVersion = "9.9.9"' project.yml)"
pair "project.yml, a new package the hub alone names" "$OTHERS" "package TopoNew" \
  "$(yq_set '.packages.TopoNew = {"path": "Packages/TopoNew"} | .targets.TopoHub.dependencies += [{"package": "TopoNew"}]' project.yml)"
pair "project.yml, a package the app names" "$ALL" "the package FluidAudio" "$(yq_set '.packages.FluidAudio.exactVersion = "9.9.9"' project.yml)"
pair "project.yml, a package no target names" "$ALL" "the package TopoNew" "$(yq_set '.packages.TopoNew = {"path": "Packages/TopoNew"}' project.yml)"
# What cannot be judged: the three.
pair "project.yml, an anchor and an alias in a hub-only edit" "$ALL" "anchors, aliases or merge keys" \
  'printf "x-hub: &hub {a: 1}\nx-other: *hub\n" >> project.yml'
pair "project.yml, a merge key" "$ALL" "anchors, aliases or merge keys" 'printf "x-merged:\n  <<: {a: 1}\n" >> project.yml'
pair "project.yml, a second document" "$ALL" "more than one YAML document" 'printf -- "---\nname: Other\n" >> project.yml'
pair "project.yml, not YAML" "$ALL" "yq could not read it" 'printf "targets: [unclosed\n" >> project.yml'
pair "project.yml, not a mapping" "$ALL" "not one YAML mapping\|yq could not read it" 'printf -- "- a\n- b\n" > project.yml'
pair "project.yml, deleted" "$ALL" "not at the head commit" 'git rm -q project.yml'
pair "project.yml, the Topo scheme gone" "$ALL" "no Topo scheme" "$(yq_set 'del(.schemes.Topo)' project.yml)"
YQ_GIVEN="" pair "project.yml, a hub edit with no yq given" "$ALL" "no yq was given" "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
YQ_GIVEN="$scratch/yq/fails" pair "project.yml, a hub edit with a yq that exits non-zero" "$ALL" "does not read a line of YAML" "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
YQ_GIVEN="$scratch/yq/silent" pair "project.yml, a hub edit with a yq that prints nothing" "$ALL" "does not read a line of YAML" "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
YQ_GIVEN="$scratch/yq/other" pair "project.yml, a hub edit with a yq not at the pin" "$ALL" "is not v4.54.3" "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
YQ_GIVEN="$scratch/yq/silent" pair "project.yml, a comment with a yq that prints nothing (never equal by being empty)" "$ALL" "" 'printf "# a comment\n" >> project.yml'

# A package's manifest: comments are not a change; the tools-version directive is SwiftPM's and is.
pair "TopoCore's manifest, a comment line added" "$NONE" "none of the 1 changed paths" 'printf "// a comment\n" >> Packages/TopoCore/Package.swift'
pair "TopoCore's manifest, a trailing comment on a line of code" "$NONE" "none of the 1 changed paths" \
  'perl -0pi -e "s/^(let package = Package\()\$/\$1 \/\/ a trailing comment/m" Packages/TopoCore/Package.swift'
pair "TopoCore's manifest, its code" "$ALL" "the app links Packages/TopoCore" 'printf "let extra = 1\n" >> Packages/TopoCore/Package.swift'
pair "TopoCore's manifest, its tools-version directive" "$ALL" "the app links Packages/TopoCore" \
  'perl -pi -e "s/^\/\/ swift-tools-version:.*/\/\/ swift-tools-version: 9.9/ if \$. == 1" Packages/TopoCore/Package.swift'
pair "TopoMind's manifest, its tools-version directive" "$OTHERS" "no target the Topo scheme reaches links Packages/TopoMind" \
  'perl -pi -e "s/^\/\/ swift-tools-version:.*/\/\/ swift-tools-version: 9.9/ if \$. == 1" Packages/TopoMind/Package.swift'
pair "TopoMind's manifest, its code" "$OTHERS" "Packages/TopoMind" 'printf "let extra = 1\n" >> Packages/TopoMind/Package.swift'
pair "TopoMind's manifest, a comment" "$NONE" "none of the 1 changed paths" 'printf "// a comment\n" >> Packages/TopoMind/Package.swift'
pair "TopoLink's manifest, which the app links (#909)" "$ALL" "the app links Packages/TopoLink" 'printf "let extra = 1\n" >> Packages/TopoLink/Package.swift'
pair "TopoTurn's manifest, linked by the app" "$ALL" "the app links Packages/TopoTurn" 'printf "let extra = 1\n" >> Packages/TopoTurn/Package.swift'
pair "a manifest's // inside a string" "$ALL" "the app links Packages/TopoCore" \
  'printf "let u = \"https://a.example/x\"\n" >> Packages/TopoCore/Package.swift; git add -A; git -c user.name=t -c user.email=t@t commit -qm u; perl -pi -e "s/a\.example\/x/b.example\/x/" Packages/TopoCore/Package.swift'
pair "a manifest with a block comment: not judged" "$ALL" "holds a block comment" 'printf "/* a block comment */\n" >> Packages/TopoCore/Package.swift'
pair "a manifest with a multi-line string: not judged" "$ALL" "holds a block comment" 'printf "let s = \"\"\"\n// inside\n\"\"\"\n" >> Packages/TopoCore/Package.swift'
# A package the app reaches only through another's .package(path:), and one only the hub's reaches.
pair "a package linked only through TopoCore's .package(path:)" "$ALL" "the app links Packages/TopoDeep" \
  'mkdir -p Packages/TopoDeep && printf "// swift-tools-version: 6.0\nlet a = 1\n" > Packages/TopoDeep/Package.swift && perl -0pi -e "s/dependencies: \[/dependencies: [\n        .package(path: \"..\/TopoDeep\"),/" Packages/TopoCore/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm deep && printf "let b = 2\n" >> Packages/TopoDeep/Package.swift'
pair "a package only TopoMind's .package(path:) names" "$OTHERS" "no target the Topo scheme reaches links Packages/TopoDeep" \
  'mkdir -p Packages/TopoDeep && printf "// swift-tools-version: 6.0\nlet a = 1\n" > Packages/TopoDeep/Package.swift && perl -0pi -e "s/dependencies: \[/dependencies: [\n        .package(path: \"..\/TopoDeep\"),/" Packages/TopoMind/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm deep && printf "let b = 2\n" >> Packages/TopoDeep/Package.swift'
pair "a linked manifest with a .package(path:) that is not a literal" "$ALL" "not a plain literal" \
  'perl -0pi -e "s/\.package\(path: \"..\/TopoCore\"\)/.package(path: root + \"\/TopoCore\")/" Packages/TopoTurn/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm v && printf "let extra = 1\n" >> Packages/TopoMind/Package.swift'
pair "a new package's manifest" "$ALL" "not at the base commit" 'mkdir -p Packages/TopoNew && printf "// swift-tools-version: 6.0\n" > Packages/TopoNew/Package.swift'
pair "a manifest deleted" "$ALL" "not at the head commit" 'git rm -q Packages/TopoMind/Package.swift'
pair "a manifest that is not a package's own" "$ALL" "not a package's own manifest" \
  'mkdir -p Packages/TopoMind/Tests/Fixture && printf "// swift-tools-version: 6.0\n" > Packages/TopoMind/Tests/Fixture/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm f && printf "let a = 1\n" >> Packages/TopoMind/Tests/Fixture/Package.swift'

# The pins: originHash is not a change; a pin of the hub's alone is others; any other the three.
pin_edit() { printf 'jq %q %q > pins.json && mv pins.json %q' "$1" "$pins" "$pins"; }
pair "the pins' originHash alone" "$NONE" "none of the 1 changed paths" "$(pin_edit '.originHash = "0000"')"
pair "the hub's pin (Sparkle)" "$OTHERS" "sparkle-project/Sparkle, which only targets outside" "$(pin_edit '(.pins[] | select(.identity == "sparkle") | .state.version) = "9.9.9"')"
pair "the app's pin (FluidAudio)" "$ALL" "the app's" "$(pin_edit '(.pins[] | select(.identity == "fluidaudio") | .state.version) = "9.9.9"')"
pair "a pin project.yml names no package for" "$ALL" "names no package for" "$(pin_edit ".pins += [$unknown_pin]")"
pair "the hub's pin beside one project.yml does not name" "$ALL" "names no package for" "$(pin_edit "(.pins[] | select(.identity == \"sparkle\") | .state.version) = \"9.9.9\" | .pins += [$unknown_pin]")"
pair "the pins' format version" "$ALL" "changed outside its pins" "$(pin_edit '.version = 99')"
pair "pins that are not JSON" "$ALL" "not one JSON document" "printf 'not json\n' > $pins"
pair "pins with no list of pins" "$ALL" "not a list of pins" "printf '{}\n' > $pins"
pair "the pins deleted" "$ALL" "not at the head commit" "git rm -q $pins"

# The workflow: at least scripts. Its rule lists and review jobs are scripts; anything else the three.
pair "the workflow, a comment" "$SCRIPTS" "only comments, SUITE_RULES" 'printf "# a comment\n" >> .github/workflows/pr-validate.yaml'
pair "the workflow, a rule added to SUITE_RULES" "$SCRIPTS" "only comments, SUITE_RULES" \
  "$(yq_set '(.jobs.select.steps[] | select(.id == "suites") | .env.SUITE_RULES) |= ("Nothing/* none\n" + .)' .github/workflows/pr-validate.yaml)"
pair "the workflow, a path added to VOICE_PATHS" "$SCRIPTS" "only comments, SUITE_RULES" \
  "$(yq_set '(.jobs.select.steps[] | select(.id == "lane") | .env.VOICE_PATHS) |= (. + "Apps/Client/New.swift\n")' .github/workflows/pr-validate.yaml)"
pair "the workflow, a path added to PRESS_PATHS" "$SCRIPTS" "only comments, SUITE_RULES" \
  "$(yq_set '(.jobs.select.steps[] | select(.id == "lane") | .env.PRESS_PATHS) |= (. + "Apps/Client/New.swift\n")' .github/workflows/pr-validate.yaml)"
pair "the workflow, a review job" "$SCRIPTS" "the review jobs" "$(yq_set '.jobs.codex.timeout-minutes = 99' .github/workflows/pr-validate.yaml)"
pair "the workflow, the test job" "$ALL" "job test" "$(yq_set '.jobs.test.timeout-minutes = 99' .github/workflows/pr-validate.yaml)"
pair "the workflow, the select step's script" "$ALL" "job select" \
  "$(yq_set '(.jobs.select.steps[] | select(.id == "suites") | .run) |= (. + "true\n")' .github/workflows/pr-validate.yaml)"
pair "the workflow, the suites step renamed" "$ALL" "job select" \
  "$(yq_set '(.jobs.select.steps[] | select(.id == "suites") | .id) = "chosen"' .github/workflows/pr-validate.yaml)"
pair "the workflow, a job added" "$ALL" "job extra" "$(yq_set '.jobs.extra = {"runs-on": "vm-linux", "steps": [{"run": "true"}]}' .github/workflows/pr-validate.yaml)"
pair "the workflow, its triggers" "$ALL" "on" "$(yq_set '.on.pull_request.types += ["edited"]' .github/workflows/pr-validate.yaml)"
pair "the workflow, an anchor in a review job" "$ALL" "anchors, aliases or merge keys" \
  "$(yq_set '.jobs.codex.env.A = "x" | .jobs.codex.env.A anchor = "a"' .github/workflows/pr-validate.yaml)"
pair "the workflow, not YAML" "$ALL" "yq could not read it" 'printf "jobs: [unclosed\n" >> .github/workflows/pr-validate.yaml'
YQ_GIVEN="" pair "the workflow, a comment with no yq given" "$ALL" "no yq was given" 'printf "# a comment\n" >> .github/workflows/pr-validate.yaml'

# Several read paths: each judged, the most any asks for wins.
pair "the hub's setting beside the app's manifest" "$ALL" "the app links Packages/TopoCore" \
  "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml); printf 'let extra = 1\n' >> Packages/TopoCore/Package.swift"
pair "the hub's setting beside the hub's pin" "$OTHERS" "others for" \
  "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml); $(pin_edit '(.pins[] | select(.identity == "sparkle") | .state.version) = "9.9.9"')"
# What XcodeGen resolves past the targets as written: refused, whatever the edit.
pair "project.yml, a hub target the app reaches through a template" "$ALL" "uses include, templates" \
  "$(yq_set '.targetTemplates.T = {"dependencies": [{"target": "TopoHub"}]} | .targets.Topo.templates = ["T"]' project.yml) && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && $(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
pair "project.yml, a hub edit beside an include" "$ALL" "uses include, templates" \
  "printf 'targets: {}\n' > extra.yml && $(yq_set '.include = ["extra.yml"]' project.yml) && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && $(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
pair "project.yml, a hub edit beside an implicit framework" "$ALL" "uses include, templates" \
  "$(yq_set '.targets.Topo.dependencies += [{"framework": "TopoHub.framework", "implicit": true}]' project.yml) && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && $(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
pair "project.yml, the TV's target writing the app's Info.plist" "$ALL" "writes apps/topo/info.plist" "$(yq_set '.targets.TopoTV.info.path = "Apps/Topo/Info.plist"' project.yml)"
pair "project.yml, the TV's target writing a file in the app's sources" "$ALL" "writes apps/client/x.entitlements" "$(yq_set '.targets.TopoTV.entitlements.path = "Apps/Client/x.entitlements"' project.yml)"
# A link the readers cannot follow is refused rather than taken for no link.
pair "a comment inside a linked manifest's .package(path:)" "$ALL" "not a plain literal" \
  'perl -0pi -e "s/dependencies: \[/dependencies: [\n        .package( \/\/ the mind (hub only)\n            path: \"..\/TopoMind\"),/" Packages/TopoProxy/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && printf "let extra = 1\n" >> Packages/TopoMind/Package.swift'
pair "a space before the colon of a linked manifest's .package(path :)" "$ALL" "not a plain literal" \
  'perl -0pi -e "s/dependencies: \[/dependencies: [\n        .package(path : \"..\/TopoMind\"),/" Packages/TopoProxy/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && printf "let extra = 1\n" >> Packages/TopoMind/Package.swift'
pair "a linked package's path spelt with ./" "$ALL" "the app links Packages/TopoMascot" \
  "$(yq_set '.packages.TopoMascot.path = "Packages/./TopoMascot"' project.yml) && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && printf 'let extra = 1\n' >> Packages/TopoMascot/Package.swift"
pair "a linked package's path spelt in another case" "$ALL" "no Package.swift git has" \
  "$(yq_set '.packages.TopoMascot.path = "packages/topomascot"' project.yml) && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && printf 'let extra = 1\n' >> Packages/TopoMascot/Package.swift"
pair "the hub's pin, which a linked manifest also names" "$ALL" "the app's" \
  'perl -0pi -e "s/dependencies: \[/dependencies: [\n        .package(url: \"https:\/\/github.com\/sparkle-project\/Sparkle\", exact: \"2.10.1\"),/" Packages/TopoCore/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && '"$(pin_edit '(.pins[] | select(.identity == "sparkle") | .state.version) = "9.9.9"')"
# Text the comment stripping would misread is not judged: all three.
pair "a linked manifest's code after a lone carriage return" "$ALL" "holds a block comment" \
  'printf "let a = 1\r// comment\rlet b = 2\n" >> Packages/TopoCore/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && perl -pi -e "s/let b = 2/let b = 3/" Packages/TopoCore/Package.swift'
pair "a linked manifest's extended regex literal" "$ALL" "holds a block comment" \
  'printf "let r = #/\n  // foo\n/#\n" >> Packages/TopoCore/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && perl -pi -e "s/\/\/ foo/\/\/ bar/" Packages/TopoCore/Package.swift'
pair "an unlinked manifest's bare regex literal" "$ALL" "holds a block comment" 'printf "let r = /foo/\n" >> Packages/TopoMind/Package.swift'
pair "an unlinked manifest's regex literal holding a string" "$ALL" "holds a block comment" "printf 'let r = /\"x\"/\\n' >> Packages/TopoMind/Package.swift"
pair "an unlinked manifest's division" "$ALL" "holds a block comment" 'printf "let half = 4 / 2\n" >> Packages/TopoMind/Package.swift'
pair "an unlinked manifest's string holding slashes and a trailing comment, its neighbour" "false false true false" "TopoMind" 'printf "let u = \"a/b//c\" // d/e\n" >> Packages/TopoMind/Package.swift'
pair "a linked manifest's multi-line string" "$ALL" "holds a block comment" \
  'printf "let s = \"\"\"\n// inside\n\"\"\"\n" >> Packages/TopoCore/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && perl -pi -e "s/\/\/ inside/\/\/ outside/" Packages/TopoCore/Package.swift'
pair "a linked manifest's block comment" "$ALL" "holds a block comment" \
  'printf "/* a\n// b\n*/\n" >> Packages/TopoCore/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && perl -pi -e "s/^\/\/ b$/\/\/ c/" Packages/TopoCore/Package.swift'
YQ_GIVEN="$scratch/yq/garbage" pair "project.yml, a hub edit with a yq that prints garbage" "$ALL" "does not read a line of YAML" "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
YQ_GIVEN="" pair "TopoCore's manifest, a comment with no yq given" "$ALL" "no yq was given" 'printf "// a comment\n" >> Packages/TopoCore/Package.swift'
YQ_GIVEN="" pair "the pins' originHash alone with no yq given" "$ALL" "no yq was given" "$(pin_edit '.originHash = "0000"')"
pair "pins with a second JSON document after them" "$ALL" "not one JSON document" "printf '{}\n' >> $pins"
pair "project.yml, project references" "$ALL" "project references" "$(yq_set '.projectReferences.Other = {"path": "Other.xcodeproj"}' project.yml)"
pair "project.yml, scheme templates" "$ALL" "uses include, templates" "$(yq_set '.schemeTemplates.S = {"build": {"targets": {"TopoHub": "all"}}}' project.yml)"
pair "project.yml, a hub edit beside an aggregate target the Topo scheme builds" "$ALL" "aggregate targets" \
  "$(yq_set '.aggregateTargets.Group = {"targets": ["TopoHub"]} | .schemes.Topo.build.targets.Group = "all"' project.yml) && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && $(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
pair "project.yml, the TV's target writing ./Apps/Topo/Info.plist" "$ALL" "writes" "$(yq_set '.targets.TopoTV.info.path = "./Apps/Topo/Info.plist"' project.yml)"
pair "project.yml, the TV's target writing the app's plist through .. and another case" "$ALL" "writes" "$(yq_set '.targets.TopoTV.info.path = "Apps/TopoTV/../topo/Info.plist"' project.yml)"
pair "TopoMind's manifest, a block comment (not linked, still refused)" "$ALL" "holds a block comment" 'printf "/* a block comment */\n" >> Packages/TopoMind/Package.swift'
pair "TopoMind's manifest, a raw string (not linked, still refused)" "$ALL" "holds a block comment" 'printf "let s = #\"x\"#\n" >> Packages/TopoMind/Package.swift'
pair "a linked manifest's .package with a space before its parenthesis" "$ALL" "not a plain literal" \
  'perl -0pi -e "s/dependencies: \[/dependencies: [\n        .package (path: \"..\/TopoMind\"),/" Packages/TopoProxy/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && printf "let extra = 1\n" >> Packages/TopoMind/Package.swift'
pair "a linked manifest's .package path outside the repository" "$ALL" "not a plain literal" \
  'perl -0pi -e "s/dependencies: \[/dependencies: [\n        .package(path: \"..\/..\/..\/Elsewhere\"),/" Packages/TopoProxy/Package.swift && git add -A && git -c user.name=t -c user.email=t@t commit -qm base2 && printf "let extra = 1\n" >> Packages/TopoMind/Package.swift'
YQ_GIVEN="$scratch/yq/fails" pair "TopoCore's manifest, a comment with the fails yq" "$ALL" "does not read a line of YAML" 'printf "// a comment\n" >> Packages/TopoCore/Package.swift'
YQ_GIVEN="$scratch/yq/fails" pair "the pins' originHash alone with the fails yq" "$ALL" "does not read a line of YAML" "$(pin_edit '.originHash = "0000"')"
YQ_GIVEN="$scratch/yq/silent" pair "TopoCore's manifest, a comment with the silent yq" "$ALL" "does not read a line of YAML" 'printf "// a comment\n" >> Packages/TopoCore/Package.swift'
YQ_GIVEN="$scratch/yq/silent" pair "the pins' originHash alone with the silent yq" "$ALL" "does not read a line of YAML" "$(pin_edit '.originHash = "0000"')"
YQ_GIVEN="$scratch/yq/garbage" pair "TopoCore's manifest, a comment with the garbage yq" "$ALL" "does not read a line of YAML" 'printf "// a comment\n" >> Packages/TopoCore/Package.swift'
YQ_GIVEN="$scratch/yq/garbage" pair "the pins' originHash alone with the garbage yq" "$ALL" "does not read a line of YAML" "$(pin_edit '.originHash = "0000"')"
# A yq that prints the right answer and then fails has not read it, at the probe or at the file.
YQ_GIVEN="$scratch/yq/files-fail" pair "project.yml, a hub edit with a yq that reads the file and fails" "$ALL" "yq could not read it" "$(yq_set '.targets.TopoHub.settings.base.X = "y"' project.yml)"
YQ_GIVEN="$scratch/yq/lies" pair "TopoCore's manifest, a comment with a yq that answers and fails" "$ALL" "does not read a line of YAML" 'printf "// a comment\n" >> Packages/TopoCore/Package.swift'
YQ_GIVEN="$scratch/yq/lies" pair "the pins' originHash alone with a yq that answers and fails" "$ALL" "does not read a line of YAML" "$(pin_edit '.originHash = "0000"')"
[ "$pairs" -gt 70 ] || fail "only $pairs pairs ran"

# No rule sends to fewer than the three a path the Topo scheme compiles (the class of #909). What
# it compiles is worked out here, apart from the selector's readers: every path named anywhere in
# the definition of a target the scheme reaches (as the project reader reaches them) that exists
# in the checkout, and every package those targets name, with each package a linked one's
# manifest names by .package(path:). A rule is held against that when it sends its paths to
# fewer than the three and is not read by content: one whose glob's literal part lies inside such
# a path or holds one, or names a linked package, or any package by a wildcard outside a Tests
# folder, narrows what the app is built from. Two exceptions: the watch's folders
# (Apps/TopoWatch, Apps/TopoWatchWidgets), which the app embeds and which the others suite builds
# and tests, and which neither iOS suite loads; and a Tests folder sent to an iOS suite, which is
# that suite's choice of what it loads. The guard runs on the rules and on lists made wrong on
# purpose, which it has to refuse.
embedded=(Apps/TopoWatch Apps/TopoWatchWidgets)
project_json="$("$yq_real" -o json '.' "$real/project.yml")" || fail "project.yml could not be read for the guard"
reach_jq='(.targets // {}) as $t | ($t | keys) as $names
  | def texts: [(.. | strings), (.. | objects | keys[])];
    def grow($s): ([$s[] as $n | $t[$n] | texts[] | select(IN($names[]))] + $s | unique) as $m | if ($m | length) == ($s | length) then $s else grow($m) end;
  grow([.schemes.Topo | texts[] | select(IN($names[]))] | unique)'
compiled=()
while IFS= read -r path; do
  path="${path#./}"; path="${path%/}"
  [ -n "$path" ] && [ -e "$real/$path" ] && compiled+=("$path")
done < <(jq -r "$reach_jq"' as $r | [$r[] as $n | $t[$n] | texts[]] | unique[]' <<<"$project_json")
linked=()
while IFS= read -r package; do
  path="$(jq -r --arg p "$package" '.packages[$p].path // empty' <<<"$project_json")"
  [ -n "$path" ] && linked+=("${path%/}")
done < <(jq -r "$reach_jq"' as $r | (.packages // {} | keys) as $p | [$r[] as $n | $t[$n] | texts[] | select(IN($p[]))] | unique[]' <<<"$project_json")
top="$(cd "$real" && pwd -P)"
grown=1
while [ "$grown" = 1 ]; do
  grown=0
  for package in "${linked[@]}"; do
    while IFS= read -r dep; do
      dep="$(cd "$real/$package" 2>/dev/null && cd "$dep" 2>/dev/null && pwd -P)" || continue
      dep="${dep#"$top/"}"
      case " ${linked[*]} " in *" $dep "*) ;; *) linked+=("$dep"); grown=1 ;; esac
    done < <(sed -n 's/.*path: *"\([^"]*\)".*/\1/p' "$real/$package/Package.swift" 2>/dev/null)
  done
done
[ "${#compiled[@]}" -gt 5 ] && [ "${#linked[@]}" -gt 3 ] \
  || fail "the guard found too little the Topo scheme compiles: ${#compiled[@]} paths, packages ${linked[*]}"
case " ${linked[*]} " in *" Packages/TopoLink "*) ;; *) fail "the guard does not count TopoLink as linked: ${linked[*]}" ;; esac
case " ${linked[*]} " in *" Packages/TopoMind "*) fail "the guard counts TopoMind as linked" ;; esac
compiled_files="$(cd "$real" && git ls-files -- "${compiled[@]}")"
# What a linked package holds outside its tests, whatever a glob spells it as.
compiled_files="$compiled_files"$'\n'"$(cd "$real" && git ls-files -- "${linked[@]}" | grep -v '^Packages/[^/]*/Tests/')"
[ -n "$compiled_files" ] || fail "git has no file under what the Topo scheme compiles"
narrowing() { # rules on stdin, one "glob suites..." a line; prints each that narrows what the app compiles
  local glob suites prefix path package watch
  while read -r glob suites; do
    [ -n "$glob" ] || continue
    case " $suites " in *" topo_unit "*" topo_ui "*" others "* | " all " | " read ") continue ;; esac
    prefix="${glob%%[*?[]*}"
    case "$glob" in Tests/*) case " $suites " in *" topo_unit "* | *" topo_ui "*) continue ;; esac ;; esac
    case "$glob" in
      Packages/*)
        package="${prefix#Packages/}"
        case "$package" in
          */Tests/*) continue ;;
          */*) case " ${linked[*]} " in *" Packages/${package%%/*} "*) echo "$glob $suites"; continue ;; esac ;;
          *) case "$glob" in Packages/*/Tests/*) continue ;; *) echo "$glob $suites"; continue ;; esac ;;
        esac ;;
    esac
    # A file git has under what the app compiles that the glob matches, as the selector matches.
    while IFS= read -r path; do
      for watch in "${embedded[@]}"; do case "$path/" in "$watch"/*) continue 2 ;; esac; done
      # shellcheck disable=SC2053 # the glob is matched as a pattern, as the selector does
      if [[ "$path" == $glob ]]; then echo "$glob $suites"; continue 2; fi
    done <<<"$compiled_files"
    # A path not yet in git: the glob's literal part inside a compiled path or holding one.
    [ -n "$prefix" ] || continue
    for path in "${compiled[@]}"; do
      for watch in "${embedded[@]}"; do case "$path/" in "$watch"/*) continue 2 ;; esac; done
      case "$prefix" in "$path"/* | "$path") echo "$glob $suites"; continue 2 ;; esac
      case "$path/" in "$prefix"*) echo "$glob $suites"; continue 2 ;; esac
    done
  done
}
found="$(printf '%s\n' "${expected[@]}" | narrowing)"
[ -z "$found" ] && echo "ok   no rule sends what the Topo scheme compiles to fewer than the three" \
  || fail "rules that send what the Topo scheme compiles to fewer than the three: $found"
for wrong in "Apps/Client/* others" "Apps/Shared/*.swift topo_unit" "Apps/Topo/Info.plist others" "Apps/* others" \
  "Packages/TopoLink/* others" "Packages/TopoCore/Sources/x.swift none" "Packages/* others" "Packages/*/Sources/* others" \
  "Tests/Client/* others" "Tests/* scripts" "Packages/*/Sources/x.swift others" "*.swift others" "*/Client/* none" \
  "*/TopoLink/* others" "*/TopoCore/Sources/* none"; do
  [ -n "$(printf '%s\n' "$wrong" | narrowing)" ] && echo "ok   the guard refuses '$wrong'" || fail "the guard lets '$wrong' through"
done
for right in "Packages/*/Tests/* others" "Apps/TopoHub/* others" "Apps/TopoWatch/* others" "Packages/TopoMind/* others" "Packages/TopoCore/Tests/* others" \
  "Tests/Client/* topo_unit" "Tests/SimulatorSignIn/* others" "docs/* none" "*.md none"; do
  [ -z "$(printf '%s\n' "$right" | narrowing)" ] && echo "ok   the guard lets '$right' through" || fail "the guard refuses '$right'"
done

# The select step with the fetcher present: what it prints is the selector's yq. A fetcher that
# stands in for the real one hands over the yq this test fetched, so the step reads a hub-only edit
# of project.yml as others; with no fetcher in the commit, the same edit runs every suite.
for fetcher in present absent; do
  dir="$scratch/step-yq-$fetcher"
  mkdir -p "$dir/scripts"
  cp "$script" "$dir/scripts/ci-select-suites.sh"
  cp "$real/project.yml" "$dir/project.yml"
  [ "$fetcher" = absent ] || printf '#!/usr/bin/env bash\necho %q\n' "$yq_real" > "$dir/scripts/fetch-yq.sh"
  chmod +x "$dir/scripts/"*
  git -C "$dir" init -q -b scratch; git -C "$dir" config core.hooksPath /dev/null
  git -C "$dir" -c user.name=t -c user.email=t@t add -A; git -C "$dir" -c user.name=t -c user.email=t@t commit -qm base
  (cd "$dir" && "$yq_real" -i '.targets.TopoHub.settings.base.X = "y"' project.yml)
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qam hub
  case "$fetcher" in
    present) run_step "a hub-only edit of project.yml, yq fetched" "$dir" "false false true false" "target or scheme TopoHub" ;;
    absent) run_step "a hub-only edit of project.yml, no fetcher" "$dir" "true true true false" "no yq was given" ;;
  esac
done

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
