#!/usr/bin/env bash
# Holds scripts/fetch-yq.sh without the network: a copy of it whose pins are rewritten to a payload
# this test makes, a fake curl serving that payload (or other bytes, or nothing) and a fake uname.
# A fetch admits the file only when its size and sha256 are the pin's, keeps a matching file
# without downloading again, fetches again over one that does not match, leaves nothing behind and
# prints nothing when the download fails or does not match, takes the asset for the platform it
# runs on and refuses one with no pin. And the version it fetches is the one
# scripts/ci-select-suites.sh accepts.
#
#   scripts/tests/fetch-yq-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
work="$(mktemp -d -t fetch-yq-test)"
trap 'rm -rf "$work"' EXIT

digest() { shasum -a 256 "$1" | cut -d' ' -f1; }
printf '#!/bin/sh\necho "yq (fake) version v0"\n' > "$work/payload"
size="$(wc -c < "$work/payload" | tr -d ' ')"
sha="$(digest "$work/payload")"
printf 'not the payload\n' > "$work/other"
sed 's/v0/v1/' "$work/payload" > "$work/same-size"   # the payload's size, other bytes: only the digest tells
[ "$(wc -c < "$work/same-size" | tr -d ' ')" = "$size" ] && [ "$(digest "$work/same-size")" != "$sha" ] || fail "the same-size double is not"

mkdir -p "$work/scripts" "$work/bin"
sed -E "s/size=[0-9]+ sha=[0-9a-f]{64}/size=$size sha=$sha/" "$here/../fetch-yq.sh" > "$work/scripts/fetch-yq.sh"
chmod +x "$work/scripts/fetch-yq.sh"
is "every pin in the copy is the test's payload's" "$(grep -c "size=$size sha=$sha" "$work/scripts/fetch-yq.sh")" 3

# curl serves SERVE (a file) to -o, or fails when SERVE is empty; each call is logged with its URL.
cat > "$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
out="" url=""
while [ "$#" -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
echo "curl $url" >> "$CALLS"
[ -n "${SERVE-}" ] || exit 22
cp "$SERVE" "$out"
FAKE
cat > "$work/bin/uname" <<'FAKE'
#!/bin/sh
case "$1" in -s) echo "${FAKE_OS:-Darwin}" ;; -m) echo "${FAKE_ARCH:-arm64}" ;; esac
FAKE
chmod +x "$work/bin/curl" "$work/bin/uname"

# fetch <dir> — runs the copy; output in $out, exit in $status.
fetch() {
  export CALLS="$work/calls"
  : > "$CALLS"
  out="$(PATH="$work/bin:$PATH" "$work/scripts/fetch-yq.sh" "$1" 2>"$work/err")" && status=0 || status=$?
}
version="$(sed -n 's/^version=//p' "$here/../fetch-yq.sh")"

SERVE="$work/payload" fetch "$work/cache"
is "fresh: exits 0" "$status" 0
is "fresh: prints the binary's path" "$out" "$work/cache/yq-$version-yq_darwin_arm64"
is "fresh: from the pinned release" "$(cat "$CALLS")" "curl https://github.com/mikefarah/yq/releases/download/$version/yq_darwin_arm64"
[ -x "$out" ] && ok "fresh: the binary is executable" || fail "fresh: $out is not executable"
is "fresh: nothing else left in the directory" "$(ls "$work/cache" | tr '\n' ' ')" "yq-$version-yq_darwin_arm64 "

SERVE="" fetch "$work/cache"
is "kept: exits 0 with no download" "$status:$(wc -l < "$CALLS" | tr -d ' ')" "0:0"
is "kept: prints the same path" "$out" "$work/cache/yq-$version-yq_darwin_arm64"

echo tampered >> "$work/cache/yq-$version-yq_darwin_arm64"
SERVE="$work/payload" fetch "$work/cache"
is "a kept file that no longer matches is fetched again" "$status:$(wc -l < "$CALLS" | tr -d ' '):$(digest "$work/cache/yq-$version-yq_darwin_arm64")" "0:1:$sha"

SERVE="$work/other" fetch "$work/mismatch"
is "other bytes: exits 1 and prints nothing" "$status:$out" "1:"
is "other bytes: nothing admitted or left behind" "$(ls -A "$work/mismatch" | tr '\n' ' ')" ""
grep -q 'the pin says' "$work/err" && ok "other bytes: says what it got against the pin" || fail "other bytes: $(cat "$work/err")"

SERVE="$work/same-size" fetch "$work/same-size-dir"
is "other bytes of the pin's size: exits 1 and prints nothing" "$status:$out" "1:"
is "other bytes of the pin's size: nothing admitted or left behind" "$(ls -A "$work/same-size-dir" 2>/dev/null | tr '\n' ' ')" ""
cp "$work/same-size" "$work/cache/yq-$version-yq_darwin_arm64"
SERVE="$work/payload" fetch "$work/cache"
is "a kept file of the pin's size with other bytes is fetched again" "$status:$(wc -l < "$CALLS" | tr -d ' '):$(digest "$work/cache/yq-$version-yq_darwin_arm64")" "0:1:$sha"

SERVE="" fetch "$work/offline"
is "a download that fails: exits 1 and prints nothing" "$status:$out" "1:"
is "a download that fails: nothing left behind" "$(ls -A "$work/offline" | tr '\n' ' ')" ""

FAKE_OS=Linux FAKE_ARCH=aarch64 SERVE="$work/payload" fetch "$work/linux"
is "Linux arm64, the runners' VM: its own asset" "$status:$(cat "$CALLS")" "0:curl https://github.com/mikefarah/yq/releases/download/$version/yq_linux_arm64"
FAKE_OS=Linux FAKE_ARCH=x86_64 SERVE="$work/payload" fetch "$work/linux64"
is "Linux x86_64: its own asset" "$status:$(cat "$CALLS")" "0:curl https://github.com/mikefarah/yq/releases/download/$version/yq_linux_amd64"
FAKE_OS=Linux FAKE_ARCH=riscv64 SERVE="$work/payload" fetch "$work/riscv"
is "a platform with no pin: exits 1, prints nothing, downloads nothing" "$status:$out:$(wc -l < "$CALLS" | tr -d ' ')" "1::0"

is "the selector accepts the version fetched" "$(sed -n 's/^yq_pin=\([^ ]*\).*/\1/p' "$here/../ci-select-suites.sh")" "$version"

if [ "$failures" -ne 0 ]; then echo "$failures failure(s)"; exit 1; fi
echo "all passed"
