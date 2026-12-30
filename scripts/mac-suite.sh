#!/usr/bin/env bash
# The PR check's Mac suites, run against the checkout this script is in. No hosted runner runs
# them: scripts/validate-and-push.sh runs this on buddybox at the commit being pushed and posts
# each suite's result to the PR as a commit status, which pr-validate.yaml's `test` job reads.
#
#   scripts/mac-suite.sh [--lane fast|full] [--results <dir>] [--cache <dir>] <suite>...
#   scripts/mac-suite.sh --check [--cache <dir>] <suite>...
#
# The suites, by the names scripts/ci-select-suites.sh selects them under:
#
#   topo_unit  the Topo scheme's test action less the UI tests: TopoTests, hosted by the iOS app,
#              and the userland package's two bundles, against the pinned rootfs, bash and
#              Claude Code.
#   topo_ui    TopoUITests behind the input-capable audio lane (scripts/ci-audio-lane.sh). The
#              full lane adds Parakeet's models and the test in which the real ear hears the
#              fixture; the fast lane deselects that test by name, so it neither runs nor skips.
#              It has two parts, each a suite by its own name with its own line in suites.txt
#              and its own result bundle: `topo_ui:quiet`, every UI test class but
#              MicrophonePressTests, with no audio lane, no display hold, no models and nothing
#              that opens a microphone or speaks (every launch holds the ear and the voice
#              loading under TEST_RUNNER_TOPO_QUIET_LANE, `TopoApplication`; `quiet_launches`
#              below refuses a route round it before any test runs; after them the app's data
#              container on the part's simulator holds no fetched model, `quiet_models`, or the
#              part fails); and `topo_ui:mic`, that class alone behind
#              everything `topo_ui` has. One is all but the class and the other the class, so
#              no test is in neither.
#   launch     the app opened once on a simulator, to the chat, with the main thread's stack a
#              phone's: LAUNCH_CLASS alone, run as topo_ui:quiet is. No path selects it and the
#              PR check asks for no such status, since `topo_ui` runs the class; it is what a
#              prototype build has in place of the UI tests (docs/process.md, *A prototype build*).
#   others     the scripts' own tests, the committed manifest, the Swift packages, Womble, the
#              watch's suite, and the builds no suite hosts: the watch and TV for their own
#              simulators, a Release build for iOS devices, and the hub.
#   scripts    the scripts' own tests and nothing else: each runs against fakes, so the suite
#              boots no simulator, builds nothing and needs no toolchain prepared. It is what
#              a change to the harness alone needs, and `others` runs the same tests.
#
# Green means the named suites ran, not that nothing complained: every package and project is
# named and a missing one fails, and scripts/ci-require-tests.sh reads each result and fails on a
# target that did not run, a suite with no tests, a failure or a skip. Every suite asked for runs
# even after one fails, and within `others` every step does, so one run reports everything.
#
# --results (default build/validate) takes the logs, the result bundles and `suites.txt`, one
# `<suite>=success|failure` line per suite asked for, which is what the caller reads. It exits 0
# only when every line is `success`. --cache (default ~/Library/Caches/topo-validate) keeps the
# pinned downloads between runs.
#
# Other sessions share this Mac (CLAUDE.md, *Working here*), so each suite runs on a simulator
# this run created and deletes, this script kills nothing by name (the audio lane restarts
# coreaudiod, by name, when it has just installed its driver), and `mac-suite.pids` in --results
# lists this script's pid and then each command it is waiting on (the scripts' tests run at
# once in a process group of their own, so the subshell that leads it and each test):
# `kill $(head -1 <file>)` ends the run, which stops that command (every test still going and
# whatever it started), the audio lane it started and its simulators. A second
# signal while that is under way, or a SIGKILL, ends it with them left behind. The audio lane is
# one per Mac and `start` refuses a second, so two runs at once are the caller's to queue;
# validate-and-push.sh runs one suite a call, each under that suite's lock.
#
# --check runs nothing: it says whether a Mac other than buddybox can run the suites named, and exits 1 with an
# `error:` line for each thing it lacks: the pinned Xcode (selected, or installed under
# TOPO_XCODE_APPS) and XcodeGen, jq, a simulator of each
# pinned runtime the suites boot, the tools scripts/build-ish.sh builds the guest's framework
# with unless the one here is current, MIN_FREE_GB of disk under --cache (available as Finder
# counts it, purgeable space included), a lid that is open and, for `topo_unit` on a Mac
# whose disk is encrypted, this user's session on the screen and unlocked; of `scripts` alone
# it asks jq, node, a python3 that runs and the lid. It makes, builds and boots nothing. validate-and-push.sh asks it of a Mac other than buddybox before it runs
# a suite there. `topo_ui` whole is refused on any Mac it is asked of this way, which is sent its
# parts instead. `topo_ui:quiet` is asked what `topo_unit` is, and `topo_ui:mic` that too and what
# the Mac's person prepares for it (mic_prepared): BlackHole among its inputs and SwitchAudioSource,
# since the audio lane installs nothing there, and the tmux session MIC_SESSION holding the
# microphone grant. A lack of that preparation exits 3, which a run takes as that Mac's answer
# for the rest of it; any other lack exits 1.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 2

# Nothing a suite runs needs a secret, and xcodebuild writes its own environment into the build
# description under the derived data's XCBuildData, so every exported variable whose name says it
# holds one is dropped here (scripts/secret-env.sh): validation starts this script in a login
# shell, which exports whatever the Mac's profile does.
source "$root/scripts/secret-env.sh" || exit 2
drop_secrets

# The toolchain the suite is held to, so a new Xcode or runtime on the Mac cannot silently
# change what it is compiled and run with. The Xcode is the selected one when it is the pin, and
# otherwise the Xcode*.app under XCODE_APPS that is, run through DEVELOPER_DIR, so a Mac whose
# selected Xcode other work is pinned to need not change it. The simulator runtimes are 27.3's.
# XcodeGen's is the version the committed projects are generated with.
XCODE_VERSION="27.3"
XCODE_APPS="${TOPO_XCODE_APPS:-/Applications}"
IOS_SIMULATOR_RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-3"
WATCHOS_SIMULATOR_RUNTIME="com.apple.CoreSimulator.SimRuntime.watchOS-27-3"
XCODEGEN_VERSION="2.46.0"
# The one test only the full lane runs: Parakeet hearing the fixture.
REAL_EAR_TEST="TopoUITests/MicrophonePressTests/testParakeetHearsTheFixtureThroughTheMicrophone"
# The unit suite's tests the full lane alone runs: the real Smart Turn judging the fixture, and
# the real Parakeet Ultra hearing the cuts it drops a head on (#982).
REAL_TURN_TEST="TopoTests/SmartTurnRealTests"
REAL_HEAD_TEST="TopoTests/HeadRepairRealTests"
SUITES=(topo_unit topo_ui others scripts launch)
# The class the audio lane exists for, and the order everything asked for runs in: the parts of
# `topo_ui` are suites by their own names.
MIC_CLASS="TopoUITests/MicrophonePressTests"
# The class `launch` is: one launch, signed in, waited on until the chat answers.
LAUNCH_CLASS="TopoUITests/QuietLaneTests"
# What a lent Mac's person prepares for that class (mic_prepared): the loopback device the audio
# lane pins, and the tmux session holding the microphone grant that scripts/validate-and-push.sh
# starts the part in there. The grant is AVCaptureDevice's authorization status for audio, which
# asking never prompts for or changes: 3 is authorized.
MIC_DEVICE="BlackHole 2ch"
MIC_SESSION="topo-mic"
MIC_GRANT_JS='ObjC.import("Foundation"); $.NSBundle.bundleWithPath("/System/Library/Frameworks/AVFoundation.framework").load; ObjC.unwrap($.NSClassFromString("AVCaptureDevice").authorizationStatusForMediaType("soun"))'
ORDER=(launch topo_unit topo_ui:quiet topo_ui topo_ui:mic others scripts)
# What --check asks of the disk for each suite, as Finder counts it: a runtime's simulators, a
# DerivedData, the package state and the pinned downloads are most of a suite's peak. Measured
# from buddybox's free space (node_exporter's `node_filesystem_avail_bytes`, purgeable space left
# out) across the 53 runs from 11-24 to 12-09 whose topo_unit, topo_ui and others all ran there:
# a suite's drop from its start to its lowest was at most 4.2 GB for topo_unit, 5.4 for topo_ui
# and 1.5 for others in nine runs of ten, and 7.1, 7.8 and 2.7 in the runs just after 361 GB was
# freed there on 12-03, which kept 11 to 15 GB each, as state built afresh does. A topo_unit's
# own lasting state on thicc-boi (its DerivedData, Xcode's module caches, build/packages) and
# its booted simulator come to about 6 GB. flat-boi passed this check at 10 GB or more on 12-06
# and its topo_unit ran out of space (`No space left on device`) 18 minutes in, so 10 was short
# for a laptop whose state was not all built. The floor is twice the largest of those suite
# peaks, rounded up, which also leaves a Mac somebody else is using not full.
MIN_FREE_GB=16
# Every test action runs without the diagnostics xcodebuild otherwise gathers after the last
# test: `simctl diagnose` of the simulator, which copies every crash report on the Mac and
# collects a log archive into the result bundle. Nothing reads them, they are 320 MB a run, and
# the archive's `log collect` stalls on this Mac often enough that three of seven UI runs
# waited the full 600 s xcodebuild allows it before giving up (`Failure collecting diagnostics
# from simulator: Timed out after 600.0 seconds`). What they held stays where it came from: a
# crash report in ~/Library/Logs/DiagnosticReports, the simulator's log in its own store until
# the run deletes the device. Each test's own log and attachments are still in the bundle.
NO_DIAGNOSE=(-collect-test-diagnostics never)

