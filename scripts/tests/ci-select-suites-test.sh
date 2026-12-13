#!/usr/bin/env bash
# Holds scripts/ci-select-suites.sh against the rules as .github/workflows/pr-validate.yaml declares
# them (the `SUITE_RULES` of the select job's `Choose the suites` step), against a list of the rules
# this test writes out for itself: the two lists are equal line for line and in order, since the
# first match wins, so a rule deleted, added or moved in the workflow fails here rather than
# silently changing what runs. Then each rule is exercised with a path under it, and the cases
# that matter by name — a documentation change runs nothing, a hub, watch, TV, Womble, TopoLink
# change or a product check runs `others` alone, a change to the harness alone (the janitor, the
# push script, the host switch, the selectors, the reviewer's scripts, a script no product suite
# runs, and their tests) runs `scripts` alone, a change to the app, a package the app links, the
# tests, the project, a guest patch, the workflow or a script a build or a product suite runs runs
# the three that cover the product, a path no rule names runs those three, `scripts` is never
# chosen beside `others`, every file in scripts/tests alone runs `scripts` alone, every other file
# in scripts/ has a rule or is one the test names as kept at the three — and every way the inputs can be
# missing runs those three or fails, never fewer. Then it
# runs the select step itself out of the workflow on a pull_request event in scratch repositories,
# a diff producer that fails among them.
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
  '.github/workflows/pr-validate.yaml all'
  '.github/* none'
  'Apps/TopoHub/* others'
  'Apps/TopoTV/* others'
  'Apps/TopoWatch/* others'
  'Apps/TopoWatchWidgets/* others'
  'Apps/* all'
  'Packages/TopoLink/* others'
  'Packages/TopoUserland/Tests/* topo_unit'
  'Packages/*/Tests/* others'
  'Packages/* all'
  'Tests/Watch/* others'
  'Tests/Client/WidgetDocumentTests.swift topo_unit others'
  'Tests/Client/Widgets/* topo_unit topo_ui'
  'Tests/Client/* topo_unit'
  'Tests/ClientUI/* topo_ui scripts'
  'Tests/Fixtures/smartturn-mel-chirp.bin all'
  'Tests/Fixtures/* topo_unit topo_ui'
  'Tests/* all'
  'Womble/* others'
  'docs/* none'
  '*.md none'
  '.claude/hooks/review-dispatch.py scripts'
  'scripts/tests/review-dispatch-test.sh scripts'
  '.claude/hooks/ledger-recall.py scripts'
  'scripts/tests/ledger-recall-test.sh scripts'
  '.claude/* none'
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
  'scripts/tests/build-ish-test.sh scripts'
  'scripts/check-built-assets.sh others'
  'scripts/tests/check-built-assets-test.sh scripts'
  'scripts/check-built-plist.sh others'
  'scripts/tests/check-built-plist-test.sh scripts'
  'scripts/tests/fetch-phonon-test.sh scripts'
  'scripts/tests/mac-suite-test.sh scripts'
  'scripts/tests/maps-opens-nothing-test.sh scripts'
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
selects false false false "agent hooks and the plan review and TestFlight configuration" $'.claude/settings.json\nscripts/plan-review.sh\nDistribution/ExportOptions.plist\n'

# `others` alone: what only the hub, watch, TV, Womble and TopoLink compile.
selects false false true "TopoLink" $'Packages/TopoLink/Sources/TopoLink/Probe.swift\ndocs/pairing.md\n'
selects false false true "the hub, the watch and the TV" $'Apps/TopoHub/HubApp.swift\nApps/TopoWatch/WatchApp.swift\nApps/TopoTV/TVApp.swift\n'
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
for package in TopoAuth TopoCore TopoMascot TopoProxy TopoTurn TopoUserland; do
  selects true true true "$package, which the app links" "Packages/$package/Sources/$package/File.swift"$'\n'
done
selects true true true "the talk suite, which no PR suite runs" $'Tests/ClientTalk/TalkTests.swift\n'
selects true true true "the project" $'project.yml\n'
selects true true true "the generated project" $'Topo.xcodeproj/project.pbxproj\n'
selects true true true "the resolved packages" $'Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved\n'
selects true true true "a guest patch" $'patches/ish/0004-guest-mount-real-refused.patch\n'
selects true true true "the bundled licences" $'THIRD-PARTY\nLICENSE\n'
selects true true true "the icon the targets bundle" $'Design/topo-mark.svg\n'
selects true true true "this workflow" $'.github/workflows/pr-validate.yaml\n'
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
selects true true true "a package's manifest" $'Packages/TopoCore/Package.swift\n'
selects true true false "the unit and UI tests together" $'Tests/Client/LookToolTests.swift\nTests/ClientUI/MicrophonePressTests.swift\n' true
selects true false true "the unit tests beside a package's" $'Tests/Client/LookToolTests.swift\nPackages/TopoProxy/Tests/TopoProxyTests/DNSForwarderTests.swift\n'
selects true true true "a test beside the app" $'Tests/Client/LookToolTests.swift\nApps/Client/Ear.swift\n'

# A union: each path's suites.
selects false false true "TopoLink beside documentation" $'docs/design.md\nPackages/TopoLink/Package.swift\n'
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
repo "$script" "$scratch/link" Packages/TopoLink/Sources/TopoLink/Probe.swift
run_step "a TopoLink change" "$scratch/link" "false false true false" "others for Packages/TopoLink/Sources/TopoLink/Probe.swift"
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


if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
