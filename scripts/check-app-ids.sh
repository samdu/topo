#!/usr/bin/env bash
# Whether every App ID an identity's phone app is signed for is registered, with its capabilities.
# Read only: it changes nothing and registers nothing.
#
#   scripts/check-app-ids.sh [--identity <xcconfig>]     # Distribution/TopoTest.xcconfig unless named
#
# Identifiers, capabilities and groups in the Apple Developer account are Sam's alone to make
# (docs/install.md, *Topo Test*). `xcodebuild -allowProvisioningUpdates`, which signing needs for its
# profiles, registers a missing App ID and adds a missing capability by itself, so a script that
# signs another identity than the released one runs this first and stops on anything but a whole
# answer: an ID absent, a capability absent, no key, or an answer that could not be read.
#
# App Store Connect's API says which capabilities an App ID has and not which group or container
# each was given, so that is not checked here; what the product was signed with is
# (scripts/check-identity.py).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

identity=Distribution/TopoTest.xcconfig
case "${1-}" in
  "") ;;
  --identity) identity="${2:?usage: check-app-ids.sh [--identity <xcconfig>]}" ;;
  *) echo "usage: scripts/check-app-ids.sh [--identity <xcconfig>]" >&2; exit 2 ;;
esac
id="$(sed -nE 's/^TOPO_ID[[:space:]]*=[[:space:]]*([^[:space:]]+).*/\1/p' "$identity")"
[ -n "$id" ] || { echo "$identity names no TOPO_ID" >&2; exit 1; }

source scripts/asc-key.sh
[ -n "$key_id" ] && [ -n "$issuer" ] && [ -n "$private_key" ] \
  || { echo "no App Store Connect API key to read the App IDs with, so nothing says $id's are registered (docs/testflight.md has the key)" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
( umask 077; printf '%s' "$private_key" | scripts/asc-pem.sh > "$work/key.p8" ) \
  || { echo "the App Store Connect API key is not a .p8 in any shape scripts/asc-pem.sh reads" >&2; exit 1; }

# The request's token, good for five minutes: ES256 over header and claims, openssl's DER signature
# as the two 32-byte numbers a JWT carries. It is handed to curl on stdin, never as an argument.
token="$(KEY_ID="$key_id" ISSUER="$issuer" python3 - "$work/key.p8" <<'PY'
import base64, json, os, subprocess, sys, time

def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")

now = int(time.time())
head = b64(json.dumps({"alg": "ES256", "kid": os.environ["KEY_ID"], "typ": "JWT"}).encode())
claims = b64(json.dumps({"iss": os.environ["ISSUER"], "iat": now, "exp": now + 300, "aud": "appstoreconnect-v1"}).encode())
signing = head + b"." + claims
der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", sys.argv[1]], input=signing, capture_output=True, check=True).stdout
numbers, at = [], 2
for _ in range(2):
    length = der[at + 1]
    numbers.append(int.from_bytes(der[at + 2:at + 2 + length], "big").to_bytes(32, "big"))
    at += 2 + length
print((signing + b"." + b64(b"".join(numbers))).decode())
PY
)" || { echo "the App Store Connect API key would not sign a request" >&2; exit 1; }

printf 'header = "Authorization: Bearer %s"\n' "$token" \
  | curl -sS -f -m 30 -K - -o "$work/answer.json" \
      "https://api.appstoreconnect.apple.com/v1/bundleIds?filter%5Bidentifier%5D=$id&include=bundleIdCapabilities&limit=200&limit%5BbundleIdCapabilities%5D=50" \
  || { echo "App Store Connect did not answer which App IDs are registered, so nothing says $id's are" >&2; exit 1; }

python3 - "$work/answer.json" "$id" <<'PY'
import json, sys

path, topo = sys.argv[1:]
GROUPS, CLOUD, PUSH, HOME = "APP_GROUPS", "ICLOUD", "PUSH_NOTIFICATIONS", "HOMEKIT"
needs = {"": {GROUPS, CLOUD, PUSH, HOME}, ".widgets": {GROUPS}, ".share": {GROUPS}, ".broadcast": {GROUPS},
         ".assets": {GROUPS}, ".notice": set(), ".watch": {GROUPS, CLOUD, PUSH}, ".watch.widgets": {GROUPS}}
try:
    answer = json.load(open(path))
    if answer.get("links", {}).get("next"):
        raise ValueError("more than one page")
    kinds = {i["id"]: i["attributes"]["capabilityType"] for i in answer.get("included", []) if i["type"] == "bundleIdCapabilities"}
    have = {}
    for one in answer["data"]:
        linked = one["relationships"]["bundleIdCapabilities"]["data"]
        have[one["attributes"]["identifier"]] = {kinds[c["id"]] for c in linked}
except Exception as error:
    sys.exit(f"App Store Connect's answer about {topo}'s App IDs does not read ({type(error).__name__}), so nothing says they are registered")
wrong = []
for suffix, wanted in needs.items():
    if topo + suffix not in have:
        wrong.append(f"{topo + suffix} is not registered")
    elif wanted - have[topo + suffix]:
        wrong.append(f"{topo + suffix} is without {', '.join(sorted(wanted - have[topo + suffix]))}")
if wrong:
    sys.exit("Sam registers these at developer.apple.com (docs/install.md, Topo Test); no script does:\n  " + "\n  ".join(wrong))
print(f"every App ID of {topo}'s phone app is registered, with its capabilities")
PY