check=no
lane=fast
RESULTS="$root/build/validate"
PACKAGE_PINS=Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
# Every xcodebuild of the project that resolves its packages, the test actions included (a
# test-without-building resolves the graph before it reads the products), keeps their checkouts
# and state in one place of this checkout's own, build/packages, and none in the derived data
# it writes: Xcode 27.2 keeps the set of package traits it enabled at the last resolution and
# applies it to the next, whatever version the pin now names, so a package state that last saw
# one version builds another with that version's set (a trait the new version turns on by
# default stays off, and the code behind it is not there to compile) or, where the project
# names a trait the old version did not declare, refuses the resolution, on every retry. So the
# state is kept for the pins it was resolved from, a copy of which is in it, and made afresh for
# any other: `fresh_packages`, before the first resolution of each suite.
# Credentials for a package's binary download are looked for in ~/.netrc and never the login
# keychain, which is SwiftPM's own choice: every package here is public, and a keychain that holds
# a github.com password puts up a prompt for xcodebuild that nobody is there to answer, so the
# resolution waits on it for good at "Resolve Package Graph" (#929).
PACKAGES=(-packageAuthorizationProvider netrc -clonedSourcePackagesDirPath build/packages)
# kept_for_pins <dir>: keeps <dir> only if the copy of the pins in it names the pins the checkout
# does, and otherwise removes it, then makes it and puts the pins in it. The pins are compared
# as JSON without their originHash field, which a resolution rewrites for the path it ran at, so a
# suite that resolved does not take the state away from the next; a copy that is missing, empty
# or not JSON names no pins. The copy goes before the tree, so a removal that is cut short is
# finished by the next run.
same_pins() {
  local a b
  a="$(jq -cS 'del(.originHash)' "$1" 2>/dev/null)" && b="$(jq -cS 'del(.originHash)' "$2" 2>/dev/null)" \
    && [ -n "$a" ] && [ "$a" = "$b" ]
}
kept_for_pins() {
  same_pins "$PACKAGE_PINS" "$1/Package.resolved" || { rm -f "$1/Package.resolved"; rm -rf "$1"; }
  mkdir -p "$1"
  cp "$PACKAGE_PINS" "$1/Package.resolved" 2>/dev/null || true
}
fresh_packages() { kept_for_pins build/packages; }
cache="$HOME/Library/Caches/topo-validate"
asked=()
while [ $# -gt 0 ]; do
  case "$1" in
    --check) check=yes; shift ;;
    --lane) lane="${2:-}"; shift 2 ;;
    --results) RESULTS="${2:-}"; shift 2 ;;
    --cache) cache="${2:-}"; shift 2 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) asked+=("$1"); shift ;;
  esac
done
case "$lane" in full | fast) ;; *) echo "no such lane '$lane': full or fast" >&2; exit 2 ;; esac
[ "${#asked[@]}" -gt 0 ] || { echo "no suite named: one or more of ${SUITES[*]}" >&2; exit 2; }
for suite in "${asked[@]}"; do
  case " ${ORDER[*]} " in *" $suite "*) ;; *) echo "no such suite '$suite': one of ${SUITES[*]}, or topo_ui:quiet or topo_ui:mic" >&2; exit 2 ;; esac
done
[ -n "$RESULTS" ] && [ -n "$cache" ] || { echo "--results and --cache each take a directory" >&2; exit 2; }

err() { echo "error: $*" >&2; }

# The pinned Xcode and XcodeGen, each an `error:` line when this Mac lacks it. The selected
# Xcode is used when it is the pin; otherwise DEVELOPER_DIR is exported, for everything the run
# starts, to the first Xcode*.app under XCODE_APPS whose version.plist names the pin and whose
# xcodebuild says so (a bundle still being copied has the one and not the other).
pinned_tools() {
  local xcode app version found=() status=0
  xcode="$(xcodebuild -version 2>/dev/null | head -n 1)"
  if [ "$xcode" != "Xcode $XCODE_VERSION" ]; then
    for app in "$XCODE_APPS"/Xcode*.app; do
      [ -d "$app" ] || continue
      version="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/version.plist" 2>/dev/null)"
      if [ "$version" = "$XCODE_VERSION" ] \
        && [ "$(DEVELOPER_DIR="$app/Contents/Developer" xcodebuild -version 2>/dev/null | head -n 1)" != "Xcode $XCODE_VERSION" ]; then
        found+=("$(basename "$app") $version, whose xcodebuild does not say so")
        continue
      fi
      found+=("$(basename "$app") ${version:-with no version}")
      [ "$version" = "$XCODE_VERSION" ] || continue
      export DEVELOPER_DIR="$app/Contents/Developer"
      xcode="Xcode $XCODE_VERSION"
      break
    done
  fi
  if [ "$xcode" != "Xcode $XCODE_VERSION" ]; then
    local listed="nothing"
    if [ "${#found[@]}" -gt 0 ]; then listed="$(printf '%s; ' "${found[@]}")"; listed="${listed%; }"; fi
    err "this Mac's selected Xcode is '$xcode', not Xcode $XCODE_VERSION, and no Xcode*.app under $XCODE_APPS is (found: $listed); install the pinned Xcode there."; status=1
  else
    # The first simctl call after an Xcode's first launch has installed a newer CoreSimulator
    # finds the older version's service still loaded, is refused while it replaces it, and the
    # call after it reaches the new one. This call is that first one, so no suite's is.
    xcrun simctl list runtimes >/dev/null 2>&1 || true
  fi
  xcodegen --version 2>/dev/null | grep -qx "Version: $XCODEGEN_VERSION" \
    || { err "xcodegen is '$(xcodegen --version 2>&1 | head -n 1)', not Version: $XCODEGEN_VERSION."; status=1; }
  return "$status"
}

# has_simulator <runtime> <name prefix> — whether this Mac has a device new_simulator can copy.
has_simulator() {
  xcrun simctl list devices available --json 2>/dev/null | jq -e --arg rt "$1" --arg p "$2" \
    '[.devices[$rt] // [] | .[] | select(.name | startswith($p))] | length > 0' >/dev/null 2>&1
}

# mic_prepared — whether this Mac has what its person prepares for the microphone part, which a
# run asks nothing to install on a lent Mac: BlackHole among its audio inputs and SwitchAudioSource,
# so the audio lane installs nothing and restarts no coreaudiod, and the tmux session MIC_SESSION,
# started from Terminal in the desktop session, holding the microphone grant (3), asked from inside
# that session, since a shell started over ssh never holds it.
mic_prepared() {
  local ready=0 inputs grant
  if ! inputs="$(SwitchAudioSource -a -t input 2>/dev/null)"; then
    err "SwitchAudioSource is not installed or lists no inputs, and the microphone part installs nothing on a lent Mac: its person runs \`brew install switchaudio-osx\` (docs/simulator.md, *A lent Mac's microphone*)."; ready=1
  elif ! grep -x "$MIC_DEVICE" <<<"$inputs" >/dev/null; then
    err "$MIC_DEVICE is not among this Mac's audio inputs, and the microphone part installs nothing on a lent Mac: its person runs \`brew install blackhole-2ch\` (docs/simulator.md, *A lent Mac's microphone*)."; ready=1
  fi
  if ! tmux has-session -t "=$MIC_SESSION" 2>/dev/null; then
    err "no tmux session $MIC_SESSION is running for $(id -un): the microphone part runs in one its person starts from Terminal in this Mac's desktop session, which holds the microphone grant (docs/simulator.md, *A lent Mac's microphone*)."; ready=1
  else
    grant="$(tmux run-shell -t "=$MIC_SESSION" "osascript -l JavaScript -e '$MIC_GRANT_JS'" 2>/dev/null || true)"
    [ "$grant" = 3 ] || { err "the tmux session $MIC_SESSION holds no microphone grant (auth=${grant:-unread}): it was started over ssh, or from a Terminal not granted the microphone; its person starts it again from Terminal in the desktop session (docs/simulator.md, *A lent Mac's microphone*)."; ready=1; }
  fi
  return "$ready"
}

# Whether anything asked for builds or boots: `scripts` alone does neither.
builds=no
for suite in "${asked[@]}"; do [ "$suite" = scripts ] || builds=yes; done

if [ "$check" = yes ]; then
  lacks=0 unprepared=0
  command -v jq >/dev/null || { err "jq is not installed."; lacks=1; }
  # What the scripts' tests run under beside bash: review-prompt's runs a workflow step's
  # script under node, and the janitor's is python, which on a Mac with no developer tools is
  # a stub at /usr/bin that asks to install them.
  for suite in "${asked[@]}"; do
    case "$suite" in
      scripts | others)
        command -v node >/dev/null || { err "node is not installed, and the scripts' tests run one under it (brew install node)."; lacks=1; }
        # The stub is not run to find out: it answers with a dialog on the Mac's screen.
        python="$(command -v python3 || true)"
        if [ -z "$python" ]; then
          err "python3 is not installed, and the scripts' tests run one under it."; lacks=1
        elif [ "$python" = /usr/bin/python3 ] && ! xcode-select -p >/dev/null 2>&1; then
          err "python3 is the stub of a Mac with no developer tools, and the scripts' tests run one under it (xcode-select --install)."; lacks=1
        elif ! python3 -c 'import unittest' >/dev/null 2>&1; then
          err "python3 ($python) does not run, and the scripts' tests run one under it."; lacks=1
        fi
        break
        ;;
    esac
  done
