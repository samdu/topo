#!/bin/bash
# A timed run on a phone with nobody at it: installs a build, launches it cold with
# TOPO_PERF_SEND (Apps/Topo/PerfRun.swift), waits for the app to say the run is done, and copies
# its marks off the phone. The phone must be unlocked: devicectl refuses to launch on a locked one.
#
#   scripts/perf-run.sh [--device <id>] [--app <Topo.app>] [--build] [--fresh] [--gap <seconds>] [--spoken]
#                       [--timeout <seconds>] [--out <marks.txt>] "question" ["question" ...]
#
# --spoken sends the questions as spoken turns, so the replies are read aloud from the phone.
# --fresh times a first run: it deletes the app from the phone (its container, every download and
# compiled model with it) before installing, so it needs --app or --build naming a Topo bundle (an
# --app that is not one deletes nothing), and the app waits for
# every setup line to be done (TOPO_PERF_SETUP=1, `perf.setup.done`) before its first question.
# A reinstalled phone is a new device to the lease, so it usually opens as a viewer: make it the
# primary at the phone ("Make this device the primary…"). Its timeout is an hour unless --timeout says.
# The app is Topo Test (Distribution/TopoTest.xcconfig), beside the released Topo and never over it: an --app that is
# any other bundle, or that scripts/check-built-plist.sh refuses as Topo Test, signatures included, is refused before
# the phone is asked anything.
# --build makes the Release build first (build/dd, signed for TOPO_DEVELOPMENT_TEAM if set), once every App ID it is
# signed for is there (scripts/check-app-ids.sh); --app installs that bundle; with neither the
# build already on the phone is the one timed. It exits 4 when a question got no reply. The marks land in --out (default
# build/perf/<UTC stamp>.txt), one `mark t=<epoch ms> <name>` a line, which is what
# experiments/topo-perf/parse.py reads.
set -euo pipefail
cd "$(dirname "$0")/.."
# The build runs with every exported variable whose name says it holds a secret taken out of its
# environment, which xcodebuild writes into the build description.
source scripts/secret-env.sh

# Topo Test, never the released Topo: a build from here is development-signed, and over the released
# app it would replace it and leave the person on Development's records (docs/install.md).
identity=Distribution/TopoTest.xcconfig
bundle=zone.hexagon.topo.test
device="${TOPO_PERF_DEVICE:-}"
app="" build=no gap=5 timeout="" out="" spoken=0 fresh=0
while [ $# -gt 0 ]; do
  case "$1" in
    --device) device="$2"; shift 2 ;;
    --app) app="$2"; shift 2 ;;
    --build) build=yes; shift ;;
    --gap) gap="$2"; shift 2 ;;
    --spoken) spoken=1; shift ;;
    --fresh) fresh=1; shift ;;
    --timeout) timeout="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || { echo "no questions given" >&2; exit 2; }
# The app drops a blank question, so the count of answers would never match the count asked.
for question in "$@"; do
  [ -n "${question//[[:space:]]/}" ] || { echo "a question is blank" >&2; exit 2; }
done
[ -n "$device" ] || { echo "no device: pass --device or set TOPO_PERF_DEVICE (xcrun devicectl list devices)" >&2; exit 2; }
[ "$fresh" = 0 ] || [ -n "$app" ] || [ "$build" = yes ] || { echo "--fresh deletes the app, so it needs --app or --build" >&2; exit 2; }
if [ -z "$timeout" ]; then
  if [ "$fresh" = 1 ]; then timeout=3600; else timeout=600; fi
fi

asked=$#
send="$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@")"
out="${out:-build/perf/$(date -u +%Y%m%dT%H%M%SZ).txt}"
mkdir -p "$(dirname "$out")"

if [ "$build" = yes ]; then
  # -allowProvisioningUpdates would register a missing one, which is Sam's to do.
  scripts/check-app-ids.sh --identity "$identity"
  echo "==> building Release"
  mkdir -p build
  "${scrubbed[@]}" xcodebuild -packageAuthorizationProvider netrc -project Topo.xcodeproj -scheme Topo -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath build/dd -xcconfig "$identity" build \
    -allowProvisioningUpdates -skipPackagePluginValidation -skipMacroValidation \
    ${TOPO_DEVELOPMENT_TEAM:+DEVELOPMENT_TEAM=$TOPO_DEVELOPMENT_TEAM} \
    > build/perf-build.log 2>&1 || { tail -30 build/perf-build.log >&2; exit 1; }
  app="build/dd/Build/Products/Release-iphoneos/Topo.app"
