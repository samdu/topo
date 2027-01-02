#!/usr/bin/env bash
# Holds scripts/mac-suite.sh's own control flow in a scratch tree: the real script beside fakes
# of every script it calls, with fake xcodebuild, xcodegen, swift, xcrun, nm and sw_vers ahead
# of the real ones on PATH. Each fake logs its call. A signal to this test is waited on until
# the scratch run it has going is over, and only then is the tree removed: a run outliving its
# fakes would find the real tools behind them.
#
# What it holds: the audio lane is stopped after a `start` that failed and after a signal while
# `start` was under way, and is left alone when `start` refused because another run's lane is
# up, and is started with this run's pid as its owner; a suite whose test run fails is
# `failure` in suites.txt with the suites after it still run; a toolchain off its pin runs no
# suite and fails each one asked for; a signal while the lane's start is refusing another run's
# lane leaves that lane alone; a signal ends the
# command the run is waiting on, a bounded one included; a bounded command past its bound is
# ended with every process under it, and a TERM to the pid `run` records ends that whole tree;
# and --check makes, builds and boots
# nothing, passes a Mac that has what the suites named need, and names each thing one lacks:
# the pinned Xcode (selected, or found under the search root and run through DEVELOPER_DIR,
# which every build is then run under), a simulator of a pinned runtime, the tools the guest's framework is built
# with when the one there is not current, room on the disk, an open lid, for `topo_ui` whole,
# being buddybox, and for `topo_ui:mic` the preparation its person makes (SwitchAudioSource,
# BlackHole among the inputs, the topo-mic tmux session holding the grant), any lack of which
# exits 3 whatever else is lacking; `scripts` runs each script's test and prepares, builds and boots nothing,
# and is asked by --check for jq, node, a python3 that runs and an open lid alone; the device
# build's directory is built over for the pins it was built from and made afresh for any
# other, and so is the package state every build and test of the project resolves into,
# before any of a suite resolves; the port 53 holder's socket, when there is one, is handed to the unit tests; and the display is held on under `topo_ui`, by a hold that waits on the script's own
# pid and is running from before its lane starts to after it stops: one that did not start or
# took no assertion starts no lane, one that ended before the tests runs none, and one that
# ended under the tests is red; and `topo_ui:quiet` hands the runner its marker
# (TEST_RUNNER_TOPO_QUIET_LANE, which no other part does), runs no test when `XCUIApplication`
# is anywhere under the UI tests but TopoLaunch.swift, in a comment or a string too, or
# TopoLaunch.swift does not name TOPO_QUIET_LANE, runs over the repository's own UI tests, and
# is red, naming each file, when the app's data container on its simulator, read after its tests
# and before the simulator is deleted, holds a file under a model's home, or cannot be read, a
# folder on the way to a home or in one included; and every part of `topo_ui`, and `launch`, has
# the Mac's kept Claude Code in the app's container before its tests, with its digest beside it,
# and is red when the app has another or none after them.
#
#   scripts/tests/mac-suite-test.sh
set -uo pipefail
# The run under test exports DEVELOPER_DIR when its Xcode is not the selected one, and runs
# this test from `others` under it: the fakes answer from it, so a case starts with none.
unset DEVELOPER_DIR

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/../.."
work="$(mktemp -d -t mac-suite-test)"
# No case reaches this Mac's own Xcodes: those that want some name their own root.
export TOPO_XCODE_APPS="$work/no-apps"
running=""
finish() {
  if [ -n "$running" ]; then
    kill "$running" 2>/dev/null
    rm -f "$work"/*.hold
    wait "$running" 2>/dev/null
  fi
  chmod -R u+rwx "$work" 2>/dev/null
  rm -rf "$work"
}
trap finish EXIT
# Deferred by bash until the scratch run in the foreground has ended.
trap 'exit 143' TERM INT HUP

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tree="$work/tree"
mkdir -p "$tree/scripts" "$tree/Womble" "$work/bin"
cp "$root/scripts/mac-suite.sh" "$root/scripts/secret-env.sh" "$tree/scripts/"

# fake <path> <body> — a script that logs its name and arguments, then runs the body.
fake() {
  { echo '#!/usr/bin/env bash'; echo "echo \"$(basename "$1") \$*\" >> \"\$CALLS\""; echo "$2"; } > "$1"
  chmod +x "$1"
}
# Waits, on a marker holding its own pid, for as long as the case wants a command to be running.
hold='if [ -n "${HOLD-}" ]; then echo $$ > "$HOLD"; while [ -e "$HOLD" ]; do perl -e "select(undef,undef,undef,0.1)"; done; fi'
# The lane notes, at its start and its stop, whether the display's hold is running then.
fake "$tree/scripts/ci-audio-lane.sh" '
held() { kill -0 "$(cat "$CALLS.hold" 2>/dev/null)" 2>/dev/null && echo "display held at $1" >> "$CALLS"; }
case "$1" in
  start) held start; echo "lane owner: ${AUDIO_LANE_OWNER-} run: $(head -n 1 "$RESULTS/mac-suite.pids" 2>/dev/null)" >> "$CALLS"; [ "${HOLD_AT-}" != lane ] || { '"$hold"'; }; exit "${LANE_START:-0}" ;;
  stop) held stop; exit 0 ;;
  check) [ "${FAKE_HOLD-}" != ends ] || [ "$2" != after ] || kill "$(cat "$CALLS.hold")"
    [ "${FAKE_HOLD-}" != ends-before ] || [ "$2" != before ] || kill "$(cat "$CALLS.hold")"; exit 0 ;;
  *) exit 0 ;;
esac'
fake "$tree/scripts/build-ish.sh" 'exit 0'
fake "$tree/scripts/fetch-phonon.sh" 'exit 0'
fake "$tree/scripts/ci-require-tests.sh" '[ "$1" != "${REQUIRE_RED-}" ]'
fake "$tree/scripts/check-built-plist.sh" 'exit 0'
fake "$tree/scripts/check-built-assets.sh" 'exit 0'
# One entry of several files gives its directory and Claude Code's gives the file, as the real one.
fake "$tree/scripts/fetch-pinned.sh" '[ "$1" = claude-code ] || { echo "$2"; exit 0; }
[ -z "${FAKE_NO_CLAUDE-}" ] || exit 1; mkdir -p "$2"; echo claude > "$2/claude"; echo "$2/claude"'
mkdir -p "$tree/Apps/Topo/Resources" "$work/products/Topo.app"
echo '{"models":[{"id":"claude-code","files":[{"path":"claude","size":7,"sha256":"c1a0de"}]}]}' > "$tree/Apps/Topo/Resources/models.json"
export PRODUCTS="$work/products"
fake "$tree/scripts/fetch-ear-models.sh" 'exit 0'
fake "$tree/scripts/model-manifest.sh" 'exit 0'
# The pinned Xcode is the selected one unless FAKE_XCODE names another; with DEVELOPER_DIR set,
# it is the version that Xcode's version.plist names, and nothing for one marked broken. Each build-for-testing notes the
# DEVELOPER_DIR it ran under in $CALLS.developer.
pin="$(sed -n 's/^XCODE_VERSION="\(.*\)"$/\1/p' "$root/scripts/mac-suite.sh")"
# The disk's floor, read from the script as the pin is.
floor="$(sed -n 's/^MIN_FREE_GB=\([0-9]*\)$/\1/p' "$root/scripts/mac-suite.sh")"
# The floor's value is the measurement its comment names, held here apart from the script.
[ "$floor" = 16 ] || { echo "MIN_FREE_GB is '$floor', not the 16 GB its measurement gives" >&2; exit 1; }
# Every build and test notes in $CALLS when its environment holds $MARKER under any other name.
secret='if [ -n "${MARKER-}" ] && env | grep -v "^MARKER=" | grep -qF "$MARKER"; then echo "secret in $(basename "$0")" >> "$CALLS"; fi'
fake "$work/bin/xcodebuild" "$secret"'
case "$*" in *"-clonedSourcePackagesDirPath build/packages"*) echo "packages=$(cat build/packages/Package.resolved 2>/dev/null)" >> "$CALLS" ;; esac
case "$*" in
  -version) [ ! -e "${DEVELOPER_DIR:-/nonexistent}/broken" ] || exit 1
    if [ -n "${DEVELOPER_DIR-}" ]; then echo "Xcode $(plutil -extract CFBundleShortVersionString raw -o - "$DEVELOPER_DIR/../version.plist")"; else echo "Xcode ${FAKE_XCODE:-'"$pin"'}"; fi; echo "Build version 1" ;;
  build-for-testing*) echo "${DEVELOPER_DIR-selected}" >> "$CALLS.developer"; exit 0 ;;
  -showBuildSettings*) echo "[{\"target\":\"TopoWidgets\",\"buildSettings\":{\"TARGET_BUILD_DIR\":\"$PRODUCTS\",\"FULL_PRODUCT_NAME\":\"TopoWidgets.appex\"}},{\"target\":\"Topo\",\"buildSettings\":{\"TARGET_BUILD_DIR\":\"$PRODUCTS\",\"FULL_PRODUCT_NAME\":\"${FAKE_PRODUCT:-Topo.app}\"}}]" ;;
  *test-without-building*-only-testing:TopoUITests*)
    # What the app did with its container under the tests: downloaded Claude Code over the one
    # placed, lost it, or left a folder that cannot be read.
    placed="$CALLS.container/Library/Application Support/Models/claude-code"
    echo "claude at the tests: $(cat "$placed/claude" 2>/dev/null) $(jq -c . "$placed/.verified.json" 2>/dev/null)" >> "$CALLS"
    case "${FAKE_CLAUDE-}" in again) echo claude > "$placed/new"; mv "$placed/new" "$placed/claude" ;; gone) rm "$placed/claude" ;; esac
    [ -z "${UNREADABLE-}" ] || chmod 000 "$CALLS.container/$UNREADABLE"
    echo "ui flags: quiet=${TEST_RUNNER_TOPO_QUIET_LANE-} input=${TEST_RUNNER_TOPO_UITEST_AUDIO_INPUT-} reset=${TEST_RUNNER_TOPO_UITEST_PRIVACY_RESET-} models=${TEST_RUNNER_TOPO_UITEST_EAR_MODELS-}" >> "$CALLS"
    exit "${UI_TEST:-0}" ;;
  *test-without-building*-skip-testing:TopoUITests*)
    echo "unit port53=${TEST_RUNNER_TOPO_PORT53_SOCKET-}" >> "$CALLS"
    case "$*" in *-skip-testing:TopoTests/SmartTurnRealTests*) echo "unit turn: deselected" ;; *) echo "unit turn: run" ;; esac >> "$CALLS"
    case "$*" in *-skip-testing:TopoTests/HeadRepairRealTests*) echo "unit head: deselected" ;; *) echo "unit head: run" ;; esac >> "$CALLS"
    echo "unit models=${TEST_RUNNER_TOPO_UNIT_EAR_MODELS-}" >> "$CALLS"
    echo "unit ear=${TEST_RUNNER_TOPO_DEBUG_EAR-}" >> "$CALLS"
    exit 0 ;;
  *"-derivedDataPath build/device"*"-xcconfig Distribution/TopoTest.xcconfig"*) [ -e build/device/built ] && echo "Topo Test built after Topo" >> "$CALLS"; exit "${TEST_BUILD:-0}" ;;
  *"-derivedDataPath build/device"*) [ ! -e build/device/built ] || echo "device-build over what was there" >> "$CALLS"; : > build/device/built ;;
  *) exit 0 ;;
esac'
# Generation changes the committed project when FAKE_DRIFT says how: `pbxproj` edits it, `scheme`
# writes a scheme the commit does not hold, `renamed` writes the project under another name (a
# renamed project; `ignored` the same in a folder git ignores), `workspace` rewrites the workspace's
# own contents, and `resolved` rewrites the workspace's pins, which a resolution does too.
fake "$work/bin/xcodegen" 'case "$1" in
  --version) echo "Version: 2.46.0" ;;
  dump) case "${FAKE_DRIFT-}" in renamed) echo "{\"name\":\"TopoNext\"}" ;; ignored) echo "{\"name\":\"build/TopoNext\"}" ;; *) echo "{\"name\":\"Topo\"}" ;; esac ;;
  generate) [ -z "${FAKE_DRIFT-}" ] || [ "$PWD" != "$TREE" ] || case "$FAKE_DRIFT" in
      pbxproj) echo drift >> Topo.xcodeproj/project.pbxproj ;;
      scheme) mkdir -p Topo.xcodeproj/xcshareddata/xcschemes; : > Topo.xcodeproj/xcshareddata/xcschemes/New.xcscheme ;;
      renamed) mkdir -p TopoNext.xcodeproj; : > TopoNext.xcodeproj/project.pbxproj ;;
      ignored) mkdir -p build/TopoNext.xcodeproj; : > build/TopoNext.xcodeproj/project.pbxproj ;;
      workspace) mkdir -p Topo.xcodeproj/project.xcworkspace; echo "<Workspace/>" >> Topo.xcodeproj/project.xcworkspace/contents.xcworkspacedata ;;
      resolved) mkdir -p Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm; echo pins > Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved ;;
    esac ;;
esac'
fake "$work/bin/swift" "$secret"'
[ "${HOLD_AT-}" != swift ] || [ "$1" != test ] || { '"$hold"'; }; exit 0'
fake "$work/bin/sw_vers" 'exit 0'
# The display's hold: it lives while the pid `-w` names does, as the real one, and says whether
# that pid is the script this run started (the script's pid is this one's parent's: the hold is
# started from the suite's own shell or a subshell of it). FAKE_HOLD=dies ends it at once, and
# FAKE_HOLD=unheld leaves it running with no assertion for `pmset` to list; FAKE_HOLD=ends is
# the lane's fake ending it once the tests have run, and FAKE_HOLD=ends-before just before them.
fake "$work/bin/caffeinate" '
[ "${FAKE_HOLD-}" != dies ] || exit 1
echo $$ > "$CALLS.hold"
at=$$
while [ "$at" -gt 1 ] && [ "$at" != "$3" ]; do at="$(ps -o ppid= -p "$at" | tr -d " ")"; done
case "$(ps -o args= -p "$3")" in *"scripts/mac-suite.sh "*) [ "$at" != "$3" ] || echo "hold waits on the script that started it" >> "$CALLS" ;; esac
while kill -0 "$3" 2>/dev/null; do perl -e "select(undef,undef,undef,0.1)"; done'
# As long as the real one's answer on a busy Mac: more after the hold's line than a pipe holds.
fake "$work/bin/pmset" '
echo "Assertion status system-wide:"
[ "${FAKE_HOLD-}" = unheld ] || echo "   pid $(cat "$CALLS.hold" 2>/dev/null)(caffeinate): [0x0] 00:00:01 PreventUserIdleDisplaySleep named: \"caffeinate command-line tool\""
for n in $(seq 20000); do echo "   pid $n(powerd): [0x0] 00:00:01 InternalPreventDisplaySleep named: \"one of many\""; done'
fake "$work/bin/xcode-select" '[ -z "${FAKE_NO_TOOLS-}" ]'
# The simulator's own record of the photos grant: the row as the suite leaves it, or as simctl does.
fake "$work/bin/sqlite3" 'case "$2" in select*) echo "${PHOTOS_GRANT:-2|2}" ;; esac'
fake "$work/bin/nm" 'for s in ish_mem_refresh_hook ish_dns_sentinel_port topo_ish_set_dns_port; do echo "0 T _$s"; done'
# Finder's figure, which FAKE_FREE set empty leaves empty; and df's, with no volume line at all
# when FAKE_DF is `none`.
fake "$work/bin/osascript" 'echo "${FAKE_FREE-60}"'
fake "$work/bin/df" 'echo "Filesystem 1G-blocks Used Available Capacity Mounted"; [ "${FAKE_DF-}" = none ] || echo "/dev/disk3s5 460 400 ${FAKE_DF:-60} 87% /"'
# As long as the real one's answer, the state near its head: a reader that stops early closes the pipe on it.
fake "$work/bin/fdesetup" 'echo "FileVault is ${FAKE_VAULT:-Off}."'
fake "$work/bin/ioreg" 'echo "    \"IOConsoleUsers\" = ({\"kCGSSessionOnConsoleKey\"=${FAKE_OTHER_CONSOLE:-No},\"kCGSSessionUserNameKey\"=\"another\"${FAKE_OTHER_UNLOCKED:-,\"CGSSessionScreenIsLocked\"=Yes}},{\"kCGSSessionOnConsoleKey\"=${FAKE_AWAY:-Yes},\"kCGSSessionUserNameKey\"=\"$(id -un)\"${FAKE_LOCKED:+,\"CGSSessionScreenIsLocked\"=Yes}})"; echo "    \"AppleClamshellState\" = ${FAKE_LID:-No}"; for _ in $(seq 400); do printf "%0100d\n" 0 || exit 141; done'
fake "$work/bin/brew" 'echo "${FAKE_BREW:-/nonexistent}"'
# The unified log, as tccd's prompt for the Simulator's microphone reads in it (FAKE_TCC_PROMPT).
fake "$work/bin/log" '[ -z "${FAKE_TCC_PROMPT-}" ] || echo "2026-12-21 12:59:50.703 Df tccd[884:1] [com.apple.TCC:access] AUTHREQ_PROMPTING: msgID=1.2, service=kTCCServiceMicrophone, subject=Sub:{com.apple.CoreSimulator.SimulatorTrampoline}"'
# What a lent Mac's person prepares for the microphone part: SwitchAudioSource listing BlackHole
# among the inputs (FAKE_NO_SWITCH: not installed; FAKE_NO_BLACKHOLE: not listed), and the tmux
# session topo-mic (FAKE_NO_SESSION: none), whose shell holds the grant FAKE_GRANT (3).
fake "$work/bin/SwitchAudioSource" '[ -z "${FAKE_NO_SWITCH-}" ] || exit 127; [ -n "${FAKE_NO_BLACKHOLE-}" ] || echo "BlackHole 2ch"; echo "MacBook Pro Microphone"'
fake "$work/bin/tmux" 'case "$1 $2 $3" in "has-session -t =topo-mic") [ -z "${FAKE_NO_SESSION-}" ] ;; "run-shell -t =topo-mic") case "$4" in "osascript -l JavaScript -e '"'"'"*authorizationStatusForMediaType*) echo "${FAKE_GRANT:-3}" ;; *) exit 1 ;; esac ;; *) exit 1 ;; esac'
fake "$work/bin/xcrun" '
case "$1 $2" in
  "simctl list") [ -z "${FAKE_NO_RUNTIMES-}" ] || { echo "{\"devices\":{}}"; exit 0; }; stale=""; for pid in ${FAKE_LEFT_PIDS-}; do stale="$stale{\"name\":\"topo-validate-unit-$pid\",\"udid\":\"LEFT-$pid\",\"deviceTypeIdentifier\":\"type.iPhone\"},"; done; echo "{\"devices\":{\"com.apple.CoreSimulator.SimRuntime.iOS-27-3\":[$stale{\"name\":\"iPhone 1\",\"deviceTypeIdentifier\":\"type.iPhone\"}],\"com.apple.CoreSimulator.SimRuntime.watchOS-27-3\":[{\"name\":\"Apple Watch 1\",\"deviceTypeIdentifier\":\"type.Watch\"}]}}" ;;
  "simctl create") echo "UDID-$3" ;;
  "simctl get_app_container") case "${FAKE_NO_CONTAINER-}" in "") ;; last) [ "$(grep -c "^xcrun simctl get_app_container" "$CALLS")" -lt 3 ] || exit 2 ;; *) exit 2 ;; esac; mkdir -p "$CALLS.container"; echo "$CALLS.container" ;;
esac'
# The scripts' own tests are not this test's to run again: each is a fake that passes.
mkdir -p "$tree/scripts/tests"
for name in $(sed -n '/^ *for test in /,/; do$/p' "$root/scripts/mac-suite.sh" | tr -d '\\' | sed 's/^ *for test in//; s/; do$//'); do
  fake "$tree/scripts/tests/$name-test.sh" 'exit 0'
done
for package in TopoAuth TopoCore TopoLink TopoMascot TopoMind TopoProxy TopoTurn; do
  mkdir -p "$tree/Packages/$package" && : > "$tree/Packages/$package/Package.swift"
done
# The tree is a checkout, as a validation's is, holding the committed project generation is held to.
export TREE="$tree"
mkdir -p "$tree/Topo.xcodeproj/xcshareddata/xcschemes"
echo committed > "$tree/Topo.xcodeproj/project.pbxproj"
echo committed > "$tree/Topo.xcodeproj/xcshareddata/xcschemes/Topo.xcscheme"
git -C "$tree" init -q -b scratch
git -C "$tree" config core.hooksPath /dev/null
git -C "$tree" -c user.name=t -c user.email=t@t add Topo.xcodeproj
git -C "$tree" -c user.name=t -c user.email=t@t commit -qm project

# suite <case> [suite...] — runs the scratch mac-suite.sh; its exit in $status, its calls in $CALLS.
suite() {
  local name="$1"; shift
  export CALLS="$work/$name.calls" RESULTS_DIR="$work/$name.results"
  : > "$CALLS"
  (cd "$tree" && TOPO_XCODE_APPS="${XCODE_APPS:-$TOPO_XCODE_APPS}" TOPO_PORT53_HOLDER="${PORT53:-$work/no-holder}" PATH="$work/bin:$PATH" scripts/mac-suite.sh --lane "${LANE:-fast}" --results "$RESULTS_DIR" --cache "$work/cache" "$@") \
    > "$work/$name.log" 2>&1 && status=0 || status=$?
}
calls() { grep -c "^$1" "$CALLS"; }
results() { tr '\n' ' ' < "$RESULTS_DIR/suites.txt"; }

# scripts/secret-env.sh, which the script sources: which exported variables it takes for secrets,
# by name and in any case, which it leaves (one naming where a secret is kept, an unexported one,
# an ordinary one), and that a command started behind `scrubbed` has none of them and is the pid
# its caller recorded.
secret_env() {  # secret_env <code>: a clean shell with these variables exported, sourcing the helper first
  env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" CLAUDE_SETUP_TOKEN=a GH_TOKEN=b OP_SERVICE_ACCOUNT_TOKEN=c HONCHO_API_KEY=d \
    GOG_KEYRING_PASSWORD=e AWS_SECRET_ACCESS_KEY=f ASC_PRIVATE_KEY=g npm_config__authToken=h SOME_CREDENTIALS=i \
    API_PRIVATE_KEYS_DIR=/keys SSH_AUTH_SOCK=/sock TOKEN_FILE=/file DEVELOPER_DIR=/dev TEST_RUNNER_TOPO_X=1 \
    bash -c 'unexported_token=z; source "$1"; '"$1" _ "$root/scripts/secret-env.sh" </dev/null
}

is "secret-env: names: every secret-named variable, in any case, and only those" \
  "$(secret_env 'secret_variables' | sort | tr '\n' ' ')" \
  "ASC_PRIVATE_KEY AWS_SECRET_ACCESS_KEY CLAUDE_SETUP_TOKEN GH_TOKEN GOG_KEYRING_PASSWORD HONCHO_API_KEY OP_SERVICE_ACCOUNT_TOKEN SOME_CREDENTIALS npm_config__authToken "
is "secret-env: scrubbed: the command started behind it has none of them and keeps the rest" \
  "$(secret_env '"${scrubbed[@]}" env' | cut -d= -f1 | grep -v -e '^PATH$' -e '^HOME$' -e '^PWD$' -e '^SHLVL$' -e '^_$' -e '^TMPDIR$' | sort | tr '\n' ' ')" \
  "API_PRIVATE_KEYS_DIR DEVELOPER_DIR SSH_AUTH_SOCK TEST_RUNNER_TOPO_X TOKEN_FILE "
# The pid a caller records for a command started behind `scrubbed` is the command's: env execs it.
is "secret-env: scrubbed: the recorded pid is the command's own" \
  "$(secret_env '"${scrubbed[@]}" bash -c "echo \$\$" > "$TMPDIR/secret-env-test.$$" & pid=$!; wait "$pid"; [ "$(cat "$TMPDIR/secret-env-test.$$")" = "$pid" ] && echo same; rm -f "$TMPDIR/secret-env-test.$$"')" same
is "secret-env: names under errexit inherited into the subshell (POSIX mode)" \
  "$(env -i PATH="$PATH" POSIXLY_CORRECT=1 GH_TOKEN=b bash -c 'set -euo pipefail; source "$1"; echo "${scrubbed[@]}"' _ "$root/scripts/secret-env.sh" </dev/null)" \
  "env -u GH_TOKEN"
is "secret-env: drop_secrets: the shell keeps none of them and the rest, and its nocasematch setting" \
  "$(secret_env 'drop_secrets; compgen -e | grep -v -e "^PATH$" -e "^HOME$" -e "^PWD$" -e "^SHLVL$" -e "^OLDPWD$" -e "^TMPDIR$" | sort | tr "\n" " "; shopt -q nocasematch && echo on || echo off')" \
  "API_PRIVATE_KEYS_DIR DEVELOPER_DIR SSH_AUTH_SOCK TEST_RUNNER_TOPO_X TOKEN_FILE off"

# Green: every suite, the lane started and stopped once, each simulator deleted.
suite green topo_unit topo_ui others
is "green: no port 53 holder here, none handed to the unit tests" "$(grep '^unit port53' "$CALLS")" "unit port53="
is "green: the fast lane leaves the real Smart Turn test out by name" "$(grep '^unit turn' "$CALLS")" "unit turn: deselected"
is "green: the fast lane leaves the real Ultra head test out by name" "$(grep '^unit head' "$CALLS")" "unit head: deselected"
is "green: exits 0" "$status" 0
is "green: every suite a success" "$(results)" "topo_unit=success topo_ui=success others=success "
is "green: the lane is started once" "$(calls 'ci-audio-lane.sh start')" 1
is "green: and stopped" "$(calls 'ci-audio-lane.sh stop')" 1
owner_line="$(grep '^lane owner: ' "$CALLS")"
is "green: the lane is started as this script's own (AUDIO_LANE_OWNER is the run's pid in mac-suite.pids)" \
  "$(sed -nE 's/^lane owner: ([0-9]+) run: ([0-9]+)$/\1 \2/p' <<< "$owner_line" | awk '$1 == $2 { print "same" }')" same
is "green: the display is held on for this script's life, from before the lane starts" \
  "$(grep -E '^(caffeinate|ci-audio-lane.sh start)' "$CALLS" | sed 's/ -w [0-9]*$/ -w <pid>/' | tr '\n' '|')" "caffeinate -d -w <pid>|ci-audio-lane.sh start|"
is "green: the hold waits on the script's own pid" "$(calls 'hold waits on the script that started it')" 1
is "green: the hold is running when the lane starts and when it stops" "$(grep '^display held' "$CALLS" | tr '\n' '|')" "display held at start|display held at stop|"
hold_pid="$(cat "$CALLS.hold")"
for _ in $(seq 20); do kill -0 "$hold_pid" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
kill -0 "$hold_pid" 2>/dev/null && fail "green: the hold outlived the script" || ok "green: the hold ends with the script"
is "green: the voice's core is fetched with its zip kept in the cache" \
  "$(grep '^fetch-phonon.sh' "$CALLS" | sort -u | sed "s|$work/cache|<cache>|")" "fetch-phonon.sh <cache>/phonon"
is "green: every simulator made is deleted" "$(calls 'xcrun simctl delete')" "$(calls 'xcrun simctl create')"
# Every test action, the four of them, runs without the simulator diagnostics xcodebuild
# gathers after the last test, whose log archive is the 600 s stall a run cannot end.
is "green: four test actions, each without xcodebuild's diagnostics" \
  "$(grep -cE '^xcodebuild test(-without-building)? ' "$CALLS"):$(grep -cE '^xcodebuild test(-without-building)? .* -collect-test-diagnostics never ' "$CALLS")" "4:4"

# Every build and test of the project resolves its packages into build/packages, which is kept
# for the pins it was resolved from and made afresh for any other, since Xcode 27.2 carries the
# trait set of the last resolution into the next.
is "green: every build and test of the project resolves its packages into build/packages" \
  "$(grep -cE '^xcodebuild (build|build-for-testing|test|test-without-building) -project Topo.xcodeproj ' "$CALLS"):$(grep -cE '^xcodebuild (build|build-for-testing|test|test-without-building) -project Topo.xcodeproj .*-clonedSourcePackagesDirPath build/packages( |$)' "$CALLS")" "10:10"
# None looks in the login keychain for a package's credentials: its prompt has nobody to answer it.
is "green: every build and test of the project keeps its package credentials out of the keychain" \
  "$(grep -cE '^xcodebuild (build|build-for-testing|test|test-without-building) -project Topo.xcodeproj .*-packageAuthorizationProvider netrc ' "$CALLS")" 10
is "green: no suite builds the TV app" "$(grep -ciE 'TopoTV|tvOS' "$CALLS")" 0
is "green: others compiles the simulator's sign-in, which only runs by hand" \
  "$(calls 'xcodebuild build-for-testing -project Topo.xcodeproj -scheme TopoSimulatorSignIn')" 1
is "green: generation left the committed project as it was, and nothing gated it" "$(git -C "$tree" status --porcelain -- Topo.xcodeproj)" ""

# A device a SIGKILLed run left behind, named for a pid no longer running, is deleted before a
# new one is made; one named for a running pid is another run's and is left alone.
sleep 0 & dead=$!; wait "$dead"
FAKE_LEFT_PIDS="$dead $$" suite left-behind topo_unit
is "left behind: the dead run's device is shut down and deleted before the first is made" \
  "$(grep -E "^xcrun simctl (shutdown LEFT-$dead|delete LEFT-$dead|create)" "$CALLS" | head -n 3 | cut -d' ' -f1-3 | tr '\n' '|')" \
  "xcrun simctl shutdown|xcrun simctl delete|xcrun simctl create|"
is "left behind: a running pid's device is left alone" "$(calls "xcrun simctl delete LEFT-$$")" 0

# No exported variable whose name says it holds a secret reaches a build or a test: xcodebuild
# writes its environment into the build description.
MARKER="fake-secret-$$" CLAUDE_SETUP_TOKEN="fake-secret-$$" GH_TOKEN="fake-secret-$$" SOME_API_KEY="fake-secret-$$" \
  suite secrets topo_unit topo_ui others
is "secrets: exits 0" "$status" 0
is "secrets: no build or test is started with one" "$(calls 'secret in')" 0
is "secrets: builds and tests did run" "$( [ "$(calls 'xcodebuild ')" -gt 0 ] && [ "$(calls 'swift test')" -gt 0 ] && echo yes)" yes

# The device build's directory and the package state are kept for the pins they were built
# from, and no others. The pins are written as Package.resolved is, JSON, here on one line, so a
# comparison that drops lines rather than the field finds two different pins the same.
pins="$tree/Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
resolved() { grep -cxF "packages=$1" "$CALLS"; }  # the resolutions that saw these pins
pin() { printf '{"originHash":"%s","pins":[{"identity":"fluidaudio","state":{"version":"%s"}}],"version":3}\n' "${2:-aaa}" "$1"; }
mkdir -p "$(dirname "$pins")" && pin one > "$pins"
rm -rf "$tree/build/device" "$tree/build/packages"
suite device-first others
is "a first device build: exits 0" "$status" 0
is "a first device build: the pins it was built from are in it" "$(cat "$tree/build/device/Package.resolved" 2>/dev/null)" "$(pin one)"
is "a first device build: the package state names the pins it was resolved from" "$(cat "$tree/build/packages/Package.resolved" 2>/dev/null)" "$(pin one)"
: > "$tree/build/packages/workspace-state.json"
suite device-same others
is "the same pins: built over what was there" "$(calls 'device-build over what was there')" 1
is "the same pins: the package state is kept" "$([ -e "$tree/build/packages/workspace-state.json" ] && echo kept)" kept
# A resolution rewrites the pins' originHash for the path it ran at; the same pins under another
# hash are the same pins, for the device build's directory as for the package state.
pin one bbb > "$pins"
suite device-rehashed others
is "the same pins under another originHash: the device build is built over what was there" "$(calls 'device-build over what was there')" 1
is "the same pins under another originHash: the package state is kept" "$([ -e "$tree/build/packages/workspace-state.json" ] && echo kept)" kept
pin two bbb > "$pins"
suite device-moved others
is "pins that moved: exits 0" "$status" 0
is "pins that moved: built in a directory made afresh" "$(calls 'device-build over what was there')" 0
is "pins that moved: the package state is made afresh" "$([ -e "$tree/build/packages/workspace-state.json" ] || echo afresh):$(cat "$tree/build/packages/Package.resolved" 2>/dev/null)" "afresh:$(pin two bbb)"
is "pins that moved: every resolution of the suite came after the state was made afresh" "$(resolved "$(pin two bbb)"):$(calls 'packages=')" "6:6"
# The same in each suite that resolves on its own: the state is fresh before its first resolution.
pin three > "$pins"
suite packages-unit topo_unit
is "pins that moved, topo_unit: every resolution came after the state was made afresh" "$(resolved "$(pin three)"):$(calls 'packages=')" "2:2"
pin four > "$pins"
suite packages-ui topo_ui
is "pins that moved, topo_ui: every resolution came after the state was made afresh" "$(resolved "$(pin four)"):$(calls 'packages=')" "3:3"
is "pins that moved: the new ones are in it" "$(cat "$tree/build/device/Package.resolved")" "$(pin two bbb)"
rm -f "$tree/build/device/Package.resolved"
suite device-unknown others
is "a directory that says no pins: made afresh" "$(calls 'device-build over what was there')" 0
echo "not json" > "$tree/build/device/Package.resolved"; echo "not json" > "$pins"
suite device-not-json others
is "pins that are not JSON: made afresh" "$(calls 'device-build over what was there')" 0
rm -f "$pins"
suite device-no-pins others
is "no pins in the tree: made afresh every time" "$(calls 'device-build over what was there')" 0
is "no pins in the tree: the build still runs" "$(calls 'xcodebuild build -project Topo.xcodeproj -scheme Topo -packageAuthorizationProvider netrc -clonedSourcePackagesDirPath build/packages -configuration Release')" 2
pin one > "$pins"
# Topo Test is built after the released Topo, which is checked before its product is built over,
# and is checked as itself; a build of it that fails, the suite's failure.
suite test-app others
is "Topo Test: built after Topo, and each checked as itself" \
  "$(calls 'Topo Test built after Topo'):$(grep -E '^check-built-plist.sh .*build/device/' "$CALLS" | cut -d' ' -f2-3 | tr '\n' '|')" \
  "1:build/device/Build/Products/Release-iphoneos/Topo.app 999|--identity Distribution/TopoTest.xcconfig|"
TEST_BUILD=1 suite test-app-fails others
is "Topo Test: a build that fails fails the suite" "$([ "$status" -ne 0 ] && echo failed)" failed

# The quiet part of topo_ui: every UI class but the microphone's, with no lane, no hold, no
# models, no grants cleared and neither flag, in results of its own, which are held to have
# the target and not that class.
ui_tests() { grep '^xcodebuild test-without-building' "$CALLS"; }
# The tests' source the quiet part scans: the launch file, naming the marker, and a class that
# launches through it.
ui_source() {  # ui_source [lines of the quiet class]
  rm -rf "$tree/Tests/ClientUI"; mkdir -p "$tree/Tests/ClientUI"
  printf '%s\n' 'final class TopoApplication: XCUIApplication {' '  static var quietLane: Bool { ProcessInfo.processInfo.environment["TOPO_QUIET_LANE"] == "1" }' '}' \
    > "$tree/Tests/ClientUI/TopoLaunch.swift"
  printf '%s\n' 'final class QuietTests: XCTestCase {' 'let app = TopoLaunch.app()' 'app.launch()' "$@" '}' > "$tree/Tests/ClientUI/QuietTests.swift"
}
ui_source
ear=TopoUITests/MicrophonePressTests/testParakeetHearsTheFixtureThroughTheMicrophone
LANE=full suite unit-full topo_unit
is "unit, full lane: exits 0" "$status" 0
is "unit, full lane: the models fetched once" "$(calls fetch-ear-models.sh)" 1
is "unit, full lane: Silero's detector, Smart Turn and Ultra, into the ear's cache" "$(grep '^fetch-ear-models.sh' "$CALLS" | sed "s|$work/cache|<cache>|")" "fetch-ear-models.sh <cache>/ear-models silero-vad-coreml smart-turn-v3 parakeet-ultra"
is "unit, full lane: the real Smart Turn test runs" "$(grep '^unit turn' "$CALLS")" "unit turn: run"
is "unit, full lane: the real Ultra head test runs" "$(grep '^unit head' "$CALLS")" "unit head: run"
is "unit, full lane: the models handed to the tests" "$(grep '^unit models' "$CALLS" | sed "s|$work/cache|<cache>|")" "unit models=<cache>/ear-models"

LANE=full suite quiet topo_ui:quiet
is "the quiet part: exits 0" "$status" 0
is "the quiet part: a result of its own name" "$(results)" "topo_ui:quiet=success "
is "the quiet part: no lane" "$(calls ci-audio-lane.sh)" 0
is "the quiet part: no hold on the display" "$(calls caffeinate)" 0
is "the quiet part: no models, on the full lane too" "$(calls fetch-ear-models.sh)" 0
is "the quiet part: no grants cleared" "$(calls 'xcrun simctl privacy')" 0
is "the quiet part: one run of the tests" "$(ui_tests | wc -l | tr -d ' ')" 1
case "$(ui_tests)" in *" -only-testing:TopoUITests -skip-testing:TopoUITests/MicrophonePressTests -resultBundlePath $RESULTS_DIR/Topo-ui-quiet.xcresult") ok "the quiet part: the target less the microphone's class, and nothing else left out" ;; *) fail "the quiet part: $(ui_tests)" ;; esac
is "the quiet part: its own flag, neither of the lane's, and no models" "$(grep '^ui flags' "$CALLS")" "ui flags: quiet=1 input= reset= models="
is "the quiet part: the target is required of its results" "$(calls "ci-require-tests.sh xcresult $RESULTS_DIR/Topo-ui-quiet.xcresult TopoUITests\$")" 1
is "the quiet part: the microphone's class is required out of them" "$(calls "ci-require-tests.sh absent $RESULTS_DIR/Topo-ui-quiet.xcresult TopoUITests/MicrophonePressTests\$")" 1
is "the quiet part: nothing is required by name" "$(calls 'ci-require-tests.sh named')" 0
is "the quiet part: its simulator is deleted" "$(calls 'xcrun simctl delete')" "$(calls 'xcrun simctl create')"
is "the quiet part: the app's data container is read on its own simulator" "$(grep -c "^xcrun simctl get_app_container UDID-topo-validate-ui-[0-9]* zone.hexagon.topo data$" "$CALLS")" 3
is "the quiet part: the container is read after the tests and before the simulator goes" \
  "$(grep -E '^xcrun simctl (get_app_container|shutdown|delete)|^xcodebuild test-without-building' "$CALLS" | cut -d' ' -f1-3 | tr '\n' '|')" \
  "xcrun simctl get_app_container|xcodebuild test-without-building -project|xcrun simctl get_app_container|xcrun simctl get_app_container|xcrun simctl shutdown|xcrun simctl delete|"
# Claude Code is in the container before any UI test, with the ledger that vouches for it, and is
# the same file after them: one the app downloaded in its place, or none, is red, and so is a copy
# that could not be placed, with no test run.
is "Claude Code: the kept copy and its digest are there when the tests start" "$(grep '^claude at the tests' "$CALLS")" 'claude at the tests: claude {"claude":"c1a0de"}'
is "Claude Code: the app is installed on the part's own simulator, before the tests" \
  "$(grep -E '^xcrun simctl install|^xcodebuild test-without-building' "$CALLS" | sed 's/-[0-9]* / /' | cut -d' ' -f1-5 | tr '\n' '|')" \
  "xcrun simctl install UDID-topo-validate-ui $PRODUCTS/Topo.app|xcodebuild test-without-building -project Topo.xcodeproj -scheme|"
for part in topo_ui topo_ui:mic launch; do
  suite "claude-$part" "$part"
  is "Claude Code, $part: placed too" "$status:$(grep '^claude at the tests' "$CALLS")" '0:claude at the tests: claude {"claude":"c1a0de"}'
done
for did in again gone; do
  FAKE_CLAUDE=$did suite "claude-$did" topo_ui:quiet
  is "Claude Code, $did under the tests: a failure" "$status:$(results)" "1:topo_ui:quiet=failure "
  is "Claude Code, $did under the tests: said" "$(grep -c 'did not keep the Claude Code placed' "$work/claude-$did.log")" 1
done
FAKE_NO_CLAUDE=1 suite claude-unfetched topo_ui:quiet
is "Claude Code not fetched: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
FAKE_PRODUCT=Missing.app suite claude-no-app topo_ui:quiet
is "no built app to place it in: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
FAKE_NO_CONTAINER=1 suite claude-no-container topo_ui:quiet
is "no container to place it in: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
# What the quiet part's tests fetched, in that container: a file under any model home is red
# and every one is named; folders with nothing in them are nothing fetched; a container, a
# folder on the way to a home or one in a home that cannot be read is red and named.
models() {  # models <case> <want status:results> <named, |-separated, or ""> [paths under the container, a trailing / a folder]
  local case="$1" want="$2" named="$3" path c="$work/models-$1.calls.container" one; shift 3
  chmod -R u+rwx "$c" 2>/dev/null; rm -rf "$c"
  for path in "$@"; do
    case "$path" in */) mkdir -p "$c/$path" ;; *) mkdir -p "$(dirname "$c/$path")"; : > "$c/$path" ;; esac
  done
  suite "models-$case" topo_ui:quiet
  chmod -R u+rwx "$c" 2>/dev/null
  is "the quiet part, $case: $want" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "$want:1"
  local IFS='|'
  for one in $named; do
    case "$(cat "$work/models-$case.log")" in *"$one"*) ok "the quiet part, $case: $one named" ;; *) fail "the quiet part, $case: $one not named: $(tail -5 "$work/models-$case.log")" ;; esac
  done
}
support="Library/Application Support"
models an-ears-file "1:topo_ui:quiet=failure " "$support/Models/parakeet-tdt-0.6b-v2/Encoder.mlmodelc/coremldata.bin" \
  "$support/Models/parakeet-tdt-0.6b-v2/Encoder.mlmodelc/coremldata.bin"
