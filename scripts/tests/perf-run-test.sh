#!/bin/bash
# scripts/perf-run.sh refuses what it could never count, before it reaches a phone.
set -uo pipefail
cd "$(dirname "$0")/../.."
fail=0
expect() { # <status> <args...>
  local want="$1"; shift
  env -u TOPO_PERF_DEVICE scripts/perf-run.sh "$@" >/dev/null 2>&1
  local got=$?
  [ "$got" = "$want" ] || { echo "FAIL: perf-run.sh $* exited $got, wanted $want"; fail=1; }
}
expect 2 --device none
expect 2 --device none '' 'hello'
expect 2 --device none '   '
expect 2 'hello'
# A --fresh that cannot put Topo back reaches no phone: xcrun is a stand-in that records every
# call, and none may be made.
record="$(mktemp -d "${TMPDIR:-/tmp}/perf-run-record.XXXXXX")"
printf '#!/bin/bash\necho "$*" >> "%s/calls"\n' "$record" > "$record/xcrun"
chmod +x "$record/xcrun"
mkdir -p "$record/Other.app"
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.other</string></dict></plist>' > "$record/Other.app/Info.plist"
for app in /nonexistent/Topo.app "$record" "$record/Other.app"; do
  PATH="$record:$PATH" expect 2 --device none --fresh --app "$app" 'hello'
done
PATH="$record:$PATH" expect 2 --device none --fresh 'hello'
[ ! -s "$record/calls" ] || { echo "FAIL: a refused --fresh reached the phone: $(cat "$record/calls")"; fail=1; }

# With a Topo bundle, what --fresh does turns on the phone's answer. The stand-in answers the
# installed-apps query from FAKE_APPS (a file's contents, or a failure for "fail"), fails the
# delete when FAKE_UNINSTALL=fail, and refuses every launch, so a run ends there.
if command -v plutil >/dev/null; then
  mkdir -p "$record/Topo.app"
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>zone.hexagon.topo.test</string></dict></plist>' > "$record/Topo.app/Info.plist"
  cat > "$record/xcrun" <<FAKE
#!/bin/bash
echo "\$*" >> "$record/calls"
case "\$*" in
  *"info apps"*)
    [ "\$FAKE_APPS" = fail ] && exit 1
    while [ \$# -gt 0 ]; do [ "\$1" = --json-output ] && out="\$2"; shift; done
    cat "\$FAKE_APPS" > "\$out" ;;
  *uninstall*) [ "\$FAKE_UNINSTALL" = fail ] && exit 1 ;;
  *"process launch"*) echo refused >&2; exit 1 ;;
esac
exit 0
FAKE
  chmod +x "$record/xcrun"
  printf '{"result":{"apps":[{"bundleIdentifier":"zone.hexagon.topo"},{"bundleIdentifier":"zone.hexagon.topo.test"}]}}' > "$record/installed.json"
  printf '{"result":{"apps":[{"bundleIdentifier":"zone.hexagon.topo"}]}}' > "$record/absent.json"
  printf '{}' > "$record/shapeless.json"
  : > "$record/empty.json"
  printf '{"result":{"apps":[{}]}}' > "$record/nameless.json"
  printf '{"result":{"apps":[{"bundleIdentifier":null}]}}' > "$record/null-id.json"
  # The script from a tree whose product check answers as told (what it refuses is its own
  # tests' to say: check-built-plist-test.sh, check-identity-test.sh).
  mkdir -p "$record/tree/scripts"
  cp scripts/perf-run.sh scripts/secret-env.sh "$record/tree/scripts/"
  cat > "$record/tree/scripts/check-built-plist.sh" <<FAKE