fi
if [ -n "$app" ]; then
  # Nothing is installed, and nothing deleted, unless there is a Topo Test bundle to put there: a
  # folder that is not one, or another app, the released Topo included, is refused before the
  # phone is asked anything.
  identifier="$( [ -f "$app/Info.plist" ] && plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist" 2>/dev/null || true)"
  [ "$identifier" = "$bundle" ] || { echo "$app is ${identifier:-no app that says its bundle ID}, not $bundle, so nothing was installed or deleted" >&2; exit 2; }
  # And it is that in every bundle and signature, built here or handed in: one that names the
  # released app's groups, or is signed for CloudKit's Production, would act on its data.
  scripts/check-built-plist.sh --identity "$identity" --signed "$app" >&2 \
    || { echo "$app is not wholly Topo Test, so nothing was installed or deleted" >&2; exit 2; }
fi
if [ "$fresh" = 1 ]; then
  # Whether the phone has the app is asked, not inferred from an error's words: a delete that
  # failed would leave the container, and a warm run would read as a first one.
  listed="$(mktemp "${TMPDIR:-/tmp}/perf-run-apps.XXXXXX")"
  if ! xcrun devicectl device info apps --device "$device" --bundle-id "$bundle" --json-output "$listed" >/dev/null 2>&1; then
    rm -f "$listed"
    echo "--fresh: the phone did not say whether $bundle is installed, so nothing was deleted" >&2; exit 1
  fi
  # 10: installed; 11: confirmed absent, a list of apps naming no Topo, every one naming its bundle;
  # anything else (an empty file, JSON that is not that shape, an app with no bundle id) is no answer.
  set +e
  python3 -c '
import json, sys
try:
    apps = json.load(open(sys.argv[1]))["result"]["apps"]
    assert isinstance(apps, list)
    assert all(isinstance(a, dict) and isinstance(a.get("bundleIdentifier"), str) and a["bundleIdentifier"] for a in apps)
except Exception:
    sys.exit(12)
sys.exit(10 if any(a.get("bundleIdentifier") == sys.argv[2] for a in apps) else 11)' "$listed" "$bundle"
  answer=$?
  set -e
  rm -f "$listed"
  case "$answer" in
    10)
      echo "==> deleting $bundle from the phone"
      xcrun devicectl device uninstall app --device "$device" "$bundle" --quiet \
        || { echo "--fresh: the delete failed, so this would not be a first run" >&2; exit 1; } ;;
    11) echo "==> $bundle is not on the phone; nothing to delete" ;;
    *) echo "--fresh: the phone's answer did not say whether $bundle is installed, so nothing was deleted" >&2; exit 1 ;;
  esac
fi
if [ -n "$app" ]; then
  echo "==> installing $app"
  xcrun devicectl device install app --device "$device" "$app" --quiet
fi

# The marks file is started empty by the app at launch, but a copy can reach the phone before
# the new process does and bring back the last run's file, finished: a file is this run's only
# when its first mark is no older than this launch (less a few seconds for the clocks).
launching="$(python3 -c 'import time; print(int(time.time() * 1000) - 5000)')"
environment="$(python3 -c 'import json,sys; print(json.dumps({"TOPO_PERF_SEND": sys.argv[1], "TOPO_PERF_GAP": sys.argv[2], "TOPO_PERF_SPOKEN": sys.argv[3], "TOPO_PERF_SETUP": sys.argv[4]}))' "$send" "$gap" "$spoken" "$fresh")"
echo "==> launching"
if ! launched="$(xcrun devicectl device process launch --device "$device" --terminate-existing \
     --environment-variables "$environment" "$bundle" 2>&1)"; then
  case "$launched" in
    *Locked*) echo "the phone is locked: unlock it and run this again" >&2; exit 3 ;;
    *) echo "$launched" >&2; exit 1 ;;
  esac
fi

# A copy from a phone that has gone to sleep never returns by itself, so each is bounded.
pulled="$(mktemp -d -t topo-perf)"
trap 'rm -rf "$pulled"' EXIT
deadline=$(( $(date +%s) + timeout ))
while :; do
  if xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
       --domain-identifier "$bundle" --source tmp/topo-perf.log --destination "$pulled/marks.txt" \
       --timeout 30 --quiet 2>/dev/null; then
    first="$(sed -n '1s/^mark t=\([0-9]*\) .*/\1/p' "$pulled/marks.txt")"
    if [ "${first:-0}" -ge "$launching" ]; then
      cp "$pulled/marks.txt" "$out"
      if grep -q "perf.run.done" "$out"; then break; fi
    fi
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "the run did not finish in ${timeout}s; what it marked is in $out" >&2
    exit 1
  fi
  sleep 5
done
# The app's own count of the questions that got a reply: a run that lost one is not a run to
# read numbers off without knowing it.
answered="$(sed -n 's/.*perf\.run\.done answered=\([0-9]*\)\/.*/\1/p' "$out" | tail -1)"
echo "==> ${answered:-0} of $asked questions answered, marks in $out"
[ "${answered:-0}" = "$asked" ] || exit 4