models a-voice-mid-copy "1:topo_ui:quiet=failure " "$support/Voice/phonon-40m-en.partial/host.safetensors" "$support/Voice/phonon-40m-en.partial/host.safetensors"
models the-ears-store "1:topo_ui:quiet=failure " "$support/Ear/parakeet-ultra/Encoder.mlmodelc/weights/weight.bin" \
  "$support/Ear/parakeet-ultra/Encoder.mlmodelc/weights/weight.bin"
models the-ears-partial-copy "1:topo_ui:quiet=failure " "$support/Ear/parakeet-ultra.partial/bundle.json" \
  "$support/Ear/parakeet-ultra.partial/bundle.json"
models a-spotter-before-its-home "1:topo_ui:quiet=failure " "$support/Models/parakeet-ctc-110m-coreml/vocab.json" "$support/Models/parakeet-ctc-110m-coreml/vocab.json"
models a-voices-record "1:topo_ui:quiet=failure " "$support/Voice/phonon-40m-en/.installed" "$support/Voice/phonon-40m-en/.installed"
models resume-data "1:topo_ui:quiet=failure " "$support/Models/parakeet-tdt-0.6b-v2/Encoder.mlmodelc/weights.bin.resume" "$support/Models/parakeet-tdt-0.6b-v2/Encoder.mlmodelc/weights.bin.resume"
models the-spotters-file "1:topo_ui:quiet=failure " "$support/FluidAudio/Models/parakeet-ctc-110m-coreml/vocab.json" \
  "$support/FluidAudio/Models/parakeet-ctc-110m-coreml/vocab.json"