fi
# The toolchain, the simulators, the guest's framework and the disk are what a suite that
# builds wants; the scripts' tests want none of them.
if [ "$check" = yes ] && [ "$builds" = yes ]; then
  [ "$(uname -m)" = arm64 ] || { err "this Mac is $(uname -m), not arm64."; lacks=1; }
  pinned_tools || lacks=1
  has_simulator "$IOS_SIMULATOR_RUNTIME" iPhone || { err "no iPhone simulator of $IOS_SIMULATOR_RUNTIME on this Mac."; lacks=1; }
  for suite in "${asked[@]}"; do
    case "$suite" in
      others) has_simulator "$WATCHOS_SIMULATOR_RUNTIME" "Apple Watch" || { err "no Apple Watch simulator of $WATCHOS_SIMULATOR_RUNTIME on this Mac."; lacks=1; } ;;
      topo_ui) err "topo_ui runs whole on buddybox alone: a lent Mac is sent its parts, topo_ui:quiet and topo_ui:mic."; lacks=1 ;;
      topo_ui:mic) mic_prepared || { lacks=1; unprepared=1; } ;;
    esac
  done
  stamp="Packages/TopoUserland/Frameworks/TopoIsh.xcframework/.inputs"
  if [ ! -f "$stamp" ] || [ "$(cat "$stamp")" != "$(scripts/build-ish.sh inputs 2>/dev/null)" ]; then
    brew_prefix="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
    for tool in meson ninja; do
      command -v "$tool" >/dev/null || { err "$tool is not installed, and the guest's framework here is not current (brew install meson ninja llvm lld)."; lacks=1; }
    done
    [ -x "$brew_prefix/opt/llvm/bin/clang" ] && [ -x "$brew_prefix/opt/lld/bin/ld.lld" ] \
      || { err "Homebrew's llvm and lld are not installed, and the guest's framework here is not current (brew install llvm lld)."; lacks=1; }
  fi
  mkdir -p "$cache" || exit 2
  # What the disk has for a write that matters, the figure Finder shows: `df` leaves out what
  # macOS purges as the room is wanted, which on a laptop is most of it.
  free="$(osascript -l JavaScript -e 'ObjC.import("Foundation"); function run(argv) { var value = $(); $.NSURL.fileURLWithPath(argv[0]).getResourceValueForKeyError(value, "NSURLVolumeAvailableCapacityForImportantUsageKey", null); return Math.floor(ObjC.unwrap(value) / 1e9); }' "$cache" 2>/dev/null)"
  figure="Finder's figure, purgeable space included"
  # That figure can come back 0, or not at all, for a volume that has room (a cache another
  # user owns, a volume the key is not answered for): the volume's own count is then asked, as
  # df gives it, and named as the figure judged.
  case "$free" in
    "" | 0 | *[!0-9]*)
      df_free="$(df -g "$cache" 2>/dev/null | awk 'NR == 2 { print $4 }')"
      case "$df_free" in
        "" | *[!0-9]*) ;;
        *) figure="df's figure, purgeable space left out, as Finder's read ${free:-nothing}"; free="$df_free" ;;
      esac
      ;;
  esac
  case "$free" in
    "" | *[!0-9]*) err "could not read the disk's available space under $cache."; lacks=1 ;;
    *) [ "$free" -ge "$MIN_FREE_GB" ] || { err "$free GB available under $cache ($figure), and a suite wants $MIN_FREE_GB."; lacks=1; } ;;
  esac
fi
if [ "$check" = yes ]; then
  # A laptop with its lid shut sleeps whatever holds it awake; a Mac with no lid has no such key.
  # Read whole and then looked at: a reader that stops at the first match ends ioreg on a
  # closed pipe, which under pipefail is a failed pipeline, and that would read as open.
  lid="$(ioreg -r -k AppleClamshellState -d 4 2>/dev/null || true)"
  case "$lid" in *'"AppleClamshellState" = Yes'*) err "this Mac's lid is closed."; lacks=1 ;; esac
  # A Mac whose disk is encrypted gives no file complete protection while its screen is
  # locked, and the app asks that of files in the simulator's home, under TopoTests and under
  # the UI tests alike.
  case " ${asked[*]} " in
    *" topo_unit "* | *" topo_ui:quiet "* | *" topo_ui:mic "* | *" launch "*)
      # The session of the user the suite runs as, by name: open when it is the one on the
      # screen and not locked. Another user's, or the login window's, is not this one's.
      sessions="$(ioreg -n Root -d1 2>/dev/null | tr '}' '\n' || true)"
      mine="$(grep -F "\"kCGSSessionUserNameKey\"=\"$(id -un)\"" <<<"$sessions" || true)"
      vault="$(fdesetup status 2>/dev/null || true)"
      case "$mine" in
        *'"CGSSessionScreenIsLocked"=Yes'*) open=no ;;
        *'"kCGSSessionOnConsoleKey"=Yes'*) open=yes ;;
        *) open=no ;;
      esac
      if [ "$open" = no ]; then
        case "$vault" in *"FileVault is On"*) err "this Mac's disk is encrypted and the session of $(id -un) is locked, or is not the one on the screen: no file can be given complete protection until it is unlocked, and topo_unit, topo_ui's parts and launch ask for that."; lacks=1 ;; esac
      fi
      ;;
  esac
  [ "$lacks" = 0 ] && echo "this Mac can run ${asked[*]}."
  # 3 is a lack only the Mac's person mends, preparing it for the microphone part, which a run
  # does not ask of that Mac again; 1 is any other, asked again later.
  [ "$unprepared" = 0 ] || exit 3
  exit "$lacks"
fi

mkdir -p "$RESULTS" "$cache" || exit 2
RESULTS="$(cd "$RESULTS" && pwd)"
export RESULTS

pids="$RESULTS/mac-suite.pids"
echo "$$" > "$pids"
: > "$RESULTS/suites.txt"
created=()
lane_started=no
current=""

cleanup() {
  # A signal that landed while the lane's start was under way runs this before the start's
  # status was read: it is on record beside the results, and a refusal (3) is another run's lane.
  if [ "$lane_started" = starting ]; then
    [ "$(cat "$RESULTS/lane-start.status" 2>/dev/null)" = 3 ] || lane_started=yes
  fi
  [ "$lane_started" = yes ] && scripts/ci-audio-lane.sh stop
  local udid
  for udid in ${created[@]+"${created[@]}"}; do
    xcrun simctl shutdown "$udid" >/dev/null 2>&1
    xcrun simctl delete "$udid" >/dev/null 2>&1
  done
  rm -f "$pids"
}
trap cleanup EXIT
# Only the command this run is waiting on, by the pid recorded for it, and the scripts' tests'
# process group. That group is found on the job table bash keeps, which has a job from the
# moment the command that started it completes and drops it once it has ended, never on a list
# of pids: the one job that leads a process group of its own (the tests' subshell, started under
# job control) is signalled as a group, so the tests and whatever they started end with it. A
# pid or a group id a job that has ended held, which the Mac may have given to another process
# since, is on no list this reads. The line says which groups were signalled.
ended() {
  local p signalled=""
  [ -n "$current" ] && kill "$current" 2>/dev/null
  for p in $(jobs -pr); do
    [ "$(ps -o pgid= -p "$p" 2>/dev/null | tr -d ' ')" = "$p" ] || continue
    kill -- "-$p" 2>/dev/null && signalled="$signalled $p"
  done
  echo "error: mac-suite.sh was ended by a signal${signalled:+; it signalled process group$signalled}." >&2
  exit 143
}
trap ended TERM INT HUP

say() { printf '\n==> %s\n' "$*"; }

# run <log> <command>... — the command in the background under `wait`, so a signal reaches the
# trap at once, with everything it prints in the log as well.
run() {
  local log="$1" status
  shift
  "$@" > >(tee "$log") 2>&1 &
  current=$!
  echo "$current" >> "$pids"
  wait "$current"
  status=$?
  current=""
  return "$status"
}

