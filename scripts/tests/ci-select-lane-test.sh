#!/usr/bin/env bash
# Holds scripts/ci-select-lane.sh against the voice path as .github/workflows/pr-validate.yaml
# declares it (the `VOICE_PATHS` of the select job's `Choose the lane` step), against a list of the
# voice path this test writes out for itself: the two lists are equal both ways, so an entry
# deleted from the workflow fails here rather than silently leaving the test; a change outside the
# list selects the fast lane, a change to each expected entry selects the full one,
# and every way the inputs can be missing selects full or fails, never fast. Then it runs the select
# step itself out of the workflow on a pull_request event in scratch repositories, a diff producer
# that fails among them. The press path (`PRESS_PATHS`, the same step), which the script is run
# over a second time for the `mic` output, is held the same way against its own written-out list,
# and the step's `mic` checked: `true` on the full lane or a press-path change, `false` only for a
# fast-lane diff off both.
#
#   scripts/tests/ci-select-lane-test.sh
#   WORKFLOW=/path/to/other/pr-validate.yaml scripts/tests/ci-select-lane-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../ci-select-lane.sh"
workflow="${WORKFLOW:-$here/../../.github/workflows/pr-validate.yaml}"
[ -f "$workflow" ] || { echo "no workflow at $workflow" >&2; exit 2; }

voice_paths="$(ruby -ryaml -e '
  w = YAML.load_file(ARGV[0])
  step = w.fetch("jobs").fetch("select").fetch("steps").find { |s| s["id"] == "lane" } or abort "no step with id lane in the select job"
  print step.fetch("env").fetch("VOICE_PATHS")
' "$workflow")" || exit 2

press_paths="$(ruby -ryaml -e '
  w = YAML.load_file(ARGV[0])
  print w.fetch("jobs").fetch("select").fetch("steps").find { |s| s["id"] == "lane" }.fetch("env").fetch("PRESS_PATHS")
' "$workflow")" || exit 2

patterns=()
while IFS= read -r line; do
  [ -z "$line" ] || [ "${line:0:1}" = "#" ] || patterns+=("$line")
done <<< "$voice_paths"
[ "${#patterns[@]}" -gt 0 ] || { echo "the workflow's VOICE_PATHS is empty" >&2; exit 2; }

# The voice path as this test expects it, written out here rather than read from the workflow, so
# an entry deleted there is a difference here and not an entry that silently stops being tested.
# Every entry selects full, and the workflow's VOICE_PATHS has to equal this list both ways.
expected=(
  Apps/Client/AudioSession.swift
  Apps/Client/BundleStore.swift
  Apps/Client/ChatView.swift
  Apps/Client/Composer.swift
  Apps/Client/DebugRun.swift
  Apps/Client/Ear.swift
  Apps/Client/ModelDownloads.swift
  Apps/Client/ModelHousekeeping.swift
  Apps/Client/Vocabulary.swift
  Apps/Client/VoiceInput.swift
  Apps/Topo/Resources/models.json
  'Tests/ClientUI/*'
  'Tests/Fixtures/*'
  Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  project.yml
  scripts/ci-audio-feeder.swift
  scripts/ci-audio-lane.sh
  scripts/ci-audio-meter.swift
  scripts/ci-require-tests.sh
  scripts/ci-select-lane.sh
  scripts/ear-bundle.json
  scripts/ear-bundle.sh
  scripts/fetch-ear-models.sh
  scripts/mac-suite.sh
  scripts/validate-and-push.sh
  .github/workflows/pr-validate.yaml
)