models every-file-named "1:topo_ui:quiet=failure " \
  "$support/Models/parakeet-tdt-0.6b-v2/a.bin|$support/Models/parakeet-tdt-0.6b-v2/b.bin|$support/Voice/phonon-40m-en/c.bin|$support/FluidAudio/Models/x/d.bin" \
  "$support/Models/parakeet-tdt-0.6b-v2/a.bin" "$support/Models/parakeet-tdt-0.6b-v2/b.bin" "$support/Voice/phonon-40m-en/c.bin" "$support/FluidAudio/Models/x/d.bin"
models empty-homes "0:topo_ui:quiet=success " "No ear or voice model" "$support/Voice/phonon-40m-en/" "$support/FluidAudio/Models/"
models the-guests-downloads "0:topo_ui:quiet=success " "" "$support/Models/claude-code/claude" "$support/Models/alpine-bash/.verified.json"
models elsewhere-in-the-container "0:topo_ui:quiet=success " "" "$support/notes.json" "Library/Caches/x"
FAKE_NO_CONTAINER=last models no-container "1:topo_ui:quiet=failure " "could not be read"
UNREADABLE="$support/Voice/phonon-40m-en" models a-home-not-listable "1:topo_ui:quiet=failure " "could not be read|Voice/phonon-40m-en" "$support/Voice/phonon-40m-en/c.bin"
UNREADABLE="$support/Voice/phonon-40m-en/mimi" models a-folder-in-a-home-not-listable "1:topo_ui:quiet=failure " "could not be read|Voice/phonon-40m-en/mimi|$support/Voice/phonon-40m-en/c.bin" \
  "$support/Voice/phonon-40m-en/c.bin" "$support/Voice/phonon-40m-en/mimi/d.bin"