# bounded <seconds> <command>... — the command, ended past its bound with what it started: a hang
# is a failure with a log, minutes in, and a child of the command's that holds on (a test runner,
# a simulator's tool) is ended with it rather than left running past the suite. Only ever under
# `run`, whose background subshell this `exec` replaces with a perl that runs the command as its
# child and waits on it, so the pid `run` records is that perl's: a TERM or HUP to it is passed on
# to the command and everything under it that one listing finds, the command held stopped while
# it is listed so its children are not orphaned out of the tree first (a listing that does not
# answer, which has the bound below, sends it to the command alone, late by that bound, and is
# said on stderr; a second of these signals waits for the first's listing and is sent to the tree
# it found, and none can continue
# a command the bound has stopped), and it exits as the command did (an INT is passed on
# too, though a command `run` starts in the background ignores one, as it always has). Those
# signals are held blocked from before the fork until the perl's own handlers stand, so one that
# lands in between is passed on rather than ending the perl and leaving the command running.
# Past the bound it stops the command (SIGSTOP, so it starts nothing more), takes the tree under
# it from one listing of every process, sends KILL to the command and all of the tree, says so on
# stderr and exits 142, as a process ended by SIGALRM does. The listing has a bound of its own
# (`ps` given 10 s on the monotonic clock to answer and exit, then killed and left): one that does
# not answer or exit in time, fails or lists nothing leaves the
# command killed and its descendants unlisted, and the line says they may still be running. A
# process the tree starts between the stop and the listing, or one that left it before (a daemon,
# reparented to launchd), is not in it; the command itself always is. The command stays in this
# script's process group, so a signal to that group reaches it too.
bounded() {
  local seconds="$1"
  shift
  exec perl -e '
    use POSIX ();
    use Time::HiRes ();
    my $bound = shift;
    my $held = POSIX::SigSet->new(POSIX::SIGTERM(), POSIX::SIGINT(), POSIX::SIGHUP());
    my $before = POSIX::SigSet->new;
    POSIX::sigprocmask(POSIX::SIG_BLOCK(), $held, $before) or die "sigprocmask: $!\n";
    now();
    my $child = fork // die "fork: $!\n";
    if (!$child) {
      POSIX::sigprocmask(POSIX::SIG_SETMASK(), $before);
      exec { $ARGV[0] } @ARGV; print STDERR "$ARGV[0]: $!\n"; POSIX::_exit(127);
    }
    # Every process as "pid ppid" lines, or undef when ps has not answered whole and exited 0
    # inside 10 s on the monotonic clock. It is forked by hand onto a plain pipe, so nothing here
    # (a close, a handle going out of scope) waits on a ps that has not exited; one that has not by
    # the deadline is killed and left. (TOPO_SUITE_PS names another ps for scripts/tests/mac-suite-test.sh alone.)
    sub now { Time::HiRes::clock_gettime(Time::HiRes::CLOCK_MONOTONIC()) }
    sub listing {
      my $until = now() + 10;
      pipe(my $from, my $to) or return undef;
      my $ps = fork;
      if (!defined $ps) { close $from; close $to; return undef }
      if (!$ps) {
        $SIG{$_} = "DEFAULT" for qw(TERM INT HUP ALRM PIPE);
        POSIX::sigprocmask(POSIX::SIG_SETMASK(), $before);
        close $from; open(STDOUT, ">&", $to) or POSIX::_exit(127);
        my $cmd = $ENV{TOPO_SUITE_PS} || "/bin/ps";
        exec { $cmd } $cmd, "-A", "-o", "pid=", "-o", "ppid="; POSIX::_exit(127);
      }
      close $to;
      my ($text, $bits, $chunk, $ended, $status) = ("", "", undef, 0, undef);
      vec($bits, fileno($from), 1) = 1;
      while ((my $left = $until - now()) > 0) {
        if (!$ended) {
          my $ready = select(my $can = $bits, undef, undef, $left);
          next if $ready < 0 && $!{EINTR};
          last if $ready < 0;
          next if $ready == 0;
          my $got = sysread($from, $chunk, 65536);
          next if !defined $got && $!{EINTR};
          if ($got) { $text .= $chunk; next }
          last unless defined $got;
          $ended = 1;
        }
        my $reaped = waitpid($ps, POSIX::WNOHANG());
        if ($reaped == $ps) { $status = $?; last }
        last if $reaped < 0;
        select(undef, undef, undef, 0.05);
      }
      close $from;
      if (!defined $status) { kill "KILL", $ps; waitpid($ps, POSIX::WNOHANG()); return undef }
      return $ended && $status == 0 && $text ne "" ? $text : undef;
    }
    # The command and every process under it, and whether the listing answered.
    sub tree {
      my $text = listing();
      return (0, $child) unless defined $text;
      my %under;
      for (split /\n/, $text) { my ($pid, $parent) = split; push @{$under{$parent}}, $pid if defined $parent }
      my @all = ($child);
      for (my $i = 0; $i < @all; $i++) { push @all, @{$under{$all[$i]} || []} }
      return (1, @all);
    }
    # A signal that waited for the listing of the one before it, inside a second of its end,
    # is sent to that tree rather than listing another, so it is late by one listing at most.
    my ($listed_at, @listed) = (now() - 60);
    # Set first in the handler of the bound: a forwarded signal perl took before the alarm and runs
    # under it returns at once, so nothing continues the command the bound has stopped.
    my $bounding = 0;
    for my $name (qw(TERM INT HUP)) {
      $SIG{$name} = sub {
        return if $bounding;
        local ($?, $!);
        POSIX::sigprocmask(POSIX::SIG_BLOCK(), $held);
        kill "STOP", $child;
        my ($whole, @all) = now() - $listed_at < 1 ? @listed : tree();
        ($listed_at, @listed) = (now(), $whole, @all);
        kill $name, @all;
        kill "CONT", $child;
        print STDERR "$ARGV[0] was sent SIG$name, but the processes under it could not be listed and may still be running.\n" unless $whole;
        POSIX::sigprocmask(POSIX::SIG_SETMASK(), $before);
      };
    }
    # A stderr nobody reads (its tee ended by the same group signal) is no reason to stop
    # enforcing the bound: a write to it fails rather than ending the perl.
    $SIG{PIPE} = "IGNORE";
    $SIG{ALRM} = sub {
      $bounding = 1;
      POSIX::sigprocmask(POSIX::SIG_BLOCK(), $held);
      kill "STOP", $child;
      my ($whole, @all) = tree();
      kill "KILL", @all;
      print STDERR $whole
        ? "error: $ARGV[0] ran past its bound of $bound s; it and the processes under it were ended.\n"
        : "error: $ARGV[0] ran past its bound of $bound s; it was ended, but the processes under it could not be listed and may still be running.\n";
      POSIX::_exit(142);
    };
    alarm $bound;
    POSIX::sigprocmask(POSIX::SIG_SETMASK(), $before);
    my $status;
    while (1) { my $got = waitpid($child, 0); if ($got == $child) { $status = $?; last } die "waitpid: $!\n" unless $!{EINTR} }
    exit($status & 127 ? 128 + ($status & 127) : $status >> 8)' "$seconds" "$@"
}