#!/bin/bash
echo "\$*" >> "$record/checked"
[ "\$FAKE_CHECK" != refuses ]
FAKE
  chmod +x "$record/tree/scripts/check-built-plist.sh"
  fresh() { # <want status> <apps> <uninstall> <calls that must appear, |-separated> <calls that must not>
    : > "$record/calls"
    FAKE_APPS="$2" FAKE_UNINSTALL="$3" PATH="$record:$PATH" env -u TOPO_PERF_DEVICE \
      "$record/tree/scripts/perf-run.sh" --device fake --fresh --app "$record/Topo.app" --timeout 5 'hello' >/dev/null 2>&1
    local got=$?
    [ "$got" = "$1" ] || { echo "FAIL: --fresh with $2/$3 exited $got, wanted $1"; fail=1; }
    local IFS='|'
    for call in $4; do grep -q "$call" "$record/calls" || { echo "FAIL: --fresh with $2/$3 made no '$call' call"; fail=1; }; done
    for call in $5; do ! grep -q "$call" "$record/calls" || { echo "FAIL: --fresh with $2/$3 made a '$call' call"; fail=1; }; done
  }
  fresh 1 "$record/installed.json" ok "uninstall|device install app" ""
  # The delete comes before the install, or it would take away the build just installed.
  [ "$(grep -n -m1 uninstall "$record/calls" | cut -d: -f1)" -lt "$(grep -n -m1 'device install app' "$record/calls" | cut -d: -f1)" ] \
    || { echo "FAIL: --fresh installed before it deleted"; fail=1; }
  grep uninstall "$record/calls" | grep -qE 'zone\.hexagon\.topo( |$)' && { echo "FAIL: --fresh deleted the public Topo"; fail=1; }
  # A bundle with Topo Test's ID that the product check refuses (the released app's groups in it, or
  # signed for Production) is neither installed nor deleted for, fresh or not.
  grep -qxF -- "--identity Distribution/TopoTest.xcconfig --signed $record/Topo.app" "$record/checked" 2>/dev/null \
    || { echo "FAIL: --app was not checked as a signed Topo Test"; fail=1; }
  : > "$record/calls"
  for flag in "" --fresh; do
    FAKE_CHECK=refuses FAKE_APPS="$record/installed.json" PATH="$record:$PATH" env -u TOPO_PERF_DEVICE \
      "$record/tree/scripts/perf-run.sh" --device fake $flag --app "$record/Topo.app" --timeout 5 'hello' >/dev/null 2>&1
    got=$?
    [ "$got" = 2 ] || { echo "FAIL: an --app the product check refuses${flag:+, $flag,} exited $got, wanted 2"; fail=1; }
  done
  # And the real check is what refuses it in this tree: a bundle that is only a plist is none.
  PATH="$record:$PATH" expect 2 --device fake --app "$record/Topo.app" 'hello'
  [ ! -s "$record/calls" ] || { echo "FAIL: a product the check refused reached the phone: $(cat "$record/calls")"; fail=1; }
  # The public Topo is refused, fresh or not, before the phone is asked anything.
  mkdir -p "$record/Public.app"
  sed 's/zone\.hexagon\.topo\.test/zone.hexagon.topo/' "$record/Topo.app/Info.plist" > "$record/Public.app/Info.plist"
  : > "$record/calls"
  PATH="$record:$PATH" expect 2 --device fake --app "$record/Public.app" 'hello'
  PATH="$record:$PATH" expect 2 --device fake --fresh --app "$record/Public.app" 'hello'
  [ ! -s "$record/calls" ] || { echo "FAIL: the public Topo reached the phone: $(cat "$record/calls")"; fail=1; }
  fresh 1 "$record/installed.json" fail "uninstall" "device install app"
  fresh 1 "$record/absent.json" ok "device install app" "uninstall"
  for answer in "$record/shapeless.json" "$record/empty.json" "$record/nameless.json" "$record/null-id.json" fail; do
    fresh 1 "$answer" ok "info apps" "uninstall|device install app"
  done
else
  echo "perf-run-test: no plutil, so the --fresh cases with a Topo bundle were not run"
fi
rm -rf "$record"