UNREADABLE="$support" models an-ancestor-not-enterable "1:topo_ui:quiet=failure " "could not be read|$support: cannot be listed or entered" "$support/Voice/phonon-40m-en/c.bin"
REQUIRE_RED=absent suite quiet-has-mic topo_ui:quiet
is "the quiet part with the microphone's class in its results: a failure" "$status:$(results)" "1:topo_ui:quiet=failure "
UI_TEST=1 suite quiet-red topo_ui:quiet
is "the quiet part red: a failure" "$status:$(results)" "1:topo_ui:quiet=failure "
# A route round TopoApplication, or its hold gone: no test is run, and it is named. The scan
# parses nothing, so the token in a comment or a string is refused as well.
loud() {  # loud <case> <named> <lines of the quiet class…>
  local case="$1" named="$2"; shift 2
  ui_source "$@"
  suite "quiet-$case" topo_ui:quiet
  is "the quiet part, $case: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
  case "$(cat "$work/quiet-$case.log")" in *"$named"*) ok "the quiet part, $case: named" ;; *) fail "the quiet part, $case: not named: $(tail -3 "$work/quiet-$case.log")" ;; esac
}
loud an-application-made "QuietTests.swift:4:let other = XCUIApplication()" 'let other = XCUIApplication()' 'other.launch()'
loud the-type-named "QuietTests.swift:4:func look(_ app: XCUIApplication) {}" 'func look(_ app: XCUIApplication) {}'
loud springboard-made-here "QuietTests.swift:4:" 'let alerts = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts'
loud in-a-comment "QuietTests.swift:4:// XCUIApplication() is not made here" '// XCUIApplication() is not made here'
loud in-a-block-comment "QuietTests.swift:5:XCUIApplication" '/*' 'XCUIApplication' '*/'
loud in-a-string "QuietTests.swift:4:" 'let note = "XCUIApplication"'
loud in-a-raw-string "QuietTests.swift:4:" 'let note = #"XCUIApplication"#'
loud in-a-multiline-string "QuietTests.swift:5:XCUIApplication" 'let note = """' 'XCUIApplication' '"""'
loud a-subclass "QuietTests.swift:4:final class Mine: XCUIApplication {}" 'final class Mine: XCUIApplication {}'
ui_source; printf '%s\n' 'let app = XCUIApplication()' > "$tree/Tests/ClientUI/MicrophonePressTests.swift"
suite quiet-in-the-microphones-file topo_ui:quiet
is "the quiet part, the token in the microphone's file: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
ui_source; mkdir -p "$tree/Tests/ClientUI/Deeper"; printf '%s\n' 'let app = XCUIApplication()' > "$tree/Tests/ClientUI/Deeper/Nested.swift"
suite quiet-in-a-folder-below topo_ui:quiet
is "the quiet part, the token in a file a folder down: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
ui_source; printf '%s\n' 'final class TopoApplication: XCUIApplication {}' > "$tree/Tests/ClientUI/TopoLaunch.swift"
suite quiet-no-marker topo_ui:quiet
is "the quiet part, TopoLaunch.swift without TOPO_QUIET_LANE: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
case "$(cat "$work/quiet-no-marker.log")" in *"does not name TOPO_QUIET_LANE"*) ok "the quiet part, no marker: named" ;; *) fail "the quiet part, no marker: not named" ;; esac
ui_source; rm "$tree/Tests/ClientUI/TopoLaunch.swift"
suite quiet-no-launch-file topo_ui:quiet
is "the quiet part with no TopoLaunch.swift: a failure, and no test run" "$status:$(results):$(ui_tests | wc -l | tr -d ' ')" "1:topo_ui:quiet=failure :0"
# What a suite sets of the environment is not the scan's to read: the hold is at the launch.
ui_source 'app.launchEnvironment["TOPO_DEBUG_EAR"] = "stub"' 'app.launch()'
suite quiet-environment-set-in-a-suite topo_ui:quiet
is "the quiet part, a suite setting the ear: runs, the hold being at the launch" "$status:$(results)" "0:topo_ui:quiet=success "
# The repository's own UI tests: the scan passes them, or the quiet part runs no test at all.
rm -rf "$tree/Tests/ClientUI"; cp -R "$root/Tests/ClientUI" "$tree/Tests/ClientUI"
suite quiet-the-repositorys-tests topo_ui:quiet
is "the quiet part over the repository's own UI tests: runs" "$status:$(results)" "0:topo_ui:quiet=success "
[ "$status" = 0 ] || sed -n '/name XCUIApplication outside/,$p' "$work/quiet-the-repositorys-tests.log" | head -20
# The microphone's part and the whole suite are not held to it: the lane is theirs.
ui_source 'let other = XCUIApplication()'
suite mic-loud-source topo_ui:mic
is "the microphone's part over the token: runs" "$status:$(results)" "0:topo_ui:mic=success "
suite whole-loud-source topo_ui
is "topo_ui whole over one: runs" "$status:$(results)" "0:topo_ui=success "
is "topo_ui whole: no quiet marker" "$(grep '^ui flags' "$CALLS")" "ui flags: quiet= input=1 reset=1 models="
ui_source

# The microphone part: that class alone, behind everything topo_ui has.
suite mic topo_ui:mic
is "the microphone part: exits 0" "$status" 0
is "the microphone part: a result of its own name" "$(results)" "topo_ui:mic=success "
is "the microphone part: the hold, then the lane" "$(grep -E '^(caffeinate|ci-audio-lane.sh start)' "$CALLS" | sed 's/ -w [0-9]*$/ -w <pid>/' | tr '\n' '|')" "caffeinate -d -w <pid>|ci-audio-lane.sh start|"
is "the microphone part: the lane is checked before and after, and stopped" "$(grep -c '^ci-audio-lane.sh check' "$CALLS"):$(calls 'ci-audio-lane.sh stop')" "2:1"
is "the microphone part: the grants are cleared" "$(calls 'xcrun simctl privacy')" 1
case "$(ui_tests)" in *" -only-testing:TopoUITests/MicrophonePressTests -skip-testing:$ear -resultBundlePath $RESULTS_DIR/Topo-ui-mic.xcresult") ok "the microphone part: its class alone, the real ear left out on the fast lane" ;; *) fail "the microphone part: $(ui_tests)" ;; esac
is "the microphone part: both flags" "$(grep '^ui flags' "$CALLS")" "ui flags: quiet= input=1 reset=1 models="
is "the microphone part: the target and the class are required of its results" "$(calls "ci-require-tests.sh xcresult $RESULTS_DIR/Topo-ui-mic.xcresult TopoUITests\$"):$(calls "ci-require-tests.sh named $RESULTS_DIR/Topo-ui-mic.xcresult TopoUITests/MicrophonePressTests\$")" "1:1"
is "the microphone part: nothing is required out" "$(calls 'ci-require-tests.sh absent')" 0
# A red microphone part, macOS having asked whether the Simulator may use the microphone: said,
# naming who answers it; with no such prompt, or a green part, the log is not read for it.
UI_TEST=1 FAKE_TCC_PROMPT=1 suite mic-prompt topo_ui:mic
is "a red microphone part over a Simulator prompt: a failure" "$status:$(results)" "1:topo_ui:mic=failure "
grep -q "error: macOS asked on this Mac's screen whether the Simulator (com.apple.CoreSimulator.SimulatorTrampoline) may use the microphone" "$work/mic-prompt.log" && ok "a red microphone part over a Simulator prompt: said" || fail "a red microphone part over a Simulator prompt: $(grep error: "$work/mic-prompt.log")"
UI_TEST=1 suite mic-red topo_ui:mic
grep -q "may use the microphone" "$work/mic-red.log" && fail "a red microphone part, no prompt: a prompt named" || ok "a red microphone part, no prompt: none named"
FAKE_TCC_PROMPT=1 suite mic-green topo_ui:mic
is "a green microphone part: the log is not read" "$status:$(calls 'log show')" "0:0"
REQUIRE_RED=named suite mic-absent topo_ui:mic
is "the microphone part without its class in its results: a failure" "$status:$(results)" "1:topo_ui:mic=failure "
LANE=full suite mic-full topo_ui:mic
case "$(ui_tests)" in *" -only-testing:TopoUITests/MicrophonePressTests -resultBundlePath $RESULTS_DIR/Topo-ui-mic.xcresult") ok "the microphone part, full lane: its class whole" ;; *) fail "the microphone part, full lane: $(ui_tests)" ;; esac
is "the microphone part, full lane: the models" "$(grep '^ui flags' "$CALLS")" "ui flags: quiet= input=1 reset=1 models=$work/cache/ear-models"
is "the microphone part, full lane: the real ear is required by name" "$(calls "ci-require-tests.sh named $RESULTS_DIR/Topo-ui-mic.xcresult $ear\$")" 1

# `launch`: the quiet part's run with the one class in it, required by name.
LANE=full suite launch launch
is "launch: exits 0, a result of its own name" "$status:$(results)" "0:launch=success "
is "launch: no lane, no hold on the display, no models, no grants cleared" "$(calls ci-audio-lane.sh):$(calls caffeinate):$(calls fetch-ear-models.sh):$(calls 'xcrun simctl privacy')" "0:0:0:0"
case "$(ui_tests)" in *" -only-testing:TopoUITests/QuietLaneTests -resultBundlePath $RESULTS_DIR/Topo-ui-launch.xcresult") ok "launch: the one class, and nothing else" ;; *) fail "launch: $(ui_tests)" ;; esac
is "launch: the quiet flag" "$(grep '^ui flags' "$CALLS")" "ui flags: quiet=1 input= reset= models="
is "launch: the class is required of its results" "$(calls "ci-require-tests.sh named $RESULTS_DIR/Topo-ui-launch.xcresult TopoUITests/QuietLaneTests\$")" 1
is "launch: its simulator is deleted" "$(calls 'xcrun simctl delete')" "$(calls 'xcrun simctl create')"
UI_TEST=1 suite launch-red launch
is "launch, the app not opening: a failure" "$status:$(results)" "1:launch=failure "
REQUIRE_RED=named suite launch-absent launch
is "launch without its class in its results: a failure" "$status:$(results)" "1:launch=failure "
[ -f "$root/Tests/ClientUI/QuietLaneTests.swift" ] && ok "launch: the class it names is there" || fail "launch: Tests/ClientUI/QuietLaneTests.swift is gone"