# new_simulator <label> <runtime> <name prefix> — a device of this run's own, of the type of the
# first available device of that runtime by name, its udid in $udid. Deleted when the run ends,
# by the EXIT trap, which a SIGKILL never runs: so first every device a run left behind is
# deleted, one named for a run (`topo-validate-<label>-<pid>`) whose pid is not running.
new_simulator() {
  local type stale name
  while read -r stale name; do
    ps -p "${name##*-}" >/dev/null 2>&1 && continue
    echo "Simulator: deleting $name ($stale), left by a run that is gone"
    xcrun simctl shutdown "$stale" >/dev/null 2>&1
    xcrun simctl delete "$stale" >/dev/null 2>&1
  done < <(xcrun simctl list devices --json 2>/dev/null | jq -r '
    .devices[]? | .[]? | select((.name // "") | test("^topo-validate-[a-z]+-[0-9]+$")) | "\(.udid) \(.name)"' 2>/dev/null)
  type="$(xcrun simctl list devices available --json | jq -r --arg rt "$2" --arg p "$3" '
    [.devices[$rt] // [] | .[] | select(.name | startswith($p))]
    | sort_by(.name) | .[0] | if . then .deviceTypeIdentifier else empty end')"
  [ -n "$type" ] || { err "no $3 simulator for $2 on this Mac."; xcrun simctl list runtimes; return 1; }
  udid="$(xcrun simctl create "topo-validate-$1-$$" "$type" "$2")" || { err "could not create a $type simulator."; return 1; }
  created+=("$udid")
  echo "Simulator: $udid ($type, $2)"
}

# What every suite needs before its own work: the pinned toolchain, the XcodeGen projects
# generated from project.yml, so a file on disk the committed project does not list is still
# compiled, the committed Topo.xcodeproj the same as the one generated, and the guest's framework
# every Topo scheme resolves.
prepare() {
  say "Toolchain"
  [ "$(uname -m)" = arm64 ] || { err "this Mac is $(uname -m), not arm64."; return 1; }
  pinned_tools || return 1
  echo "DEVELOPER_DIR=${DEVELOPER_DIR:-(the selected Xcode)}"
  sw_vers
  xcodebuild -version
  swift --version

  say "Generate Xcode projects (XcodeGen)"
  # XcodeGen writes <name>.xcodeproj, and a name with a folder in it can put that where git ignores
  # it, so the project's name is held to Topo before anything is compared.
  local generates
  generates="$(xcodegen dump --spec project.yml --type json 2>/dev/null | jq -r '.name // empty' 2>/dev/null)" || generates=""
  [ "$generates" = Topo ] \
    || { err "project.yml generates ${generates:-(a name xcodegen dump could not say)}.xcodeproj, not the Topo.xcodeproj the suites and releases build."; return 1; }
  xcodegen generate --spec project.yml || return 1
  (cd Womble && xcodegen generate --spec project.yml) || return 1
  # The suites build the project generated here, and archive-upload.sh and hub-release.sh build the
  # committed one, so the two are held the same: generation that changes the committed project
  # fails every suite (Package.resolved, whose originHash a resolution rewrites, is compared by pin
  # instead). A git that cannot say is a failure too. Womble's generation reorders resource IDs,
  # so its project is reported and not gated.
  local drift
  drift="$(git status --porcelain --untracked-files=all -- '*.xcodeproj/*' ':(exclude)Womble/*' ':(exclude)*.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved')" \
    || { err "git could not say whether generation changed the committed Topo.xcodeproj."; return 1; }
  if [ -n "$drift" ]; then
    err "generating from project.yml changes the committed Topo.xcodeproj; run \`xcodegen generate\` and commit what it writes:"
    echo "$drift" >&2
    return 1
  fi
  git status --short -- Womble/Womble.xcodeproj || true

  # The guest's kernel: OpenMinis/ish-arm64 at its pin with Topo's patches, never committed.
  # The script keeps a framework whose inputs stamp matches.
  say "Build the guest's framework (scripts/build-ish.sh)"
  run "$RESULTS/build-ish.log" scripts/build-ish.sh || return 1
  # The voice's compiled core (Packages/PhononTTS), fetched by checksum, never committed; its zip
  # is kept in the cache, so a slot or a Mac's checkout made afresh takes it from there.
  say "Fetch the voice's core (scripts/fetch-phonon.sh)"
  run "$RESULTS/fetch-phonon.log" scripts/fetch-phonon.sh "$cache/phonon" || return 1
  # The memory brake's refresh and the DNS stub's port are what the patches add and the app
  # sets: a library without them is a kernel built from the fork unpatched.
  local slice symbols symbol
  for slice in Packages/TopoUserland/Frameworks/TopoIsh.xcframework/*/libTopoIsh.a; do
    symbols="$(nm -gU "$slice")" || return 1
    for symbol in ish_mem_refresh_hook ish_dns_sentinel_port topo_ish_set_dns_port; do
      grep -q " _$symbol\$" <<< "$symbols" || { err "$slice does not export $symbol."; return 1; }
    done
  done
}

# The app targets' own suite (TopoTests), hosted by the iOS app and covering the code the watch
# and TV builds share with the phone, and the userland package's two bundles.
suite_topo_unit() {
  local status=0 udid rootfs shell claude select=()
  unit_steps() {
    fresh_packages
    say "The rootfs, bash and Claude Code for the userland suites"
    rootfs="$(scripts/fetch-pinned.sh alpine-minirootfs "$cache/rootfs")" || return 1
    shell="$(scripts/fetch-pinned.sh alpine-bash "$cache/alpine-bash")" || return 1
    claude="$(scripts/fetch-pinned.sh claude-code "$cache/claude-code")" || return 1
    # Silero's detector (1 MB), which SileroLoadTests loads as the app does, in the cache the full
    # lane's microphone test reads the rest of the ear's models from; and on the full lane Smart
    # Turn's model and Parakeet Ultra for their real tests, which the fast lane leaves out by name
    # rather than skip.
    local named=(silero-vad-coreml)
    if [ "$lane" = full ]; then
      named+=(smart-turn-v3 parakeet-ultra)
    else
      select=("-skip-testing:$REAL_TURN_TEST" "-skip-testing:$REAL_HEAD_TEST")
      echo "Fast lane: $REAL_TURN_TEST and $REAL_HEAD_TEST are deselected."
    fi
    say "The unit suite's models: ${named[*]}"
    scripts/fetch-ear-models.sh "$cache/ear-models" "${named[@]}" || return 1
    new_simulator unit "$IOS_SIMULATOR_RUNTIME" iPhone || return 1

    say "xcodebuild build-for-testing (Topo)"
    run "$RESULTS/Topo-unit-build.log" xcodebuild build-for-testing \
      -project Topo.xcodeproj -scheme Topo "${PACKAGES[@]}" \
      -destination "platform=iOS Simulator,id=$udid" || return 1

    # PhoneToolsTests and PhotosToolTests run the phone tools against the simulator's own
    # EventKit, Contacts and Photos stores, which answer only with access granted. Granted here,
    # not by a prompt, since nobody is there to answer one.
    say "Boot the simulator and grant calendar, reminders, contacts and photos access"
    xcrun simctl boot "$udid" || return 1
    xcrun simctl bootstatus "$udid" -b >/dev/null || return 1
    local service
    for service in calendar reminders contacts photos; do
      xcrun simctl privacy "$udid" grant "$service" zone.hexagon.topo || return 1
    done
    # The photos grant is full access only at the permission's second version: a row at the
    # first reads as leave to add only, and a read of the library would put the prompt up.
    # simctl of the pinned Xcode writes the second, so the simulator is booted once; the row is
    # read where the simulator keeps it, and one at any other version fails here by name.
    local tcc="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/TCC/TCC.db"
    [ "$(sqlite3 "$tcc" "select auth_value, auth_version from access where client='zone.hexagon.topo' and service='kTCCServicePhotos'")" = "2|2" ] \
      || { err "the simulator's photos grant is not full access (auth_value|auth_version 2|2 in $tcc)."; return 1; }

    # The cooperative pool pinned to one thread in the test runner, as for the package suites:
    # the guest's pipes and waits block, and a block that lands on the pool hangs here rather
    # than on a phone. The host app's ear is held at loading (`TOPO_DEBUG_EAR`): its real ear
    # copies Ultra from its source and compiles it with CoreML on that one thread, about three seconds that
    # land in whichever test is running and hold back every timed wait in it. The tests that
    # want a real model load their own (`TEST_RUNNER_TOPO_UNIT_EAR_MODELS`).
    # GuestDNSTests' stub stands on port 53, which a VM's DNS proxy holds while one runs here; a
    # Mac that runs VMs keeps the port from its login (dotfiles tools/port53-holder) and lends it.
    # A socket left by a holder that died refuses the connection, and the stub binds the port itself.
    say "xcodebuild test (Topo, unit and userland)"
    local port53=() holder="${TOPO_PORT53_HOLDER:-$HOME/Library/Caches/port53-holder/socket}"
    [ -S "$holder" ] && port53=("TEST_RUNNER_TOPO_PORT53_SOCKET=$holder")
    rm -rf "$RESULTS/Topo-unit.xcresult"
    run "$RESULTS/Topo-unit.log" bounded 2400 env ${port53[@]+"${port53[@]}"} \
      "TEST_RUNNER_TOPO_USERLAND_ROOTFS=$rootfs" "TEST_RUNNER_TOPO_USERLAND_SHELL=$shell" \
      "TEST_RUNNER_TOPO_USERLAND_CLAUDE=$claude" "TEST_RUNNER_TOPO_UNIT_EAR_MODELS=$cache/ear-models" \
      TEST_RUNNER_LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 TEST_RUNNER_TOPO_DEBUG_EAR=loading \
      xcodebuild test-without-building \
      -project Topo.xcodeproj -scheme Topo "${PACKAGES[@]}" \
      -destination "platform=iOS Simulator,id=$udid" \
      "${NO_DIAGNOSE[@]}" \
      -skip-testing:TopoUITests ${select[@]+"${select[@]}"} \
      -resultBundlePath "$RESULTS/Topo-unit.xcresult"
  }
  unit_steps || status=1
  # The exit codes above say nothing about a target the scheme dropped; this reads what
  # actually ran, and after a failed step reports a missing result bundle as such.
  say "Require every test target ran and passed"
  scripts/ci-require-tests.sh xcresult "$RESULTS/Topo-unit.xcresult" TopoTests TopoUserlandTests TopoUserlandBrakeTests || status=1
  return "$status"
}

# The UI tests (TopoUITests), behind the input-capable audio lane on every lane: the press tests
# over the stub and loading ears need no model, but `MicrophonePressTests` asserts buffers and
# samples reached the tap, which only a host with an input delivers.
# Whether the display's hold stands: its `caffeinate` running, and the assertion it takes among
# the ones the system counts. Asked for three seconds, since the assertion follows the start.
display_hold=""
display_held() {
  local n held
  for n in $(seq 30); do
    kill -0 "$display_hold" 2>/dev/null || return 1
    # Read whole and then searched: a search that stops at its first match ends `pmset` with a
    # signal while it still has lines to write, and under pipefail that reads as no match.
    held="$(pmset -g assertions 2>/dev/null)"
    ! grep -q "pid $display_hold(caffeinate).*PreventUserIdleDisplaySleep" <<<"$held" || return 0
    perl -e 'select(undef,undef,undef,0.1)'
  done
  return 1
}
# The quiet part's hold is at run time: the runner's environment carries
# `TEST_RUNNER_TOPO_QUIET_LANE=1` (XCTest hands the runner `TOPO_QUIET_LANE=1`), and
# `TopoApplication` (Tests/ClientUI/TopoLaunch.swift), the one application the UI suites launch,
# then sets `TOPO_DEBUG_EAR` and `TOPO_DEBUG_VOICE` to `loading` at every `launch()` and
# `activate()`, whatever a suite set before it; `QuietLaneTests` reads that back from the app.
# `quiet_launches` is the fast refusal of a route round it, ahead of the part's tests: the
# token `XCUIApplication` anywhere under the UI tests but TopoLaunch.swift (a suite making an
# application that is not `TopoApplication`), or TopoLaunch.swift not naming `TOPO_QUIET_LANE`.
# It parses nothing: the token in a comment or a string is refused too, and a word is changed.
# What the part's tests fetched is `quiet_models`, after them, which is the proof.
QUIET_TESTS=Tests/ClientUI
QUIET_LAUNCH="$QUIET_TESTS/TopoLaunch.swift"
quiet_launches() {
  local bad=0 found
  grep -q TOPO_QUIET_LANE "$QUIET_LAUNCH" 2>/dev/null \
    || { echo "$QUIET_LAUNCH: does not name TOPO_QUIET_LANE, so nothing holds the quiet part's launches"; bad=1; }
  found="$(grep -rn --include='*.swift' XCUIApplication "$QUIET_TESTS" | grep -v "^$QUIET_LAUNCH:")"
  [ -z "$found" ] || { echo "$found"; bad=1; }
  return "$bad"
}
# quiet_models <udid> — the proof the quiet part fetched no model: the app's data container on
# that simulator, read after the part's tests and before the run deletes the simulator, holds no
# file under the ear's or the voice's homes (in Application Support: the ear's store,
# `BundleStore`'s `Ear/parakeet-ultra`, and the `Ear/parakeet-ultra.partial` its copy
# is made in; the `ModelStore.directory(for:)` of a phone's earlier Parakeet v2,
# `Models/parakeet-tdt-0.6b-v2`; FluidAudio's own `FluidAudio/Models` where the spotter lives, and
# `Models/parakeet-ctc-110m-coreml`, where a set made before its home sits until `rehome` moves it;
# the voice's store, `Voice/phonon-40m-en`, and the `Voice/phonon-40m-en.partial` its copy is made
# in). The rest of `Models/` is the guest's: its rootfs and bash, which the
# quiet part fetches, and Claude Code (`place_claude`). Each file found is named; no folder, or folders with no file in them,
# is nothing fetched. A container, a folder on the way to a home or a folder in one that cannot
# be read is a failure, named, since nothing was proved there. The device's own download
# staging is listed after, and judges nothing.
quiet_models() {
  local container home at part parts files found="" unread="" status=0
  container="$(xcrun simctl get_app_container "$1" zone.hexagon.topo data 2>/dev/null)" && [ -d "$container" ] \
    || { err "topo_ui:quiet: the app's data container on $1 could not be read, so nothing shows the part fetched no model."; return 1; }
  for home in Ear/parakeet-ultra Ear/parakeet-ultra.partial Models/parakeet-tdt-0.6b-v2 Models/parakeet-ctc-110m-coreml Voice/phonon-40m-en Voice/phonon-40m-en.partial FluidAudio/Models; do
    # Down to the home a folder at a time: a folder that cannot be listed or entered is unread,
    # and only a name missing from one that can be is no home.
    IFS=/ read -ra parts <<<"Library/Application Support/$home"
    at="$container"
    for part in "${parts[@]}"; do
      [ -r "$at" ] && [ -x "$at" ] || { unread+="  ${at#"$container/"}: cannot be listed or entered"$'\n'; at=""; break; }
      [ -e "$at/$part" ] || [ -L "$at/$part" ] || { at=""; break; }
      at="$at/$part"
    done
    [ -n "$at" ] || continue
    if files="$(cd "$container" && find "${at#"$container/"}" ! -type d 2>"$RESULTS/quiet-models.err")"; then
      [ -z "$files" ] || found+="$(sed 's/^/  /' <<<"$files")"$'\n'
    else
      unread+="$(sed 's/^/  /' "$RESULTS/quiet-models.err")"$'\n'
      [ -z "$files" ] || found+="$(sed 's/^/  /' <<<"$files")"$'\n'
    fi
  done
  rm -f "$RESULTS/quiet-models.err"
  # The background session's transfers in flight are staged at the device's root, not in the
  # container, under anonymous names, and the guest's downloads share the session: what is
  # there is said for the record and judges nothing.
  local root staging
  root="$(xcrun simctl list devices --json 2>/dev/null | jq -r --arg u "$1" '[.devices[][] | select(.udid == $u)][0].dataPath // empty' 2>/dev/null)"
  staging="$root/Library/Caches/com.apple.nsurlsessiond/Downloads/zone.hexagon.topo"
  if [ -z "$root" ]; then echo "The simulator's data root was not found; its download staging is not listed."
  elif [ -d "$staging" ]; then echo "In the device's download staging for the app (for the record):"; find "$staging" ! -type d | sed 's/^/  /'
  else echo "No download staging for the app on the device."; fi
  if [ -n "$found" ]; then
    err "topo_ui:quiet fetched models its launches hold loading (TOPO_DEBUG_EAR, TOPO_DEBUG_VOICE); in the app's data container on $1:"
    printf '%s' "$found" >&2; status=1
  fi
  if [ -n "$unread" ]; then
    err "topo_ui:quiet: part of the app's data container on $1 could not be read, so nothing shows the part fetched no model there:"
    printf '%s' "$unread" >&2; status=1
  fi
  [ "$status" = 1 ] || echo "No ear or voice model in the app's data container."
  return "$status"
}
# simulator_mic_prompted <since> — whether macOS asked on this Mac's screen, since then, whether
# the Simulator may use the microphone, and says so when it did. Nobody answers that on a lent
# Mac, and the simulator's audio waits on the answer until the app's audio call times out, so
# every press test reads as a crash; a Mac whose person allowed it once is never asked again.
simulator_mic_prompted() {
  local said
  said="$(bounded 120 log show --style compact --start "$1" --predicate 'process == "tccd" AND eventMessage CONTAINS "AUTHREQ_PROMPTING" AND eventMessage CONTAINS "kTCCServiceMicrophone" AND eventMessage CONTAINS "SimulatorTrampoline"' 2>/dev/null || true)"
  grep -q "AUTHREQ_PROMPTING" <<<"$said" || return 1
  err "macOS asked on this Mac's screen whether the Simulator (com.apple.CoreSimulator.SimulatorTrampoline) may use the microphone, and the press tests waited on the answer: this Mac's person allows it, once (docs/simulator.md, *A lent Mac's microphone*)."
}

# The guest's Claude Code in the app's data container on a UI simulator, as `ModelStore` keeps it:
# the file, and beside it the ledger that names its digest, without which the app downloads it again.
CLAUDE_HOME="Library/Application Support/Models/claude-code"
# place_claude <udid> — installs the built app and puts this Mac's kept copy of Claude Code there
# (`fetch-pinned.sh`, which holds it to the manifest's size and digest), a clone where the volume
# can, so no UI test waits on a download of a third of a gigabyte that a new simulator would
# otherwise make beside them. The guest's small downloads (its rootfs and bash) are the app's own.
# The placed file's inode is left in $claude_inode.
claude_inode=""
place_claude() {
  local settings app claude container sha
  settings="$(xcodebuild -showBuildSettings -json -project Topo.xcodeproj -scheme Topo "${PACKAGES[@]}" \
    -destination "platform=iOS Simulator,id=$1" 2>"$RESULTS/place-claude.err")" \
    && app="$(jq -er '[.[] | select(.target == "Topo") | .buildSettings | "\(.TARGET_BUILD_DIR)/\(.FULL_PRODUCT_NAME)"][0]' <<<"$settings")" \
    && [ -d "$app" ] \
    || { cat "$RESULTS/place-claude.err" >&2; err "the built app was not found, so Claude Code could not be placed in it."; return 1; }
  claude="$(scripts/fetch-pinned.sh claude-code "$cache/claude-code")" || return 1
  sha="$(jq -er '.models[] | select(.id == "claude-code") | .files[] | select(.path == "claude") | .sha256' Apps/Topo/Resources/models.json)" \
    || { err "the manifest names no digest for claude-code's claude."; return 1; }
  xcrun simctl install "$1" "$app" || { err "the built app could not be installed on $1."; return 1; }
  container="$(xcrun simctl get_app_container "$1" zone.hexagon.topo data)" && [ -d "$container" ] \
    || { err "the app's data container on $1 could not be read, so Claude Code could not be placed in it."; return 1; }
  mkdir -p "$container/$CLAUDE_HOME" \
    && cp -c "$claude" "$container/$CLAUDE_HOME/claude" \
    && jq -n --arg sha "$sha" '{claude: $sha}' > "$container/$CLAUDE_HOME/.verified.json" \
    && claude_inode="$(stat -f %i "$container/$CLAUDE_HOME/claude")" \
    || { err "Claude Code could not be placed in the app's data container on $1."; return 1; }
  echo "Claude Code placed from $claude"
}
# claude_kept <udid> — after the tests, the app still has the file that was placed, by its inode:
# another there is one the app downloaded, or none at all, and the tests ran beside that download.
claude_kept() {
  local container now=""
  container="$(xcrun simctl get_app_container "$1" zone.hexagon.topo data 2>/dev/null)" \
    && now="$(stat -f %i "$container/$CLAUDE_HOME/claude" 2>/dev/null)"
  [ -n "$now" ] && [ "$now" = "$claude_inode" ] \
    || { err "the app did not keep the Claude Code placed for it (scripts/mac-suite.sh, place_claude), so the UI tests ran beside a download of it."; return 1; }
  echo "The app kept the Claude Code placed for it."
}

# suite_topo_ui <whole|quiet|mic|launch>: `launch` is the quiet part with one class in it.
suite_topo_ui() {
  local part="$1" status=0 udid models="" lane_status name=Topo-ui quiet=no
  local label=""
  [ "$part" = whole ] || { name="Topo-ui-$part"; label=", $part"; }
  case "$part" in quiet | launch) quiet=yes ;; esac
  ui_steps() {
    fresh_packages
    echo "Lane: $lane"
    if [ "$quiet" = yes ]; then
      local loud
      loud="$(quiet_launches)" || { err "the UI tests name XCUIApplication outside TopoLaunch.swift, a route round TopoApplication, which holds the ear and the voice loading on the quiet part (TOPO_QUIET_LANE), or TopoLaunch.swift does not name that marker; the quiet part has no lane for the real ones. No test was run."; echo "$loud" >&2; return 1; }
    fi
    if [ "$quiet" = no ]; then
      # BlackHole as this Mac's default input and output, and the fixture looping into it from
      # one long-lived feeder. It starts before the simulator boots, because a simulator's audio
      # binds to the coreaudiod it booted against and the lane restarts coreaudiod.
      say "Audio loopback for the microphone test"
      # The display is kept on for as long as this script lives: when it sleeps the loopback's
      # input goes silent and stays so until the lane is started again, and the microphone test
      # hears nothing. No lane is started without the hold, no test is started once it has ended,
      # and a suite whose tests it ended under is red.
      caffeinate -d -w $$ &
      display_hold=$!
      display_held || { err "the display could not be held on: \`caffeinate -d\` (pid $display_hold) is not running with its hold among \`pmset -g assertions\`. No audio lane was started."; return 1; }
      # Ours to stop from the moment `start` is called, not from its success: one that fails
      # after pinning the devices, or a signal while it is under way, leaves a feeder and the
      # Mac's defaults on BlackHole, and every later lane refused. A start that refuses (exit 3)
      # found another run's lane, which is not this run's to stop. The lane is recorded as this
      # run's (AUDIO_LANE_OWNER), so a run that starts one after this has been SIGKILLed stops
      # it and starts its own rather than refusing.
      # The start and the note of how it ended are one command to this shell, so a signal's trap
      # cannot run between them.
      rm -f "$RESULTS/lane-start.status"
      lane_started=starting
      (AUDIO_LANE_OWNER=$$ scripts/ci-audio-lane.sh start; echo $? > "$RESULTS/lane-start.status")
      lane_status="$(cat "$RESULTS/lane-start.status" 2>/dev/null || echo 1)"
      if [ "$lane_status" = 3 ]; then
        lane_started=no
        err "another audio lane is running on this Mac (a sibling's --talk run, or a validation still going); this one was not started. Run again once it has stopped."
        return 1
      fi
      lane_started=yes
      [ "$lane_status" = 0 ] || return 1
    fi

    new_simulator ui "$IOS_SIMULATOR_RUNTIME" iPhone || return 1
    xcrun simctl boot "$udid" || return 1

    # Parakeet's models, fetched from the manifest's pinned revisions and verified file by
    # file. The full lane only.
    if [ "$lane" = full ] && [ "$quiet" = no ]; then
      say "The ear's models for the microphone test"
      scripts/fetch-ear-models.sh "$cache/ear-models" || return 1
      models="$cache/ear-models"
    fi

    say "xcodebuild build-for-testing (Topo)"
    run "$RESULTS/$name-build.log" xcodebuild build-for-testing \
      -project Topo.xcodeproj -scheme Topo "${PACKAGES[@]}" \
      -destination "platform=iOS Simulator,id=$udid" || return 1

    # The microphone test counts the permission prompts the run raises, and holds that there
    # is exactly one and that it is the microphone's. That count is only exact on a simulator
    # that has answered nothing, so the app's grants are cleared first and the flag tells the
    # test so.
    xcrun simctl bootstatus "$udid" -b >/dev/null || return 1
    say "Claude Code for the guest, from this Mac's cache"
    place_claude "$udid" || return 1
    if [ "$quiet" = no ]; then
      say "Clear Topo's privacy grants on the simulator"
      xcrun simctl privacy "$udid" reset all zone.hexagon.topo || return 1

      # A lane that has died fails here by name, before and after the suite, rather than only as
      # a silent tap inside the microphone test.
      say "Audio lane holds before the microphone test"
      scripts/ci-audio-lane.sh check before || return 1
      # The hold is one process from before the lane to after the tests, so the same pid still
      # holding after the tests held throughout; asked here too, so no test starts under one
      # that ended while the simulator booted and the app built.
      display_held || { err "the display's hold (\`caffeinate -d\`, pid $display_hold) ended before the tests began, so the display could sleep and silence the loopback. No test was run."; return 1; }
    fi

    say "xcodebuild test (Topo, UI${label})"
    local select=(-only-testing:TopoUITests) ui_status=0
    case "$part" in
      quiet) select+=("-skip-testing:$MIC_CLASS") ;;
      mic) select=("-only-testing:$MIC_CLASS") ;;
      launch) select=("-only-testing:$LAUNCH_CLASS") ;;
    esac
    if [ "$lane" = fast ] && [ "$quiet" = no ]; then
      select+=("-skip-testing:$REAL_EAR_TEST")
      echo "Fast lane: $REAL_EAR_TEST is deselected."
    fi
    rm -rf "$RESULTS/$name.xcresult"
    # The lane and the reset are declared to the test runner, which then fails a hold refused
    # for want of an input and holds the prompt count exact.
    # The quiet part declares neither: nothing in it holds the microphone or counts a prompt.
    # It declares itself, and every launch holds the ear and the voice loading (`TopoApplication`).
    local runner=(TEST_RUNNER_TOPO_QUIET_LANE=1)
    [ "$quiet" = yes ] || runner=(TEST_RUNNER_TOPO_UITEST_AUDIO_INPUT=1 TEST_RUNNER_TOPO_UITEST_PRIVACY_RESET=1)
    [ -z "$models" ] || runner+=("TEST_RUNNER_TOPO_UITEST_EAR_MODELS=$models")
    local tests_began
    tests_began="$(date '+%Y-%m-%d %H:%M:%S')"
    run "$RESULTS/$name.log" bounded 3600 env ${runner[@]+"${runner[@]}"} xcodebuild test-without-building \
      -project Topo.xcodeproj -scheme Topo "${PACKAGES[@]}" \
      -destination "platform=iOS Simulator,id=$udid" \
      "${NO_DIAGNOSE[@]}" \
      "${select[@]}" \
      -resultBundlePath "$RESULTS/$name.xcresult" || ui_status=1
    [ "$quiet" = yes ] || [ "$ui_status" = 0 ] || simulator_mic_prompted "$tests_began" || true
    say "The guest's Claude Code is the one placed"
    claude_kept "$udid" || ui_status=1
    if [ "$quiet" = yes ]; then
      say "No ear or voice model fetched (the app's data container)"
      quiet_models "$udid" || ui_status=1
      return "$ui_status"
    fi

    say "Audio lane holds after the microphone test"
    scripts/ci-audio-lane.sh check after || ui_status=1
    display_held || { err "the display's hold (\`caffeinate -d\`, pid $display_hold) ended under the tests, so the display could sleep and silence the loopback."; ui_status=1; }
    return "$ui_status"
  }
  ui_steps || status=1
  # This Mac's default input and output go back to what `start` found.
  if [ "$lane_started" = yes ]; then
    scripts/ci-audio-lane.sh stop || status=1
    lane_started=no
  fi
  # The target as a whole; and on the full lane the real-ear test by name: the target check
  # counts test cases, and a lane that meant to run Parakeet and did not would still pass it.
  say "Require every test target ran and passed"
  scripts/ci-require-tests.sh xcresult "$RESULTS/$name.xcresult" TopoUITests || status=1
  # The parts are all but one class and that class: it is in the microphone part's results,
  # passed, and not in the quiet part's.
  case "$part" in
    quiet) scripts/ci-require-tests.sh absent "$RESULTS/$name.xcresult" "$MIC_CLASS" || status=1 ;;
    mic) scripts/ci-require-tests.sh named "$RESULTS/$name.xcresult" "$MIC_CLASS" || status=1 ;;
    launch) scripts/ci-require-tests.sh named "$RESULTS/$name.xcresult" "$LAUNCH_CLASS" || status=1 ;;
  esac
  if [ "$lane" = full ] && [ "$quiet" = no ]; then
    scripts/ci-require-tests.sh named "$RESULTS/$name.xcresult" "$REAL_EAR_TEST" || status=1
  fi
  return "$status"
}

# Each script's own test, against fakes: scripts/tests/<name>-test.sh says what it holds.
# Named, not globbed, so a test that disappears fails here. Every one runs after an earlier
# one failed. They run at once and the suite waits for them all: each runs in a scratch
# directory of its own, four of them take between one and a half and three minutes apiece (a
# bound exercised in real time, a fake that sleeps to be killed) and the rest seconds, so the
# wall is the slowest test rather than the sum. The slow four are named first and so start
# first. Each writes its own log, printed whole under its heading once it has ended, in the
# order named, so the suite's log carries every test's output in a batch at the end rather
# than live; a missing test's heading and error are printed as the start loop reaches it.
# The tests are started and waited for by a subshell that is a process group of its own (job
# control is on while it is started, which is what puts a background job in one, and off in a
# subshell, so what it starts stays in its group) and that the tests and whatever they start
# belong to, so that the signal that ends the suite ends them all: a test killed alone leaves
# the command it was waiting on running. The subshell lives until it has waited for every test,
# so while any of them runs the group's leader is a running job of this script's, which is
# what `ended` signals by: there is no list a test has to reach before a signal can end it.
suite_scripts() {
  local status=0 group
  set -m
  (
    status=0
    names=()
    started=()
    for test in ci-audio-lane validate-and-push janitor simulator-run perf-run review-verdict ci-select-lane ci-select-suites asc-pem archive-upload hub-dev-build hub-release hub-mind hub-preview-measure \
                suite-gate ci-require-tests check-built-plist check-identity check-app-ids check-built-assets maps-opens-nothing widget-extension-layout places-no-call build-ish fetch-phonon fetch-pinned phonon-bundles ear-bundle \
                model-manifest review-prompt review-cap review-carry validate-host mac-suite agent-simulator smartturn-mel review-dispatch ledger-recall buildbot \
                fetch-yq; do
      if [ ! -x "scripts/tests/$test-test.sh" ]; then
        say "scripts/tests/$test-test.sh"
        err "scripts/tests/$test-test.sh is missing."
        status=1
        continue
      fi
      "scripts/tests/$test-test.sh" > "$RESULTS/script-$test.log" 2>&1 &
      echo "$!" >> "$pids"
      names+=("$test")
      started+=("$!")
    done
    for i in ${names[@]+"${!names[@]}"}; do
      say "scripts/tests/${names[$i]}-test.sh"
      if wait "${started[$i]}"; then passed=yes; else passed=no; fi
      cat "$RESULTS/script-${names[$i]}.log"
      [ "$passed" = yes ] || { err "scripts/tests/${names[$i]}-test.sh failed."; status=1; }
    done
    exit "$status"
  ) &
  group=$!
  set +m
  echo "$group" >> "$pids"
  wait "$group" || status=1
  return "$status"
}

# Everything that is not the Topo scheme's suite. Every step runs after an earlier one failed.
suite_others() {
  local status=0 udid package

  suite_scripts || status=1

  # The committed manifest is what scripts/model-manifest.sh writes from its pins today: every
  # file fetched and hashed (kept in build/models), every package checked against Alpine's
  # index and closed. A hand edit of models.json, or a pin the script and the manifest
  # disagree on, fails here.
  say "The manifest is the script's"
  run "$RESULTS/model-manifest.log" scripts/model-manifest.sh --check || status=1

  # Named, not globbed: a package that disappears fails here instead of leaving the loop with
  # one fewer iteration. The cooperative pool is pinned to one thread: a task's thread is one
  # of a handful the whole process shares, so anything that blocks one stops every other task
  # too. Pinned, that is a suite that hangs rather than one that is slow on a Mac with cores to
  # hide it, and the bound turns the hang into a failure with a log.
  for package in TopoAuth TopoCore TopoLink TopoMascot TopoMind TopoProxy TopoTurn; do
    say "swift test ($package)"
    if [ ! -f "Packages/$package/Package.swift" ]; then
      err "Packages/$package/Package.swift is missing."
      status=1
    elif ! LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 run "$RESULTS/$package.log" bounded 600 \
           swift test --package-path "Packages/$package" --xunit-output "$RESULTS/$package.xml"; then
      err "swift test failed in $package."
      status=1
    elif ! scripts/ci-require-tests.sh xunit "$RESULTS/$package-swift-testing.xml"; then
      status=1
    fi
  done

  # Womble is an Xcode project, not a package, so it needs a simulator rather than
  # `swift test`. Its deployment target is iOS 15.
  say "xcodebuild test (Womble)"
  rm -rf "$RESULTS/Womble.xcresult"
  if new_simulator womble "$IOS_SIMULATOR_RUNTIME" iPhone; then
    run "$RESULTS/Womble.log" bounded 1200 xcodebuild test \
      -project Womble/Womble.xcodeproj -scheme Womble \
      -destination "platform=iOS Simulator,id=$udid" \
      "${NO_DIAGNOSE[@]}" \
      -resultBundlePath "$RESULTS/Womble.xcresult" || status=1
  else
    status=1
  fi
  scripts/ci-require-tests.sh xcresult "$RESULTS/Womble.xcresult" WombleTests || status=1

  # The watch and TV builds are not covered by the suite's host, so they are built for their
  # own simulators here. The watch at its deployment target, watchOS 10.0: every path above it
  # is behind an availability check, and this is where one left out fails.
  say "xcodebuild build (TopoWatch, TopoTV)"
  fresh_packages
  run "$RESULTS/TopoWatch-build.log" xcodebuild build -project Topo.xcodeproj -scheme TopoWatch "${PACKAGES[@]}" \
    -destination 'generic/platform=watchOS Simulator' -derivedDataPath build/watch || status=1
  # The complications are an extension embedded in the product, and the push a background mode
  # no setting generates: both read off the built app.
  scripts/check-built-plist.sh --watch build/watch/Build/Products/Debug-watchsimulator/TopoWatch.app || status=1
  run "$RESULTS/TopoTV-build.log" xcodebuild build -project Topo.xcodeproj -scheme TopoTV "${PACKAGES[@]}" \
    -destination 'generic/platform=tvOS Simulator' || status=1
  # The simulator's sign-in (Tests/SimulatorSignIn), which runs only by hand (`simulator-run.sh
  # --sign-in`): compiled here, so a change to it is not first found when it is needed.
  run "$RESULTS/TopoSimulatorSignIn-build.log" xcodebuild build-for-testing -project Topo.xcodeproj -scheme TopoSimulatorSignIn "${PACKAGES[@]}" \
    -destination 'generic/platform=iOS Simulator' || status=1

  # The watch's own suite (TopoWatchTests), hosted by the watch app on a watch simulator from
  # the pinned runtime, in the watch build's derived data. Booted and finished booting before
  # the run: a watch simulator xcodebuild boots itself can still be coming up when it installs
  # the host, which then fails to launch as an unknown application. Its own bound, so a hung
  # watch simulator fails here with a log.
  say "xcodebuild test (TopoWatch)"
  rm -rf "$RESULTS/TopoWatch.xcresult"
  if new_simulator watch "$WATCHOS_SIMULATOR_RUNTIME" "Apple Watch" && xcrun simctl bootstatus "$udid" -b >/dev/null; then
    run "$RESULTS/TopoWatch-test.log" bounded 900 xcodebuild test -project Topo.xcodeproj -scheme TopoWatch "${PACKAGES[@]}" \
      -destination "platform=watchOS Simulator,id=$udid" \
      "${NO_DIAGNOSE[@]}" \
      -derivedDataPath build/watch \
      -resultBundlePath "$RESULTS/TopoWatch.xcresult" || status=1
  else
    status=1
  fi
  scripts/ci-require-tests.sh xcresult "$RESULTS/TopoWatch.xcresult" TopoWatchTests || status=1

  # Compilation only, with signing off. The simulator builds never compile or link for a device,
  # and nothing else builds TopoHub, which has no test target.
  # A Release build for any iOS device and a macOS build of the hub catch compile and link
  # errors in both. They do not prove the code runs on a GPU or a device, and they do not prove
  # distribution signing: no certificate, profile or entitlement is checked with
  # CODE_SIGNING_ALLOWED=NO.
  say "xcodebuild build (Topo Release for iOS devices, TopoHub), unsigned"
  # The device build's derived data outlives the commit that made it, and what it keeps of a
  # package is wrong once the pins move: a Swift module scan still names the headers of the
  # version before, and a package whose headers moved fails the build. So it is kept only for
  # the pins it was built from, a copy of which is in it, and is made afresh for any other.
  kept_for_pins build/device
  run "$RESULTS/Topo-iOS-Release-build.log" xcodebuild build -project Topo.xcodeproj -scheme Topo "${PACKAGES[@]}" \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath build/device \
    CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION=999 \
    || { err "Topo Release for iOS devices failed to build."; status=1; }
  # The device build is the one product this check has, so the Info.plist is read off it: a
  # background mode declared where Xcode drops it is a process iOS suspends, and a version key
  # a build setting cannot reach is every TestFlight upload carrying the same build number. The
  # build above is given 999, the way archive-upload.sh gives it a real one.
  scripts/check-built-plist.sh build/device/Build/Products/Release-iphoneos/Topo.app 999 \
    || { err "the built app's Info.plist is wrong."; status=1; }
  # A build that does not ask for the voice's bundle carries none of it, which is the archive's
  # case: the weights reach TestFlight and the App Store as the asset pack.
  scripts/check-built-assets.sh build/device/Build/Products/Release-iphoneos/Topo.app \
    || { err "the built app carries a model or weights."; status=1; }
  # Topo Test, the same targets under its own identity (docs/install.md), into the same derived
  # data, so what differs is the plists, the icon and the link: a bundle that still named the
  # released app's group, scheme or extension would act on that app's data. Unsigned, so its
  # groups are read where it is signed, before it is published or installed.
  run "$RESULTS/TopoTest-iOS-Release-build.log" xcodebuild build -project Topo.xcodeproj -scheme Topo "${PACKAGES[@]}" \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath build/device -xcconfig Distribution/TopoTest.xcconfig \
    CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION=999 \
    || { err "Topo Test for iOS devices failed to build."; status=1; }
  scripts/check-built-plist.sh --identity Distribution/TopoTest.xcconfig build/device/Build/Products/Release-iphoneos/Topo.app 999 \
    || { err "the built Topo Test is not wholly Topo Test."; status=1; }
  run "$RESULTS/TopoHub-build.log" xcodebuild build -project Topo.xcodeproj -scheme TopoHub "${PACKAGES[@]}" \
    -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
    || { err "TopoHub failed to build."; status=1; }
  return "$status"
}

overall=0
if [ "$builds" = no ]; then
  prepared=yes
elif prepare; then
  prepared=yes
else
  prepared=no
  err "the toolchain, the projects or the guest's framework could not be prepared; no suite ran."
fi
for suite in "${ORDER[@]}"; do
  case " ${asked[*]} " in *" $suite "*) ;; *) continue ;; esac
  say "Suite: $suite"
  started=$SECONDS
  case "$suite" in
    topo_ui) call=(suite_topo_ui whole) ;;
    launch) call=(suite_topo_ui launch) ;;
    topo_ui:*) call=(suite_topo_ui "${suite#topo_ui:}") ;;
    *) call=("suite_$suite") ;;
  esac
  if [ "$prepared" = yes ] && "${call[@]}"; then result=success; else result=failure; overall=1; fi
  echo "$suite=$result" >> "$RESULTS/suites.txt"
  say "Suite: $suite $result in $(((SECONDS - started) / 60)) min"
done
exit "$overall"
