#!/usr/bin/env bash
# scripts/check-app-ids.sh with App Store Connect stood in for by a curl that serves a file: whole,
# it passes; an App ID absent, a capability absent, an answer that does not read or has another
# page, a request that fails and no key each refuse. The request is a read, and the token is on
# curl's standard input and never among its arguments.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
mkdir "$work/bin"
cat > "$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$WORK/calls"
cat > "$WORK/stdin"
[ -n "${ANSWER:-}" ] || exit 22
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
cp "$ANSWER" "$out"
FAKE
# Neither the keychain nor 1Password has a key here.
printf '#!/bin/sh\nexit 1\n' > "$work/bin/security"
chmod +x "$work/bin/curl" "$work/bin/security"
export WORK="$work" HOME="$work"
unset OP_SERVICE_ACCOUNT_TOKEN ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY
key="$(openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt)"

answer() { # answer <file> <python that changes `ids`, {suffix: capabilities}, or `said`>
  python3 - "$work/$1" "${2:-}" <<'PY'
import json, sys
G, C, P, H = "APP_GROUPS", "ICLOUD", "PUSH_NOTIFICATIONS", "HOMEKIT"
ids = {"": [G, C, P, H], ".widgets": [G], ".share": [G], ".broadcast": [G], ".assets": [G], ".notice": [], ".watch": [G, C, P], ".watch.widgets": [G]}
said = {"links": {}}
exec(sys.argv[2])
said["data"], said["included"] = [], []
for suffix, kinds in ids.items():
    links = []
    for kind in kinds:
        links.append({"type": "bundleIdCapabilities", "id": f"x{suffix}_{kind}"})
        said["included"].append({"type": "bundleIdCapabilities", "id": f"x{suffix}_{kind}", "attributes": {"capabilityType": kind}})
    said["data"].append({"type": "bundleIds", "attributes": {"identifier": "zone.hexagon.topo.test" + suffix}, "relationships": {"bundleIdCapabilities": {"data": links}}})
json.dump(said, open(sys.argv[1], "w"))
PY
}
check() { # check <answer file, or none>; what it said is in $work/out
  : > "$work/calls"
  ANSWER="${1:+$work/$1}" PATH="$work/bin:$PATH" ASC_KEY_ID=KEYID12345 ASC_ISSUER_ID=an-issuer ASC_PRIVATE_KEY="$key" \
    "$root/scripts/check-app-ids.sh" > "$work/out" 2>&1
}
refused() { # refused <what> <answer file> <what it must name>
  if check "$2"; then fail "$1 passed"; fi
  grep -qF "$3" "$work/out" || fail "the refusal of $1 does not say '$3': $(cat "$work/out")"
}

answer whole
check whole || fail "a whole answer was refused: $(cat "$work/out")"
[ "$(wc -l < "$work/calls")" -eq 1 ] || fail "a check made more than one request: $(cat "$work/calls")"
grep -qE -- '(-X|--request|--data|-d |-F|-T)' "$work/calls" && fail "the request is more than a read: $(cat "$work/calls")"
grep -q 'Authorization' "$work/calls" && fail "the token is among curl's arguments"
printf '%s\n' "$key" | openssl pkey -pubout -out "$work/public.pem" 2>/dev/null
python3 - "$work/stdin" "$work" <<'PY' || fail "the token on curl's input is not an App Store Connect token"
import base64, json, pathlib, re, subprocess, sys
token = re.fullmatch(r'header = "Authorization: Bearer (\S+)"\n', open(sys.argv[1]).read())[1]
head, claims, signature = (base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)) for p in token.split("."))
assert json.loads(head) == {"alg": "ES256", "kid": "KEYID12345", "typ": "JWT"}
said = json.loads(claims)
assert said["iss"] == "an-issuer" and said["aud"] == "appstoreconnect-v1" and 0 < said["exp"] - said["iat"] <= 1200
assert len(signature) == 64
# It is the key's own over the header and claims, put back in the DER openssl reads.
def integer(raw):
    raw = raw.lstrip(b"\0") or b"\0"
    raw = b"\0" + raw if raw[0] & 0x80 else raw
    return bytes([2, len(raw)]) + raw
numbers = integer(signature[:32]) + integer(signature[32:])
work = pathlib.Path(sys.argv[2])
(work / "signature.der").write_bytes(bytes([0x30, len(numbers)]) + numbers)
subprocess.run(["openssl", "dgst", "-sha256", "-verify", work / "public.pem", "-signature", work / "signature.der"],
               input=token.rsplit(".", 1)[0].encode(), capture_output=True, check=True)
PY
for suffix in "" .widgets .share .broadcast .notice .assets .watch .watch.widgets; do
  answer gone "del ids['$suffix']"
  refused "an answer without $suffix" gone "zone.hexagon.topo.test$suffix is not registered"
  [ "$suffix" = .notice ] && continue
  answer bare "ids['$suffix'].remove(G)"
  refused "$suffix with no app groups" bare "zone.hexagon.topo.test$suffix is without APP_GROUPS"
done
for suffix in "" .watch; do
  answer cloud "ids['$suffix'].remove(C)"; refused "${suffix:-the phone} with no iCloud" cloud "topo.test$suffix is without ICLOUD"
  answer push "ids['$suffix'].remove(P)"; refused "${suffix:-the phone} with no push" push "topo.test$suffix is without PUSH_NOTIFICATIONS"
done
answer home "ids[''].remove(H)"; refused "a phone with no HomeKit" home "is without HOMEKIT"
answer paged "said['links']['next'] = 'more'"; refused "an answer in pages" paged "does not read"
echo '{"data":[{}]}' > "$work/shapeless"; refused "an answer of another shape" shapeless "does not read"
echo '<html>' > "$work/html"; refused "an answer that is no JSON" html "does not read"
refused "a request that fails" "" "did not answer"
: > "$work/calls"
PATH="$work/bin:$PATH" "$root/scripts/check-app-ids.sh" > "$work/out" 2>&1 && fail "no key passed"
grep -q "no App Store Connect API key" "$work/out" || fail "no key is not said: $(cat "$work/out")"
[ ! -s "$work/calls" ] || fail "with no key a request was made"

[ "$failures" -eq 0 ] || exit 1
echo "check-app-ids.sh: passes only on a whole answer, and refuses an App ID or a capability absent, an answer that does not read or is in pages, a failed request and no key"