# The two parts in one call: quiet first, each its own result; and the whole suite is as it was.
suite parts topo_ui:mic topo_ui:quiet
is "both parts: quiet, then the microphone's" "$status:$(results)" "0:topo_ui:quiet=success topo_ui:mic=success "
is "both parts: one lane" "$(calls 'ci-audio-lane.sh start')" 1
suite whole topo_ui
case "$(ui_tests)" in *" -only-testing:TopoUITests -skip-testing:$ear -resultBundlePath $RESULTS_DIR/Topo-ui.xcresult") ok "topo_ui whole: the target in one run" ;; *) fail "topo_ui whole: $(ui_tests)" ;; esac
is "topo_ui whole: one result, under its own name" "$(results)" "topo_ui=success "
is "topo_ui whole: nothing is required out or by class" "$(calls 'ci-require-tests.sh absent'):$(calls 'ci-require-tests.sh named')" "0:0"
suite no-part topo_ui:loud
is "a part that is none: exits 2 and runs nothing" "$status:$(wc -l < "$CALLS" | tr -d ' ')" "2:0"

# No lane, no hold: the display is this Mac's own business under the other suites.
suite no-lane topo_unit others
is "no UI suite: the display is not held" "$(calls caffeinate)" 0

# A hold that did not start, or took no assertion: no lane, and red by name.
for broken in dies unheld; do
  FAKE_HOLD=$broken suite "hold-$broken" topo_ui
  is "a hold that $broken: exits 1" "$status" 1
  is "a hold that $broken: topo_ui is a failure" "$(results)" "topo_ui=failure "
  is "a hold that $broken: no lane is started" "$(calls 'ci-audio-lane.sh start')" 0
  grep -q 'the display could not be held on' "$work/hold-$broken.log" && ok "a hold that $broken: it is said" || fail "a hold that $broken: $(tail -3 "$work/hold-$broken.log")"
done
# One that ended under the tests: red, the lane stopped.
FAKE_HOLD=ends suite hold-ends topo_ui
is "a hold that ended under the tests: exits 1" "$status" 1
is "a hold that ended under the tests: topo_ui is a failure" "$(results)" "topo_ui=failure "
is "a hold that ended under the tests: the lane is stopped" "$(calls 'ci-audio-lane.sh stop')" 1
grep -q "the display's hold .* ended under the tests" "$work/hold-ends.log" && ok "a hold that ended under the tests: it is said" || fail "a hold that ended under the tests: $(tail -3 "$work/hold-ends.log")"
# One that ended after the lane started and before the tests: no test is run.
FAKE_HOLD=ends-before suite hold-ends-before topo_ui
is "a hold that ended before the tests: exits 1" "$status" 1
is "a hold that ended before the tests: topo_ui is a failure" "$(results)" "topo_ui=failure "
is "a hold that ended before the tests: no test is run" "$(calls 'xcodebuild test-without-building')" 0
is "a hold that ended before the tests: the lane is stopped" "$(calls 'ci-audio-lane.sh stop')" 1
grep -q "the display's hold .* ended before the tests began" "$work/hold-ends-before.log" && ok "a hold that ended before the tests: it is said" || fail "a hold that ended before the tests: $(tail -3 "$work/hold-ends-before.log")"

# A start that failed may have pinned the devices and left a feeder: it is stopped.
LANE_START=1 suite lane-failed topo_ui
is "lane start failed: exits 1" "$status" 1
is "lane start failed: topo_ui is a failure" "$(results)" "topo_ui=failure "
is "lane start failed: the lane is stopped" "$(calls 'ci-audio-lane.sh stop')" 1
is "lane start failed: no test ran" "$(calls 'xcodebuild test-without-building')" 0

# A start that refused found another run's lane: not this run's to stop.
LANE_START=3 suite lane-theirs topo_ui
is "another run's lane: exits 1" "$status" 1
is "another run's lane: left alone" "$(calls 'ci-audio-lane.sh stop')" 0

# A red test run: that suite is a failure, the lane is still stopped, the next suite still runs.
UI_TEST=1 suite ui-red topo_ui others
is "red UI run: exits 1" "$status" 1
is "red UI run: topo_ui failed, others ran and passed" "$(results)" "topo_ui=failure others=success "
is "red UI run: the lane is stopped" "$(calls 'ci-audio-lane.sh stop')" 1

# The unit suite's simulator is booted once, the grants made on it as it first comes up, and
# shut down only as the run ends and deletes it.
suite unit-boot topo_unit
is "unit suite: exits 0" "$status" 0
is "unit suite: its simulator is booted once" "$(calls 'xcrun simctl boot ')" 1
is "unit suite: and shut down once, as the run deletes it" "$(calls 'xcrun simctl shutdown')" 1
is "unit suite: the shutdown is after the tests" "$(grep -E '^xcrun simctl shutdown|^xcodebuild test-without-building' "$CALLS" | cut -d' ' -f1-3 | tr '\n' '|')" "xcodebuild test-without-building -project|xcrun simctl shutdown|"
is "unit suite: Silero's detector alone is fetched, into the ear's cache" "$(grep '^fetch-ear-models.sh' "$CALLS" | sed "s|$work/cache|<cache>|")" "fetch-ear-models.sh <cache>/ear-models silero-vad-coreml"
is "unit suite: and handed to the tests" "$(grep '^unit models' "$CALLS" | sed "s|$work/cache|<cache>|")" "unit models=<cache>/ear-models"
is "unit suite: the host's own ear held at loading" "$(grep '^unit ear' "$CALLS")" "unit ear=loading"

# A photos grant that is not full access would put a prompt up under the tests: no test runs.
PHOTOS_GRANT="2|1" suite photos-grant topo_unit
is "photos grant not full access: exits 1" "$status" 1
is "photos grant not full access: topo_unit is a failure" "$(results)" "topo_unit=failure "
is "photos grant not full access: no test ran" "$(calls 'xcodebuild test-without-building')" 0

# The scripts' tests alone: each of them, and nothing generated, built, booted or prepared,
# on a Mac whose toolchain is off its pin as on any other. `others` runs the same tests.
tests_named="$(ls "$tree/scripts/tests" | wc -l | tr -d ' ')"
FAKE_XCODE=99.0 suite scripts-alone scripts
is "scripts alone: exits 0" "$status" 0
is "scripts alone: a success" "$(results)" "scripts=success "
# The list is the directory: a test added to scripts/tests and to no list is run by nothing.
is "every test in scripts/tests is one the suite names" \
  "$(cd "$root/scripts/tests" && ls ./*-test.sh | sed 's|^\./||; s|-test\.sh$||' | sort | tr '\n' ' ')" \
  "$(sed -n '/^ *for test in /,/; do$/p' "$root/scripts/mac-suite.sh" | tr -d '\\' | sed 's/^ *for test in//; s/; do$//' | tr -s ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ')"
is "scripts alone: every script's test ran" "$(grep -c -- '-test.sh' "$CALLS")" "$tests_named"
is "scripts alone: nothing generated, built, booted or prepared" "$(grep -cE '^(xcodegen|xcodebuild|xcrun|swift|build-ish\.sh|ci-audio-lane\.sh|model-manifest\.sh) ' "$CALLS")" 0
is "others: every script's test runs there too" "$(grep -c -- '-test.sh' "$work/green.calls")" "$tests_named"
fake "$tree/scripts/tests/janitor-test.sh" 'exit 1'
suite scripts-red scripts
is "a script's test red: exits 1" "$status" 1
is "a script's test red: scripts is a failure" "$(results)" "scripts=failure "
is "a script's test red: the others still ran" "$(grep -c -- '-test.sh' "$CALLS")" "$tests_named"
suite others-red others
is "a script's test red: others is a failure too" "$(results)" "others=failure "
fake "$tree/scripts/tests/janitor-test.sh" 'exit 0'
rm -f "$tree/scripts/tests/review-cap-test.sh"
suite scripts-missing scripts
is "a script's test missing: scripts is a failure" "$(results)" "scripts=failure "
fake "$tree/scripts/tests/review-cap-test.sh" 'exit 0'

# The tests run at once: two of them each wait, bounded, for the other to have started; run
# one after the other, the first would end before the second began and never see it. Each
# fake says a line of its own, and the suite's log has every one under its heading, in the
# order named: a suite that dropped a test's output, or printed it under another heading,
# would fail here.
mkdir -p "$work/meet"
named="$(sed -n '/^ *for test in /,/; do$/p' "$root/scripts/mac-suite.sh" | tr -d '\\' | sed 's/^ *for test in//; s/; do$//' | tr -s ' ' '\n' | sed '/^$/d')"
for name in $named; do fake "$tree/scripts/tests/$name-test.sh" "echo 'out of $name'; exit 0"; done
fake "$tree/scripts/tests/review-cap-test.sh" "echo 'out of review-cap'; touch '$work/meet/review-cap'; for _ in \$(seq 50); do [ -e '$work/meet/review-prompt' ] && exit 0; perl -e 'select(undef,undef,undef,0.1)'; done; exit 1"
fake "$tree/scripts/tests/review-prompt-test.sh" "echo 'out of review-prompt'; touch '$work/meet/review-prompt'; for _ in \$(seq 50); do [ -e '$work/meet/review-cap' ] && exit 0; perl -e 'select(undef,undef,undef,0.1)'; done; exit 1"
suite scripts-at-once scripts
is "the tests run at once: two that wait for each other both pass" "$status:$(results)" "0:scripts=success "
is "the tests run at once: a log of its own for each" "$(ls "$RESULTS_DIR"/script-*.log | wc -l | tr -d ' ')" "$tests_named"
is "the tests run at once: every test's line is in the suite's log under its heading, in the order named" \
  "$(grep -E '^==> scripts/tests/.*-test.sh$|^out of ' "$work/scripts-at-once.log" | tr '\n' '|')" \
  "$(for name in $named; do printf '==> scripts/tests/%s-test.sh|out of %s|' "$name" "$name"; done)"
for name in $named; do fake "$tree/scripts/tests/$name-test.sh" 'exit 0'; done

# A signal while the tests run ends every one still going and what it started: one fake is
# waiting on a child of its own, which a signal to the fake alone would leave running. The
# tests are in one process group of their own, led by a subshell of the run, and what the run
# signals it finds on bash's job table and says in the line it ends with: the one group, and
# no test by its pid, so the pid of a test that has ended, which the Mac may have given to
# another process since, is signalled by nothing.
mkdir -p "$work/sleepers"
fake "$tree/scripts/tests/janitor-test.sh" "sh -c \"echo \\\$\\\$ > '$work/sleepers/janitor.child'; exec sleep 60\" & echo \$\$ > '$work/sleepers/janitor'; wait"
fake "$tree/scripts/tests/validate-host-test.sh" "echo \$\$ > '$work/sleepers/validate-host'; exec sleep 60"
export CALLS="$work/scripts-signal.calls" RESULTS_DIR="$work/scripts-signal.results"
: > "$CALLS"
(cd "$tree" && PATH="$work/bin:$PATH" exec scripts/mac-suite.sh --lane fast --results "$RESULTS_DIR" --cache "$work/cache" scripts) \
  > "$work/scripts-signal.log" 2>&1 &