# The press path as this test expects it: the press tests' sources and the harness they run
# under. It stands apart from the voice path, so entries on both are written out here twice.
expected_press=(
  Apps/Client/AudioSession.swift
  Apps/Client/BundleStore.swift
  Apps/Client/ChatView.swift
  Apps/Client/Composer.swift
  Apps/Client/Conversation.swift
  Apps/Client/DebugRun.swift
  Apps/Client/Dictation.swift
  Apps/Client/Ear.swift
  Apps/Client/Earcons.swift
  Apps/Client/Endpoint.swift
  Apps/Client/InputEngine.swift
  Apps/Client/MascotView.swift
  Apps/Client/ModelDownloads.swift
  Apps/Client/ModelHousekeeping.swift
  Apps/Client/SmartTurn.swift
  Apps/Client/Speaker.swift
  Apps/Client/TopoBadge.swift
  Apps/Client/TranscriptView.swift
  Apps/Client/Voice.swift
  Apps/Client/VoiceInput.swift
  Tests/ClientUI/AccountAlert.swift
  Tests/ClientUI/ChatReading.swift
  Tests/ClientUI/MicrophonePressTests.swift
  Tests/ClientUI/QuietLaneTests.swift
  Tests/ClientUI/TopoLaunch.swift
  'Tests/Fixtures/*'
  Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  project.yml
  scripts/ci-audio-feeder.swift
  scripts/ci-audio-lane.sh
  scripts/ci-audio-meter.swift
  scripts/ci-require-tests.sh
  scripts/ci-select-lane.sh
  scripts/mac-suite.sh
  scripts/validate-and-push.sh
  .github/workflows/pr-validate.yaml
)
press=()
while IFS= read -r line; do
  [ -z "$line" ] || [ "${line:0:1}" = "#" ] || press+=("$line")
done <<< "$press_paths"
[ "${#press[@]}" -gt 0 ] || { echo "the workflow's PRESS_PATHS is empty" >&2; exit 2; }

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# select <expected lane> <case> <paths, one per line> — runs the script with the workflow's list.
select_lane() {
  local want="$1" name="$2" paths="$3" out status lane
  out="$(printf '%s' "$paths" | VOICE_PATHS="$voice_paths" "$script" 2>&1)" && status=0 || status=$?
  lane="$(sed -n 's/^lane=//p' <<<"$out")"
  if [ "$status" != 0 ] || [ "$lane" != "$want" ]; then
    fail "$name: wanted lane=$want, got exit $status: $out"
  elif ! grep -q '^reason=.' <<<"$out"; then
    fail "$name: no reason line: $out"
  else
    echo "ok   $name → $lane ($(sed -n 's/^reason=//p' <<<"$out"))"
  fi
}

# Here-strings, not a pipe: under pipefail, grep -q closing the pipe on its first match makes the
# printf's write error the pipeline's status, and a list that holds the entry reads as one that does not.
for entry in "${expected[@]}"; do
  grep -qxF -- "$entry" <<<"$(printf '%s\n' "${patterns[@]}")" || fail "the workflow's VOICE_PATHS has no entry $entry"
done
for pattern in "${patterns[@]}"; do
  grep -qxF -- "$pattern" <<<"$(printf '%s\n' "${expected[@]}")" || fail "the workflow's VOICE_PATHS has $pattern, which this test does not expect"
done

for entry in "${expected_press[@]}"; do
  grep -qxF -- "$entry" <<<"$(printf '%s\n' "${press[@]}")" || fail "the workflow's PRESS_PATHS has no entry $entry"
done
for pattern in "${press[@]}"; do
  grep -qxF -- "$pattern" <<<"$(printf '%s\n' "${expected_press[@]}")" || fail "the workflow's PRESS_PATHS has $pattern, which this test does not expect"
done
# Each press entry selects full over the press path.
for pattern in "${expected_press[@]}"; do
  example="${pattern//\*/Nested/Example.swift}"
  out="$(printf '%s\n' "$example" | VOICE_PATHS="$press_paths" "$script" 2>/dev/null | sed -n 's/^lane=//p')"
  [ "$out" = full ] && echo "ok   press path: $pattern" || fail "press path: $example gave lane=$out over PRESS_PATHS"
done

# A diff outside the list.
select_lane fast "outside the voice path" $'Apps/Client/SettingsView.swift\nPackages/TopoCore/Sources/TopoCore/Log.swift\ndocs/design.md\nCLAUDE.md\n'
select_lane fast "a neighbour of a listed file" $'Apps/Client/EarringView.swift\nTests/Client/EarTests.swift\n'

# Each entry, alone and beside paths outside the list. A glob is exercised with a file under it.
for pattern in "${expected[@]}"; do
  example="${pattern//\*/Nested/Example.swift}"
  select_lane full "$pattern alone ($example)" "$example"$'\n'
  select_lane full "$pattern among others" $'docs/design.md\n'"$example"$'\nApps/Client/SettingsView.swift\n'