# A copy that brings back the last run's finished file is not taken for this run's: the script
# waits for a file whose first mark is this launch's. xcrun is a stand-in that serves a stale
# file on the first copy and this run's on the second.
fake="$(mktemp -d -t perf-run-test)"
trap 'rm -rf "$fake"' EXIT
cat > "$fake/xcrun" <<'FAKE'
#!/bin/bash
case "$*" in
  *"copy from"*)
    while [ $# -gt 0 ]; do [ "$1" = --destination ] && to="$2"; shift; done
    n=$(( $(cat "$FAKE_DIR/copies" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE_DIR/copies"
    if [ "$n" = 1 ]; then
      printf 'mark t=1000 app.init.begin\nmark t=2000 perf.run.done answered=1/1\n' > "$to"
    else
      now=$(python3 -c 'import time; print(int(time.time() * 1000))')
      printf 'mark t=%s app.init.begin\nmark t=%s perf.run.done answered=0/1\n' "$now" "$now" > "$to"
    fi ;;
esac
FAKE
chmod +x "$fake/xcrun"
FAKE_DIR="$fake" PATH="$fake:$PATH" scripts/perf-run.sh --device fake --timeout 60 --out "$fake/marks.txt" 'hello' >/dev/null 2>&1
got=$?
[ "$got" = 4 ] || { echo "FAIL: a stale marks file was taken for this run's (exit $got, wanted 4)"; fail=1; }
[ "$(cat "$fake/copies" 2>/dev/null)" = 2 ] || { echo "FAIL: the stale file ended the wait"; fail=1; }

# The Release build runs with no exported variable whose name says it holds a secret in its
# environment, which xcodebuild writes into the build description: the stand-in notes one and
# fails, which ends the run there.
cat > "$fake/xcodebuild" <<'FAKE'
#!/bin/bash
if env | grep -v '^MARKER=' | grep -qF "$MARKER"; then echo secret > "$FAKE_DIR/build"; else echo clean > "$FAKE_DIR/build"; fi
echo "$*" > "$FAKE_DIR/build-arguments"
exit 1
FAKE
chmod +x "$fake/xcodebuild"
# App Store Connect is a curl that answers with every App ID there, or with nothing.
cat > "$fake/curl" <<'FAKE'
#!/bin/bash
cat > /dev/null
[ -z "$NO_IDS" ] || exit 22
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
python3 - "$out" <<'PY'
import json, sys
kinds = ["APP_GROUPS", "ICLOUD", "PUSH_NOTIFICATIONS", "HOMEKIT"]
ids = ["zone.hexagon.topo.test" + s for s in ("", ".widgets", ".share", ".broadcast", ".notice", ".assets", ".watch", ".watch.widgets")]
links = [{"type": "bundleIdCapabilities", "id": k} for k in kinds]
json.dump({"data": [{"attributes": {"identifier": i}, "relationships": {"bundleIdCapabilities": {"data": links}}} for i in ids],
           "included": [{"type": "bundleIdCapabilities", "id": k, "attributes": {"capabilityType": k}} for k in kinds]}, open(sys.argv[1], "w"))
PY
FAKE
chmod +x "$fake/curl"
export ASC_KEY_ID=KEYID12345 ASC_ISSUER_ID=an-issuer
ASC_PRIVATE_KEY="$(openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt)"; export ASC_PRIVATE_KEY
# With the App IDs not known to be there nothing is built, since the build could register one.
NO_IDS=1 MARKER=none FAKE_DIR="$fake" PATH="$fake:$PATH" scripts/perf-run.sh --device fake --build --out "$fake/build-marks.txt" 'hello' > "$fake/no-ids.txt" 2>&1
grep -q "did not answer which App IDs" "$fake/no-ids.txt" || { echo "FAIL: a build whose App IDs could not be read does not say so"; fail=1; }
[ ! -e "$fake/build" ] || { echo "FAIL: xcodebuild ran though the App IDs could not be read"; fail=1; }
MARKER="fake-secret-$$" CLAUDE_SETUP_TOKEN="fake-secret-$$" GH_TOKEN="fake-secret-$$" FAKE_DIR="$fake" PATH="$fake:$PATH" \
  scripts/perf-run.sh --device fake --build --out "$fake/build-marks.txt" 'hello' >/dev/null 2>&1
[ "$(cat "$fake/build" 2>/dev/null)" = clean ] || { echo "FAIL: the build ran with a secret in its environment ($(cat "$fake/build" 2>/dev/null || echo "it did not run"))"; fail=1; }
grep -q -- '-xcconfig Distribution/TopoTest.xcconfig' "$fake/build-arguments" 2>/dev/null || { echo "FAIL: the build was not given Topo Test's settings"; fail=1; }

[ "$fail" = 0 ] && echo "perf-run-test: ok"
exit "$fail"