pid=$!
running=$pid
for _ in $(seq 100); do [ -s "$work/sleepers/janitor" ] && [ -s "$work/sleepers/janitor.child" ] && [ -s "$work/sleepers/validate-host" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
leaders="$(cat "$work/sleepers/janitor" "$work/sleepers/validate-host" 2>/dev/null | tr '\n' ' ')"
child="$(cat "$work/sleepers/janitor.child" 2>/dev/null)"
is "signal during the tests: both tests are on the pids file" \
  "$(for p in $leaders; do grep -cx "$p" "$RESULTS_DIR/mac-suite.pids" 2>/dev/null; done | tr '\n' ' ')" "1 1 "
group="$(ps -o pgid= -p "${leaders%% *}" 2>/dev/null | tr -d ' ')"
is "signal during the tests: the tests are in a group of their own, led by a subshell of the run that is on the pids file" \
  "$(ps -o ppid= -p "$group" 2>/dev/null | tr -d ' '):$(grep -cx "$group" "$RESULTS_DIR/mac-suite.pids" 2>/dev/null)" "$pid:1"
is "signal during the tests: both tests and the child are in that group" "$(for p in $leaders $child; do ps -o pgid= -p "$p" 2>/dev/null | tr -d ' '; done | sort -u | tr '\n' ' ')" "$group "
kill -TERM "$pid"
for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
wait "$pid"; status=$?
running=""
is "signal during the tests: exits 143" "$status" 143
for _ in $(seq 30); do alive=0; for p in $leaders $child; do kill -0 "$p" 2>/dev/null && alive=1; done; [ "$alive" = 0 ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
left=""; for p in $leaders $child; do kill -0 "$p" 2>/dev/null && { left="$left $p"; kill "$p" 2>/dev/null; }; done
[ -z "$left" ] && ok "signal during the tests: every test still going, and the child one was waiting on, ended with the run" || fail "signal during the tests: pids$left outlived the run"
is "signal during the tests: the run signalled the tests' group and nothing else" \
  "$(sed -n 's/^error: mac-suite.sh was ended by a signal; it signalled process group \(.*\)\.$/\1/p' "$work/scripts-signal.log")" "$group"
fake "$tree/scripts/tests/janitor-test.sh" 'exit 0'
fake "$tree/scripts/tests/validate-host-test.sh" 'exit 0'

# A signal that lands as soon as the first test has started, while the subshell may still be
# starting the rest and before the run has waited on anything, ends the run and everything of
# the tests' group: the first test named sends the run its signal as its first act, then sleeps.
# Where the signal lands between the subshell's start and the run's wait for it is not chosen
# here; what holds is that there is no step after the start a signal can precede, so the group
# is signalled wherever it lands.
mkdir -p "$work/early"
fake "$tree/scripts/tests/ci-audio-lane-test.sh" "echo \$\$ > '$work/early/first'; kill -TERM \"\$(sed -n 1p '$work/scripts-early.results/mac-suite.pids')\"; exec sleep 60"
export CALLS="$work/scripts-early.calls" RESULTS_DIR="$work/scripts-early.results"
: > "$CALLS"
(cd "$tree" && PATH="$work/bin:$PATH" exec scripts/mac-suite.sh --lane fast --results "$RESULTS_DIR" --cache "$work/cache" scripts) \
  > "$work/scripts-early.log" 2>&1 &
pid=$!
running=$pid
for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
wait "$pid"; status=$?
running=""
is "signal as the tests start: exits 143" "$status" 143
first="$(cat "$work/early/first" 2>/dev/null)"
group="$(sed -n 's/^error: mac-suite.sh was ended by a signal; it signalled process group \(.*\)\.$/\1/p' "$work/scripts-early.log")"
is "signal as the tests start: the run signalled one process group" "$(echo "$group" | wc -w | tr -d ' ')" 1
for _ in $(seq 30); do [ -z "$(pgrep -g "${group:-0}" 2>/dev/null)" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
left="$(pgrep -g "${group:-0}" 2>/dev/null | tr '\n' ' ')"
[ -n "$group" ] && [ -z "$left" ] && ! kill -0 "$first" 2>/dev/null \
  && ok "signal as the tests start: nothing of the tests' group, the first test included, outlived the run" \
  || { fail "signal as the tests start: pids $left$(kill -0 "$first" 2>/dev/null && echo " $first") outlived the run"; for p in $left; do kill "$p" 2>/dev/null; done; kill "$first" 2>/dev/null; }
fake "$tree/scripts/tests/ci-audio-lane-test.sh" 'exit 0'

# A toolchain off its pin: no suite runs, and each one asked for is a failure.
FAKE_XCODE=99.0 suite off-pin topo_unit others
is "off the pin: exits 1" "$status" 1
is "off the pin: each suite a failure" "$(results)" "topo_unit=failure others=failure "
is "off the pin: nothing built or tested" "$(grep -c '^xcodebuild .*\(build\|test\)' "$CALLS")" 0

# Generation that changes the committed project: no suite runs, each one asked for is a failure,
# and the log names the file. The same for a scheme the commit does not hold, and for a git that
# cannot say.
for drift in pbxproj scheme workspace renamed ignored; do
  FAKE_DRIFT="$drift" suite "drift-$drift" topo_unit others
  is "drift ($drift): exits 1" "$status" 1
  is "drift ($drift): each suite a failure" "$(results)" "topo_unit=failure others=failure "
  is "drift ($drift): nothing built or tested" "$(grep -c '^xcodebuild .*\(build\|test\)' "$CALLS")" 0
  case "$drift" in
    renamed | ignored) said='generates .*TopoNext\.xcodeproj, not the Topo\.xcodeproj' ;;
    *) said='changes the committed Topo.xcodeproj' ;;
  esac
  grep -q "$said" "$work/drift-$drift.log" && grep -q '\.xcodeproj' "$work/drift-$drift.log" \
    && ok "drift ($drift): the log says so and names the project" || fail "drift ($drift): the log does not say so: $(cat "$work/drift-$drift.log")"
  git -C "$tree" checkout -q -- Topo.xcodeproj
  git -C "$tree" ls-files --error-unmatch Topo.xcodeproj/project.xcworkspace/contents.xcworkspacedata >/dev/null 2>&1 \
    || rm -f "$tree/Topo.xcodeproj/project.xcworkspace/contents.xcworkspacedata"
  rm -f "$tree/Topo.xcodeproj/xcshareddata/xcschemes/New.xcscheme" "$tree/TopoNext.xcodeproj/project.pbxproj" "$tree/build/TopoNext.xcodeproj/project.pbxproj"
done
# Untracked files hidden by the configuration are still drift; the workspace's pins are not.
git -C "$tree" config status.showUntrackedFiles no
FAKE_DRIFT=scheme suite drift-hidden topo_unit
is "drift (an untracked scheme, untracked files hidden): exits 1" "$status" 1
git -C "$tree" config --unset status.showUntrackedFiles
rm -f "$tree/Topo.xcodeproj/xcshareddata/xcschemes/New.xcscheme"
FAKE_DRIFT=resolved suite drift-resolved topo_unit
is "the workspace's pins rewritten: not drift" "$status" 0 || cat "$work/drift-resolved.log" >&2
git -C "$tree" checkout -q -- Topo.xcodeproj 2>/dev/null || true
rm -f "$tree/Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
GIT_DIR="$work/no-repository" suite drift-unknown topo_unit
is "drift unknown (git cannot say): exits 1" "$status" 1
is "drift unknown: the suite a failure" "$(results)" "topo_unit=failure "
grep -q 'git could not say' "$work/drift-unknown.log" && ok "drift unknown: the log says git could not say" \
  || fail "drift unknown: $(cat "$work/drift-unknown.log")"

# xcode_app <dir> <name> <version> — an installed Xcode as the locator reads it.
# Its git is the real one, which the drift check asks through the /usr/bin shim under DEVELOPER_DIR.
# The fake Xcodes hold no git, and /usr/bin/git asks DEVELOPER_DIR's: the run is given the real one.
real_git="$(xcrun --find git)"
printf '#!/bin/sh\nexec %q "$@"\n' "$real_git" > "$work/bin/git"
chmod +x "$work/bin/git"
xcode_app() {
  mkdir -p "$1/$2/Contents/Developer/usr/bin"
  plutil -create xml1 "$1/$2/Contents/version.plist"
  plutil -insert CFBundleShortVersionString -string "$3" "$1/$2/Contents/version.plist"
}
xcode_app "$work/apps-beside" Xcode.app 26.4
xcode_app "$work/apps-beside" Xcode-pinned.app "$pin"
xcode_app "$work/apps-other" Xcode.app 26.4
xcode_app "$work/apps-other" Xcode-99.app 99.0
xcode_app "$work/apps-broken" Xcode-half.app "$pin"
: > "$work/apps-broken/Xcode-half.app/Contents/Developer/broken"
xcode_app "$work/apps-broken" Xcode-pinned.app "$pin"
mkdir -p "$work/apps-empty"
# The pinned Xcode selected: the run uses it, and no DEVELOPER_DIR is set.
XCODE_APPS="$work/apps-beside" suite pin-selected topo_unit
is "pin selected: exits 0" "$status" 0
is "pin selected: built with the selected Xcode" "$(sort -u "$CALLS.developer")" "selected"
# The first simctl call, which a CoreSimulator newer than its loaded service refuses once, is
# the toolchain's own and not a suite's.
is "pin selected: the first simctl call is the toolchain's" "$(grep -m1 '^xcrun ' "$CALLS")" "xcrun simctl list runtimes"
# The pinned Xcode beside another selected one: everything the run starts is pointed at it.
FAKE_XCODE=26.4 XCODE_APPS="$work/apps-beside" suite pin-beside topo_unit
is "pin beside the selected Xcode: exits 0" "$status" 0
is "pin beside the selected Xcode: built with it" "$(sort -u "$CALLS.developer")" "$work/apps-beside/Xcode-pinned.app/Contents/Developer"
grep -q "^DEVELOPER_DIR=$work/apps-beside/Xcode-pinned.app/Contents/Developer$" "$work/pin-beside.log" \
  && ok "pin beside the selected Xcode: the log names it" || fail "pin beside the selected Xcode: the log does not name it: $(grep DEVELOPER_DIR "$work/pin-beside.log")"
# A bundle that names the pin and whose xcodebuild does not run is passed over for the next.
FAKE_XCODE=26.4 XCODE_APPS="$work/apps-broken" suite pin-half topo_unit
is "pin beside a half-copied one: exits 0" "$status" 0
is "pin beside a half-copied one: built with the whole one" "$(sort -u "$CALLS.developer")" "$work/apps-broken/Xcode-pinned.app/Contents/Developer"
rm -r "$work/apps-broken/Xcode-pinned.app"
FAKE_XCODE=26.4 XCODE_APPS="$work/apps-broken" suite pin-half-alone topo_unit
is "only a half-copied pin: exits 1" "$status" 1
grep -q "(found: Xcode-half.app $pin, whose xcodebuild does not say so)" "$work/pin-half-alone.log" \
  && ok "only a half-copied pin: refused, naming it" || fail "only a half-copied pin: $(grep error: "$work/pin-half-alone.log")"
FAKE_XCODE=26.4 XCODE_APPS="$work/apps-empty" suite pin-nothing topo_unit
grep -q "(found: nothing)" "$work/pin-nothing.log" && ok "no Xcode at all under the root: found nothing" || fail "no Xcode at all: $(grep error: "$work/pin-nothing.log")"
# No pinned Xcode anywhere: refused, naming what was found.
FAKE_XCODE=26.4 XCODE_APPS="$work/apps-other" suite pin-none topo_unit
is "no pinned Xcode: exits 1" "$status" 1
is "no pinned Xcode: nothing built" "$(cat "$CALLS.developer" 2>/dev/null)" ""
grep -q "error: this Mac's selected Xcode is 'Xcode 26.4', not Xcode $pin, and no Xcode\*.app under $work/apps-other is (found: Xcode-99.app 99.0; Xcode.app 26.4)" "$work/pin-none.log" \
  && ok "no pinned Xcode: refused, naming what it found" || fail "no pinned Xcode: $(grep error: "$work/pin-none.log")"

# signalled <case> <where> <suite> — starts the run, waits for it to reach the held command, sends
# it a TERM by the pid it recorded, and waits for it to end. The held command's marker is $HOLD.
signalled() {
  local name="$1" pid
  export HOLD="$work/$name.hold" HOLD_AT="$2"
  CALLS="$work/$name.calls" RESULTS_DIR="$work/$name.results"
  export CALLS RESULTS_DIR
  : > "$CALLS"
  (cd "$tree" && PATH="$work/bin:$PATH" exec scripts/mac-suite.sh --lane fast --results "$RESULTS_DIR" --cache "$work/cache" "$3") \
    > "$work/$name.log" 2>&1 &
  pid=$!
  running=$pid
  for _ in $(seq 300); do [ -s "$HOLD" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
  [ -s "$HOLD" ] || fail "$name: the run never reached the held command"
  held="$(cat "$HOLD" 2>/dev/null)"
  is "$name: the run's pid is the first on record" "$(sed -n 1p "$RESULTS_DIR/mac-suite.pids" 2>/dev/null)" "$pid"
  kill -TERM "$pid"
  # A command the run is waiting on under `run` ends it at once. One it called in the foreground
  # (the lane's start) is waited out by bash before the trap runs, so that one is let finish.
  for _ in $(seq 30); do kill -0 "$pid" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
  if kill -0 "$pid" 2>/dev/null; then waited=yes; rm -f "$HOLD"; else waited=no; fi
  wait "$pid"; status=$?
  running=""
  unset HOLD HOLD_AT
}

# A signal while the lane is starting: the start is waited out, and the lane it left is stopped.
signalled lane-signal lane topo_ui
is "signal during the lane's start: exits 143" "$status" 143
is "signal during the lane's start: the lane is stopped" "$(calls 'ci-audio-lane.sh stop')" 1
rm -f "$work/lane-signal.hold"

# The same signal while the start is refusing another run's lane: that lane is left alone.
LANE_START=3 signalled lane-signal-theirs lane topo_ui
is "signal during a start that refuses: exits 143" "$status" 143
is "signal during a start that refuses: the other run's lane is left alone" "$(calls 'ci-audio-lane.sh stop')" 0
rm -f "$work/lane-signal-theirs.hold"

# A signal while a bounded command runs: the command itself ends, not a shell left waiting on it,
# and the simulators the run made are deleted.
signalled bounded-signal swift others
is "signal during a bounded command: exits 143" "$status" 143
is "signal during a bounded command: ends without waiting the command out" "$waited" no
# The perl passes the run's TERM on after its own listing, so the command ends a moment after the run.
if [ -z "$held" ] || ! until_true sh -c '! kill -0 "$1" 2>/dev/null' _ "$held"; then
  fail "signal during a bounded command: pid $held outlived the run"
  kill "$held" 2>/dev/null
else
  ok "signal during a bounded command: the command ended with the run"
fi
rm -f "$work/bounded-signal.hold"
is "signal during a bounded command: its pids file is gone" "$([ -e "$work/bounded-signal.results/mac-suite.pids" ] && echo there || echo gone)" gone

# The bound itself, on the script's own `bounded` with a bound of a second: a command that holds
# on past it is ended at the bound with its child and its child's child, says so, and exits 142;
# a TERM or a HUP to the pid `run` records ends the command's whole tree; a command's own exit
# and a signal that ended it pass through; a TERM the moment the perl starts never leaves the
# command running; and a listing of the processes that never answers ends the command all the
# same, at the listing's own bound, saying its descendants may still be running.
bound_fn="$(sed -n '/^bounded() {/,/^}/p' "$root/scripts/mac-suite.sh")"
bounded_bg() { exec bash -c "$bound_fn"'
bounded "$@"' bounded "$@"; }  # exec: a caller's `&` records the perl's own pid, as `run` does
bounded_case() {  # bounded_case <seconds> <script>: its exit in $status, stderr in $said
  said="$(bounded_bg "$1" bash -c "$2" 2>&1 >/dev/null)" && status=0 || status=$?
}
dead() { ! kill -0 "$1" 2>/dev/null; }
# A command with a child, and a child of that child, each noting its pid; nothing holds the capture.
family() { echo "bash -c 'sleep 61 >/dev/null 2>&1 & echo \$! > $work/$1.grandchild; wait' >/dev/null 2>&1 & echo \$! > $work/$1.child; exec sleep 60 >/dev/null 2>&1"; }
both_gone() { local who
  for who in child grandchild; do
    until_true dead "$(cat "$work/$1.$who" 2>/dev/null || echo 1)" && ok "$2: the command's $who is ended" || { fail "$2: its $who outlived it"; kill "$(cat "$work/$1.$who")" 2>/dev/null; }
  done
}
started=$(date +%s)
bounded_case 1 "$(family bound-past)"
elapsed=$(( $(date +%s) - started ))
is "bounded, past its bound: exits 142" "$status" 142
[ "$elapsed" -le 4 ] && ok "bounded, past its bound: ends at the bound" || fail "bounded, past its bound: took $elapsed s for a bound of 1"
both_gone bound-past "bounded, past its bound"
case "$said" in *"error: bash ran past its bound of 1 s; it and the processes under it were ended."*) ok "bounded, past its bound: it is said" ;; *) fail "bounded, past its bound: $said" ;; esac
bounded_case 30 'exit 3'
is "bounded, a command's own exit: passed through" "$status" 3
bounded_case 30 'kill -TERM $$'
is "bounded, a command a signal ended: 128 and the signal" "$status" 143
for signal in TERM HUP; do
  bounded_bg 30 bash -c "$(family "bound-$signal")" >/dev/null 2>&1 &
  recorded=$!
  until_true test -s "$work/bound-$signal.grandchild"
  kill "-$signal" "$recorded"; wait "$recorded"; status=$?
  is "bounded, a $signal to the recorded pid: exits as its command did" "$status" "$((128 + $(kill -l "$signal")))"
  both_gone "bound-$signal" "bounded, a $signal to the recorded pid"
done
# A TERM the moment the perl starts, before its handlers could stand: the command never runs on
# without it. A hundred tries, each command marked by its own argument, every one ended.
for n in $(seq 100); do
  bounded_bg 30 /bin/sleep "77.$$$n" &
  early=$!
  perl -e "select(undef,undef,undef,0.00$((n % 10)))"
  kill -TERM "$early"; wait "$early" 2>/dev/null
done
perl -e 'select(undef,undef,undef,0.3)'
left="$(ps -axo pid=,args= | awk -v mark="77.$$" '$2 == "/bin/sleep" && index($3, mark) == 1 { print $1 }')"
[ -z "$left" ] && ok "bounded, a TERM as it starts: no command outlives it" || { fail "bounded, a TERM as it starts: $(echo $left | wc -w | tr -d ' ') left running"; kill $left 2>/dev/null; }
# A listing that never answers: the command is ended at the listing's bound, and that is said.
printf '#!/bin/sh\nexec sleep 60\n' > "$work/stalled-ps"; chmod +x "$work/stalled-ps"
started=$(date +%s)
said="$(TOPO_SUITE_PS="$work/stalled-ps" bounded_bg 1 bash -c "echo \$\$ > $work/bound-stalled.child; exec sleep 60 >/dev/null 2>&1" 2>&1 >/dev/null)" && status=0 || status=$?
elapsed=$(( $(date +%s) - started ))
is "bounded, a listing that never answers: exits 142" "$status" 142
[ "$elapsed" -le 16 ] && ok "bounded, a listing that never answers: ends at the listing's bound" || fail "bounded, a listing that never answers: took $elapsed s"
until_true dead "$(cat "$work/bound-stalled.child" 2>/dev/null || echo 1)" && ok "bounded, a listing that never answers: the command is ended" || fail "bounded, a listing that never answers: the command outlived it"
case "$said" in *"it was ended, but the processes under it could not be listed and may still be running."*) ok "bounded, a listing that never answers: it is said" ;; *) fail "bounded, a listing that never answers: $said" ;; esac
# A TERM while the listing would never answer: the command has it at the listing's bound, and that is said.
TOPO_SUITE_PS="$work/stalled-ps" bounded_bg 30 bash -c "echo \$\$ > $work/bound-stalled-term.child; exec sleep 60 >/dev/null 2>&1" 2> "$work/bound-stalled-term.err" &
recorded=$!
until_true test -s "$work/bound-stalled-term.child"
kill -TERM "$recorded"
UNTIL_TRUE_TRIES=150 until_true dead "$(cat "$work/bound-stalled-term.child")" && ok "bounded, a TERM while the listing never answers: the command ends at the listing's bound" || { fail "bounded, a TERM while the listing never answers: the command outlived the listing's bound"; kill "$(cat "$work/bound-stalled-term.child")" 2>/dev/null; }
wait "$recorded"; status=$?
is "bounded, a TERM while the listing never answers: exits as its command did" "$status" 143
case "$(cat "$work/bound-stalled-term.err")" in *"was sent SIGTERM, but the processes under it could not be listed and may still be running."*) ok "bounded, a TERM while the listing never answers: it is said" ;; *) fail "bounded, a TERM while the listing never answers: $(cat "$work/bound-stalled-term.err")" ;; esac
# Listings that close their output and hang, fail, or list nothing: each ends the command at
# its bound and says its descendants may still be running, none taken for a whole tree.
printf '#!/bin/sh\nexec 1>&-\nexec sleep 60\n' > "$work/closed-ps"
printf '#!/bin/sh\nexit 1\n' > "$work/failed-ps"
printf '#!/bin/sh\nexit 0\n' > "$work/empty-ps"
chmod +x "$work/closed-ps" "$work/failed-ps" "$work/empty-ps"
for kind in closed failed empty; do
  started=$(date +%s)
  said="$(TOPO_SUITE_PS="$work/$kind-ps" bounded_bg 1 bash -c "echo \$\$ > $work/bound-$kind.child; exec sleep 60 >/dev/null 2>&1" 2>&1 >/dev/null)" && status=0 || status=$?
  elapsed=$(( $(date +%s) - started ))
  is "bounded, a listing $kind: exits 142" "$status" 142
  [ "$elapsed" -le 16 ] && ok "bounded, a listing $kind: ends inside the listing's bound" || fail "bounded, a listing $kind: took $elapsed s"
  until_true dead "$(cat "$work/bound-$kind.child" 2>/dev/null || echo 1)" && ok "bounded, a listing $kind: the command is ended" || fail "bounded, a listing $kind: the command outlived it"
  case "$said" in *"could not be listed and may still be running."*) ok "bounded, a listing $kind: it is said" ;; *) fail "bounded, a listing $kind: $said" ;; esac