done

# Nothing read: the full lane, since an empty list is as likely a diff that failed.
select_lane full "no changed paths" ""

# No list: a broken workflow, which exits rather than choosing.
out="$(printf 'Apps/Client/Ear.swift\n' | VOICE_PATHS="" "$script" 2>&1)" && status=0 || status=$?
if [ "$status" = 2 ] && ! grep -q '^lane=' <<<"$out"; then
  echo "ok   an empty VOICE_PATHS exits 2 with no lane"
else
  fail "an empty VOICE_PATHS: exit $status: $out"
fi

# The select step itself, extracted from the workflow and run in scratch repositories. On a
# pull_request event a diff it can read chooses by the paths, both sides of a rename included, and a
# diff producer that fails — HEAD^1 missing, as in a checkout too shallow to hold the merge commit's
# parent — chooses full and says so, rather than killing the step and leaving the run with no lane.
step_run="$(ruby -ryaml -e '
  w = YAML.load_file(ARGV[0])
  print w.fetch("jobs").fetch("select").fetch("steps").find { |s| s["id"] == "lane" }.fetch("run")
' "$workflow")" || exit 2
scratch="$(mktemp -d -t ci-select-lane-test)"
trap 'rm -rf "$scratch"' EXIT

# run_step <case> <repo> <expected lane> <expected reason pattern> <expected mic>
run_step() {
  local name="$1" repo="$2" want="$3" match="$4" want_mic="$5" out status lane reason mic
  : > "$scratch/output"
  out="$(cd "$repo" && VOICE_PATHS="$voice_paths" PRESS_PATHS="$press_paths" \
    RUNNER_TEMP="$scratch" GITHUB_OUTPUT="$scratch/output" GITHUB_STEP_SUMMARY="$scratch/summary" \
    bash -eo pipefail -c "$step_run" 2>&1)" && status=0 || status=$?
  lane="$(sed -n 's/^lane=//p' "$scratch/output")"
  reason="$(sed -n 's/^reason=//p' "$scratch/output")"
  mic="$(sed -n 's/^mic=//p' "$scratch/output")"
  if [ "$status" != 0 ] || [ "$lane" != "$want" ] || [ "$mic" != "$want_mic" ] || ! grep -q -- "$match" <<<"$reason"; then
    fail "step, $name: wanted lane=$want mic=$want_mic and a reason matching '$match', got exit $status, lane=$lane, mic=$mic, reason=$reason: $out"
  else
    echo "ok   step, $name → $lane, mic $mic ($reason)"
  fi
}

repo "$script" "$scratch/fast" docs/design.md
run_step "a diff outside the voice path" "$scratch/fast" fast "none of the 1 changed paths" false
repo "$script" "$scratch/press" Apps/Client/InputEngine.swift
run_step "a diff on the press path alone" "$scratch/press" fast "none of the 1 changed paths" true
repo "$script" "$scratch/voiceonly" Apps/Client/Vocabulary.swift
run_step "a diff on the voice path alone" "$scratch/voiceonly" full "Apps/Client/Vocabulary.swift is on the voice path" true
repo "$script" "$scratch/full" Apps/Client/Ear.swift
run_step "a diff on the voice path" "$scratch/full" full "Apps/Client/Ear.swift is on the voice path" true
repo "$script" "$scratch/shallow"
run_step "a diff producer that fails (no HEAD^1)" "$scratch/shallow" full "changed paths are unknown" true

# A rename off the voice path: `git diff` reports a rename by its destination alone unless told
# otherwise, and the source is the path on the list.
repo "$script" "$scratch/rename" Apps/Client/Ear.swift
mkdir -p "$scratch/rename/Apps/Client/Hearing"
git -C "$scratch/rename" mv Apps/Client/Ear.swift Apps/Client/Hearing/Ear.swift
git -C "$scratch/rename" -c user.name=t -c user.email=t@t commit -qm rename
run_step "a voice-path file renamed off the list" "$scratch/rename" full "Apps/Client/Ear.swift is on the voice path" true

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