done
# A TERM to the perl while the bound's own listing waits: it waits for that listing, and the
# command the bound stopped stays stopped rather than running again under it. Only the first
# listing stalls, so a TERM let through would list at once and continue the command.
printf '#!/bin/sh\n[ -e %s/once-ps.done ] || { : > %s/once-ps.done; exec sleep 60; }\nexec /bin/ps "$@"\n' "$work" "$work" > "$work/once-ps"
chmod +x "$work/once-ps"
TOPO_SUITE_PS="$work/once-ps" bounded_bg 1 bash -c "echo \$\$ > $work/bound-nested.child; trap '' TERM; while :; do echo . >> $work/bound-nested.ticks; perl -e 'select(undef,undef,undef,0.1)'; done" >/dev/null 2>&1 &
recorded=$!
until_true test -s "$work/bound-nested.child"
until_true test -e "$work/once-ps.done"
kill -TERM "$recorded"
perl -e 'select(undef,undef,undef,0.5)'; before="$(wc -l < "$work/bound-nested.ticks")"
perl -e 'select(undef,undef,undef,2)'; after="$(wc -l < "$work/bound-nested.ticks")"
[ "$before" = "$after" ] && ok "bounded, a TERM in the bound's listing: the command stays stopped" || fail "bounded, a TERM in the bound's listing: ticks $before then $after"
wait "$recorded"; status=$?
is "bounded, a TERM in the bound's listing: exits 142 at the bound" "$status" 142
# A second signal that waited for the first's listing is sent to the tree that listing found, at
# once, not after a listing of its own: here each listing takes 3 s, and the HUP comes within 1.
printf '#!/bin/sh\nsleep 3\nexec /bin/ps "$@"\n' > "$work/slow-ps"; chmod +x "$work/slow-ps"
TOPO_SUITE_PS="$work/slow-ps" bounded_bg 30 bash -c "echo \$\$ > $work/bound-second.child; trap 'echo TERM \$SECONDS >> $work/bound-second.got' TERM; trap 'echo HUP \$SECONDS >> $work/bound-second.got; exit 0' HUP; while :; do sleep 0.1; done" >/dev/null 2>&1 &
recorded=$!
until_true test -s "$work/bound-second.child"
kill -TERM "$recorded"; perl -e 'select(undef,undef,undef,0.1)'; kill -HUP "$recorded"
UNTIL_TRUE_TRIES=100 until_true grep -q HUP "$work/bound-second.got"
wait "$recorded"
got="$(tr '\n' ' ' < "$work/bound-second.got" 2>/dev/null)"
hup_at="$(sed -n 's/^HUP \([0-9]*\)$/\1/p' "$work/bound-second.got" 2>/dev/null)"
[ -n "$hup_at" ] && [ "$hup_at" -le 5 ] && ok "bounded, a second signal behind a listing: sent after one listing, not two" || fail "bounded, a second signal behind a listing: $got"
# A stderr nobody reads: the bound is held all the same, and the perl exits 142, not 141.
TOPO_SUITE_PS="$work/failed-ps" bounded_bg 1 bash -c "echo \$\$ > $work/bound-pipe.child; trap '' TERM; exec sleep 60 >/dev/null 2>&1" 2> >(exit 0) >/dev/null &
recorded=$!
until_true test -s "$work/bound-pipe.child"
perl -e 'select(undef,undef,undef,0.3)'; kill -TERM "$recorded"
wait "$recorded"; status=$?
is "bounded, a stderr nobody reads: exits 142 at the bound" "$status" 142
until_true dead "$(cat "$work/bound-pipe.child")" && ok "bounded, a stderr nobody reads: the command is ended" || { fail "bounded, a stderr nobody reads: the command outlived it"; kill -KILL "$(cat "$work/bound-pipe.child")" 2>/dev/null; }
# A forwarded TERM lists the tree with the command stopped, so none of its children leaves first.
printf '#!/bin/sh\nps -o stat= -p "$(cat %s/bound-stopped.child)" > %s/bound-stopped.stat\nexec /bin/ps "$@"\n' "$work" "$work" > "$work/watching-ps"
chmod +x "$work/watching-ps"
TOPO_SUITE_PS="$work/watching-ps" bounded_bg 30 bash -c "echo \$\$ > $work/bound-stopped.child; exec sleep 60 >/dev/null 2>&1" >/dev/null 2>&1 &
recorded=$!
until_true test -s "$work/bound-stopped.child"
kill -TERM "$recorded"; wait "$recorded"
case "$(cat "$work/bound-stopped.stat" 2>/dev/null)" in *T*) ok "bounded, a forwarded TERM: the command is stopped while its tree is listed" ;; *) fail "bounded, a forwarded TERM: the command's state while listed was '$(cat "$work/bound-stopped.stat" 2>/dev/null)'" ;; esac

# --check: a Mac with everything, the guest's framework current, is passed with nothing run.
check() {  # check <case> [suite...] — its exit in $status, what it said in $said
  local name="$1"; shift
  export CALLS="$work/$name.calls"
  : > "$CALLS"
  said="$(cd "$tree" && TOPO_XCODE_APPS="${XCODE_APPS:-$TOPO_XCODE_APPS}" PATH="$work/bin:${BARE_PATH:-$PATH}" scripts/mac-suite.sh --check --cache "$work/cache" "$@" 2>&1)" && status=0 || status=$?
}
names() { case "$said" in *"error: "*"$2"*) ok "$1" ;; *) fail "$1: $said" ;; esac; }
# A check case's exit, with what the check said kept on a failure: a refusal the case did not
# expect names its cause, where the exit alone names nothing.
exits() {  # exits <case> <want>
  if [ "$status" = "$2" ]; then ok "$1"; else fail "$1: got '$status', wanted '$2': $said"; fi
}
mkdir -p "$tree/Packages/TopoUserland/Frameworks/TopoIsh.xcframework"
fake "$tree/scripts/build-ish.sh" '[ "${1-}" != inputs ] || echo digest'
echo digest > "$tree/Packages/TopoUserland/Frameworks/TopoIsh.xcframework/.inputs"
check can topo_unit others
exits "check: a Mac with everything exits 0" 0
is "check: nothing is generated, built, booted or made" "$(grep -cE '^(xcodegen generate|xcodebuild (build|test)|xcrun simctl (create|boot)|build-ish.sh$|ci-audio-lane)' "$CALLS")" 0
[ ! -e "$work/can.results" ] && ok "check: no results are written" || fail "check: results were written"
FAKE_XCODE=26.4 check xcode others
exits "check, another Xcode: exits 1" 1
names "check, another Xcode: named" "selected Xcode is 'Xcode 26.4'"
FAKE_XCODE=26.4 XCODE_APPS="$work/apps-beside" check xcode-beside others
exits "check, the pinned Xcode beside the selected one: exits 0" 0
FAKE_XCODE=26.4 XCODE_APPS="$work/apps-other" check xcode-none others
exits "check, no pinned Xcode: exits 1" 1
names "check, no pinned Xcode: what was found is named" "(found: Xcode-99.app 99.0; Xcode.app 26.4)"
FAKE_NO_RUNTIMES=1 FAKE_FREE=9 check runtimes others
names "check, no pinned runtime and a full disk: the disk is named too" "9 GB available"
exits "check, no pinned runtime: exits 1" 1
names "check, no pinned runtime: the phone's is named" "no iPhone simulator of com.apple.CoreSimulator.SimRuntime.iOS-27-3"
names "check, no pinned runtime: the watch's is named for others" "no Apple Watch simulator of com.apple.CoreSimulator.SimRuntime.watchOS-27-3"
FAKE_NO_RUNTIMES=1 check runtimes-unit topo_unit
case "$said" in *"Apple Watch"*) fail "check, topo_unit alone: the watch's runtime is asked for: $said" ;; *) ok "check, topo_unit alone: the watch's runtime is not asked for" ;; esac
# Finder's figure read as 0 for a volume with room: df's is judged, and a full one is named as df's.
FAKE_FREE=0 check disk-zero topo_unit
exits "check, Finder's figure 0 with room by df: exits 0" 0
FAKE_FREE=0 FAKE_DF=3 check disk-zero-full topo_unit
exits "check, Finder's figure 0 and df's full: exits 1" 1
names "check, Finder's figure 0 and df's full: df's figure named" "3 GB available under $work/cache (df's figure, purgeable space left out, as Finder's read 0), and a suite wants $floor."
asked_df() { grep -c "^df -g $work/cache\$" "$CALLS"; }
is "check, Finder's figure 0 and df's full: df is asked of the cache's own volume" "$(asked_df)" 1
FAKE_FREE=NaN check disk-unread topo_unit
exits "check, Finder's figure unread with room by df: exits 0" 0
FAKE_FREE= check disk-empty topo_unit
exits "check, Finder's figure empty with room by df: exits 0" 0
is "check, Finder's figure empty: df is asked of the cache's own volume" "$(asked_df)" 1
FAKE_FREE= FAKE_DF=3 check disk-empty-full topo_unit
exits "check, Finder's figure empty and df's full: exits 1" 1
names "check, Finder's figure empty and df's full: named, as Finder's read nothing" "3 GB available under $work/cache (df's figure, purgeable space left out, as Finder's read nothing), and a suite wants $floor."
FAKE_FREE=NaN FAKE_DF=none check disk-neither topo_unit
exits "check, neither figure read: exits 1" 1
names "check, neither figure read: named" "could not read the disk's available space under $work/cache."
FAKE_FREE=9 check disk topo_unit
exits "check, a full disk: exits 1" 1
names "check, a full disk: named as Finder's figure" "9 GB available under $work/cache (Finder's figure, purgeable space included), and a suite wants $floor."
is "check, a full disk by Finder's figure: df is not asked" "$(grep -c '^df ' "$CALLS")" 0
# The floor itself: one short of it refused, at it passed.
FAKE_FREE=$((floor - 1)) check disk-short topo_unit
exits "check, a GB short of the floor: exits 1" 1
names "check, a GB short of the floor: named" "$((floor - 1)) GB available under $work/cache (Finder's figure, purgeable space included), and a suite wants $floor."
FAKE_FREE=$floor check disk-floor topo_unit
exits "check, at the floor: exits 0" 0
FAKE_LID=Yes check lid topo_unit
exits "check, the lid closed: exits 1" 1
names "check, the lid closed: named" "lid is closed"
FAKE_LOCKED=1 FAKE_VAULT=On check locked topo_unit
exits "check, locked and encrypted: exits 1" 1
names "check, locked and encrypted: named" "is locked, or is not the one on the screen"
FAKE_AWAY=No FAKE_OTHER_CONSOLE=Yes FAKE_OTHER_UNLOCKED= FAKE_VAULT=On check away topo_unit
exits "check, encrypted and another user's session on the screen: exits 1" 1
FAKE_LOCKED=1 FAKE_VAULT=On check locked-others others
exits "check, locked and encrypted, others: exits 0" 0
FAKE_LOCKED=1 check locked-plain topo_unit
exits "check, locked and not encrypted: exits 0" 0
# `scripts` alone asks a Mac for jq, node, python3 and an open lid, whatever else it lacks.
FAKE_XCODE=26.4 FAKE_NO_RUNTIMES=1 FAKE_FREE=1 FAKE_LOCKED=1 FAKE_VAULT=On check scripts-bare scripts
exits "check, scripts alone on a Mac with no toolchain, runtime or room: exits 0" 0
is "check, scripts alone: nothing asked of Xcode, simctl or the disk" "$(grep -cE '^(xcodebuild|xcodegen|xcrun|osascript)' "$CALLS")" 0
# A Mac with what macOS has and nothing installed: no node, and a python3 that is a stub.
mkdir -p "$work/stock" && for tool in bash env dirname basename cat grep sed tr uname id git; do ln -sf "$(command -v "$tool")" "$work/stock/$tool"; done
ln -sf "$(command -v jq)" "$work/stock/jq"
BARE_PATH="$work/stock:/usr/bin:/bin" FAKE_NO_TOOLS=1 check scripts-stock scripts
exits "check, scripts alone, no node and no developer tools: exits 1" 1
names "check, scripts alone, no node: named" "node is not installed"
names "check, scripts alone, python3 a stub: named" "python3 is the stub"
BARE_PATH="$work/stock:/usr/bin:/bin" FAKE_NO_TOOLS=1 check others-stock others
names "check, others, no node: named" "node is not installed"
names "check, others, python3 a stub: named" "python3 is the stub"
BARE_PATH="$work/stock:/usr/bin:/bin" FAKE_NO_TOOLS=1 check unit-stock topo_unit
case "$said" in *"node is not"* | *"python3 is the stub"*) fail "check, topo_unit alone: asked for what the scripts' tests run under: $said" ;; *) ok "check, topo_unit alone: not asked for what the scripts' tests run under" ;; esac
BARE_PATH="$work/stock:/usr/bin:/bin" check scripts-tools scripts
names "check, scripts alone, developer tools and no node: node is named" "node is not installed"
case "$said" in *"python3 is the stub"*) fail "check, developer tools there: python3 refused: $said" ;; *) ok "check, developer tools there: python3 is taken" ;; esac
# without <tool> — a directory of everything macOS has but that, and node, in $work/no-<tool>.
without() {
  local tool
  mkdir -p "$work/no-$1"
  for tool in /usr/bin/* /bin/*; do [ "$(basename "$tool")" = "$1" ] || ln -sf "$tool" "$work/no-$1/"; done
  ln -sf "$(command -v node)" "$work/no-$1/node"
}
# A Mac with no python3, and one whose python3 does not run: each refused, for either suite.
without python3
for asked_suite in scripts others; do
  BARE_PATH="$work/no-python3" check "no-python-$asked_suite" "$asked_suite"
  exits "check, $asked_suite, no python3: exits 1" 1
  names "check, $asked_suite, no python3: named" "python3 is not installed"
  mkdir -p "$work/broken" && printf '#!/bin/sh\nexit 1\n' > "$work/broken/python3" && chmod +x "$work/broken/python3"
  BARE_PATH="$work/broken:$work/no-python3" check "broken-python-$asked_suite" "$asked_suite"
  exits "check, $asked_suite, a python3 that exits 1: exits 1" 1
  names "check, $asked_suite, a python3 that exits 1: named" "does not run"
done
# A Mac with no jq.
without jq
BARE_PATH="$work/no-jq" check scripts-no-jq scripts
exits "check, scripts alone, no jq: exits 1" 1
names "check, scripts alone, no jq: named" "jq is not installed"
case "$said" in *"node is not"*) fail "check, no jq: node there and refused: $said" ;; *) ok "check, no jq: nothing else is named" ;; esac
FAKE_LID=Yes check scripts-lid scripts
exits "check, scripts alone, the lid closed: exits 1" 1
FAKE_XCODE=26.4 check scripts-beside scripts others
exits "check, scripts beside others on another Xcode: exits 1" 1
FAKE_VAULT=On check unlocked topo_unit
exits "check, encrypted and unlocked, another session locked: exits 0" 0
check ui topo_ui
exits "check, topo_ui: exits 1" 1
names "check, topo_ui: named" "topo_ui runs whole on buddybox alone"
# The microphone part, on a Mac its person has prepared: passed, asked of the session's grant
# from inside it; and each lack of that preparation named, exiting 3.
check ui-mic topo_ui:mic
is "check, the microphone part, prepared: exits 0" "$status:$said" "0:this Mac can run topo_ui:mic."
is "check, the microphone part: the grant asked inside topo-mic" "$(grep -c '^tmux run-shell -t =topo-mic' "$CALLS")" 1
FAKE_NO_SWITCH=1 check ui-mic-switch topo_ui:mic
exits "check, the microphone part, no SwitchAudioSource: exits 3" 3
names "check, the microphone part, no SwitchAudioSource: named" "SwitchAudioSource is not installed"
FAKE_NO_BLACKHOLE=1 check ui-mic-blackhole topo_ui:mic
exits "check, the microphone part, no BlackHole: exits 3" 3
names "check, the microphone part, no BlackHole: named" "BlackHole 2ch is not among this Mac's audio inputs"
FAKE_NO_SESSION=1 check ui-mic-session topo_ui:mic
exits "check, the microphone part, no topo-mic session: exits 3" 3
names "check, the microphone part, no topo-mic session: named" "no tmux session topo-mic is running"
FAKE_GRANT=0 check ui-mic-grant topo_ui:mic
exits "check, the microphone part, the session without the grant: exits 3" 3
names "check, the microphone part, the session without the grant: named" "holds no microphone grant (auth=0)"
# Unprepared and short of something else too: still the preparation's answer.
FAKE_NO_SESSION=1 FAKE_FREE=1 check ui-mic-both topo_ui:mic
exits "check, the microphone part, unprepared and short of disk: exits 3" 3
# Prepared, but short of what any part wants: 1, asked again later.
FAKE_FREE=1 check ui-mic-disk topo_ui:mic
exits "check, the microphone part, prepared and short of disk: exits 1" 1
FAKE_LOCKED=1 FAKE_VAULT=On check ui-mic-locked topo_ui:mic
exits "check, the microphone part, encrypted and locked: exits 1" 1
names "check, the microphone part, encrypted and locked: named" "is locked"
# Nothing else asks for the preparation.
FAKE_NO_SESSION=1 FAKE_NO_SWITCH=1 check ui-quiet-unprepared topo_ui:quiet
is "check, the quiet part, an unprepared Mac: exits 0" "$status:$said" "0:this Mac can run topo_ui:quiet."
# The quiet part is asked what topo_unit is, the unlocked session too.
check ui-quiet topo_ui:quiet
is "check, the quiet part: exits 0" "$status:$said" "0:this Mac can run topo_ui:quiet."
FAKE_LOCKED=1 FAKE_VAULT=On check ui-quiet-locked topo_ui:quiet
exits "check, the quiet part, encrypted and locked: exits 1" 1
names "check, the quiet part, encrypted and locked: named" "is locked"
check launch launch
is "check, launch: exits 0" "$status:$said" "0:this Mac can run launch."
FAKE_LOCKED=1 FAKE_VAULT=On check launch-locked launch
exits "check, launch, encrypted and locked: exits 1" 1
FAKE_XCODE=26.4 FAKE_NO_RUNTIMES=1 FAKE_FREE=1 check ui-quiet-bare topo_ui:quiet
names "check, the quiet part: the Xcode is asked" "selected Xcode"
names "check, the quiet part: the simulator is asked" "no iPhone simulator"
names "check, the quiet part: the room is asked" "GB available"
# The framework there is of other inputs: the tools that build it are asked for.
echo other > "$tree/Packages/TopoUserland/Frameworks/TopoIsh.xcframework/.inputs"
PATH="$work/bin:/usr/bin:/bin" check tools topo_unit
exits "check, a stale framework and no tools: exits 1" 1
names "check, a stale framework and no tools: meson is named" "meson is not installed"
names "check, a stale framework and no tools: llvm and lld are named" "llvm and lld are not installed"
fake "$tree/scripts/build-ish.sh" 'exit 0'

# A Mac's port 53 holder: its socket's path is handed to the unit tests, and a plain file at
# that path is not a socket.
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$work/holder.sock"
PORT53="$work/holder.sock" suite holder topo_unit
is "holder: its socket is handed to the unit tests" "$(grep '^unit port53' "$CALLS")" "unit port53=$work/holder.sock"
: > "$work/not-a-socket"
PORT53="$work/not-a-socket" suite holder-file topo_unit
is "holder: a file that is not a socket is not handed on" "$(grep '^unit port53' "$CALLS")" "unit port53="

# scripts/fetch-pinned.sh itself, whose cache the suites share: a file is admitted only at the
# manifest's size and sha256, a kept one is not fetched again, and two runs into one cold cache
# at once each end with the file whole. In a tree of its own, against file URLs, offline.
pinned="$work/pinned"
mkdir -p "$pinned/scripts" "$pinned/Apps/Topo/Resources" "$pinned/origin" "$pinned/bin"
cp "$root/scripts/fetch-pinned.sh" "$pinned/scripts/"
echo one > "$pinned/origin/one"
echo two > "$pinned/origin/two"
entry() { printf '{"path":"%s","size":%s,"sha256":"%s"}' "$1" "$(wc -c < "$pinned/origin/$1" | tr -d ' ')" "$(shasum -a 256 "$pinned/origin/$1" | cut -d' ' -f1)"; }
cat > "$pinned/Apps/Topo/Resources/models.json" <<M
{"models":[{"id":"single","url":"file://$pinned/origin/","files":[$(entry one)]},
{"id":"several","url":"file://$pinned/origin/","files":[$(entry one),$(entry two)]},
{"id":"wrong","url":"file://$pinned/origin/","files":[{"path":"one","size":4,"sha256":"0000"}]},
{"id":"absent","url":"file://$pinned/origin/","files":[{"path":"nothing-here","size":4,"sha256":"0000"}]}]}
M
# curl is recorded. With MEET set, a run that has its download waits, up to ten seconds, for the
# other to have one too, so both partials are there at once.
cat > "$pinned/bin/curl" <<'CURL'
#!/bin/bash
echo "curl $*" >> "$CALLS"
/usr/bin/curl "$@" || exit
[ -n "${MEET-}" ] || exit 0
: > "$MEET/$$"
for _ in $(seq 100); do [ "$(ls "$MEET" | wc -l)" -ge 2 ] && exit 0; sleep 0.1; done
exit 1
CURL
chmod +x "$pinned/bin/curl"
export CALLS="$work/pinned.calls"
fetch() { PATH="$pinned/bin:$PATH" "$pinned/scripts/fetch-pinned.sh" "$@"; }

: > "$CALLS"
is "fetch-pinned, one file: its path is printed" "$(fetch single "$pinned/cache" 2>&1)" "$pinned/cache/one"
is "fetch-pinned, one file: whole, and nothing beside it" "$(cat "$pinned/cache/one"):$(ls -A "$pinned/cache")" "one:one"
fetch single "$pinned/cache" >/dev/null 2>&1
is "fetch-pinned, a kept file is not fetched again" "$(grep -c '^curl' "$CALLS")" 1
echo bad > "$pinned/cache/one"
fetch single "$pinned/cache" >/dev/null 2>&1
is "fetch-pinned, a kept file that is not the manifest's is fetched again" "$(cat "$pinned/cache/one")" one
is "fetch-pinned, several files: the directory is printed" "$(fetch several "$pinned/several" 2>&1)" "$pinned/several"
is "fetch-pinned, several files: each is there" "$(ls -A "$pinned/several" | tr '\n' ' ')" "one two "

for id in wrong absent; do
  fetch "$id" "$pinned/$id" >/dev/null 2>&1 && status=0 || status=$?
  is "fetch-pinned, $id: refused, and nothing left behind" "$([ "$status" != 0 ] && echo refused):$(ls -A "$pinned/$id")" "refused:"
done

mkdir "$pinned/meet"
MEET="$pinned/meet" fetch single "$pinned/shared" > "$pinned/first" 2>&1 & first=$!
MEET="$pinned/meet" fetch single "$pinned/shared" > "$pinned/second" 2>&1 & second=$!
wait "$first"; one=$?
wait "$second"; two=$?
is "fetch-pinned, two runs into one cold cache at once: both succeed" "$one:$two:$(cat "$pinned/first" "$pinned/second" | sort -u)" "0:0:$pinned/shared/one"
is "fetch-pinned, two runs into one cold cache at once: the file whole, no partial left" "$(cat "$pinned/shared/one"):$(ls -A "$pinned/shared")" "one:one"

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
