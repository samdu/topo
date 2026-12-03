#!/usr/bin/env bash
# scripts/hub-release.sh up to its first build step, in scratch repositories: a notarised release
# is refused from a tree with uncommitted changes or an untracked file, from a commit on no remote
# branch, for a URL that is not https, and at a build number not after the newest the published
# feed names or with a feed that cannot be read (missing, an error, no XML, no build), before anything is read from the vault or built; a build number that is no number, a URL with no
# closing slash and an argument it does not know are refused; and scripts/ed-public.swift gives
# the public half of a seed (RFC 8032's first test vector) and refuses what is no seed. What the
# script builds, signs, notarises and writes is proved by a release (docs/hub.md, *Updates*).
# scripts/hub-release-publish.sh is run whole over a release and a publish of the test's.
#
#   scripts/tests/hub-release-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# op, security and xcodebuild that say they were reached, which no refusal may do.
mkdir -p "$work/bin"
for tool in op security xcodebuild; do
  printf '#!/bin/sh\necho "%s $*" >> "%s"\nexit 1\n' "$tool" "$work/calls" > "$work/bin/$tool"
  chmod +x "$work/bin/$tool"
done
run() { ( cd "$1" && shift && PATH="$work/bin:$PATH" "$@" 2>&1 ); }

repo "$here/../hub-release.sh" "$work/dirty"
echo changed >> "$work/dirty/scripts/hub-release.sh"
out="$(run "$work/dirty" scripts/hub-release.sh)"; code=$?
is "a dirty tree is refused" "$code" 1
case "$out" in *"uncommitted changes"*) ok "and says so" ;; *) fail "a dirty tree: said '$out'" ;; esac

repo "$here/../hub-release.sh" "$work/untracked"
mkdir -p "$work/untracked/Packages" && echo 'let x = 1' > "$work/untracked/Packages/New.swift"
out="$(run "$work/untracked" scripts/hub-release.sh)"; code=$?
is "an untracked file is refused" "$code" 1
case "$out" in *"untracked files"*) ok "and says so" ;; *) fail "an untracked file: said '$out'" ;; esac

# A pushed commit, and a feed answered by a curl of the test's: $work/feed's words and status.
repo "$here/../hub-release.sh" "$work/pushed"
git -C "$work/pushed" update-ref refs/remotes/origin/scratch HEAD
printf '#!/bin/sh\ncat "%s"\n' "$work/feed" > "$work/bin/curl"
chmod +x "$work/bin/curl"
out="$(run "$work/pushed" env URL=http://example.com/hub/ scripts/hub-release.sh)"; code=$?
is "a release with a feed in the clear is refused" "$code" 2
feed() { printf '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>%s</channel></rss>\n%s' "$1" "$2" > "$work/feed"; }
feed '<item><sparkle:version>500</sparkle:version></item><item><sparkle:version>90</sparkle:version></item>' 200
out="$(run "$work/pushed" env BUILD=500 scripts/hub-release.sh)"; code=$?
is "a build not after the newest published is refused" "$code" 1
case "$out" in *"not after 500"*) ok "and names it" ;; *) fail "a published build: said '$out'" ;; esac
# The newest named by an enclosure's attribute, quoted and spaced as XML allows.
feed "<item><sparkle:version>500</sparkle:version></item><item><enclosure sparkle:version = '600'/></item>" 200
out="$(run "$work/pushed" env BUILD=501 scripts/hub-release.sh)"; code=$?
is "a build not after an enclosure's version is refused" "$code" 1
case "$out" in *"not after 600"*) ok "and names it" ;; *) fail "an enclosure's version: said '$out'" ;; esac
printf 'oops\n502' > "$work/feed"
out="$(run "$work/pushed" env BUILD=501 scripts/hub-release.sh)"; code=$?
is "a feed that answers an error is refused" "$code" 1
printf 'none\n404' > "$work/feed"
out="$(run "$work/pushed" env BUILD=501 scripts/hub-release.sh)"; code=$?
is "a feed that is not there is refused" "$code" 1
printf '<rss><sparkle:version>500</sparkle:version>\n200' > "$work/feed"
out="$(run "$work/pushed" env BUILD=501 scripts/hub-release.sh)"; code=$?
is "a feed that is not XML is refused" "$code" 1
feed '<item><sparkle:version>-7</sparkle:version></item>' 200
out="$(run "$work/pushed" env BUILD=501 scripts/hub-release.sh)"; code=$?
is "a feed with a build that is no number is refused" "$code" 1
feed '<item><sparkle:version>500</sparkle:version></item>' 200
out="$(run "$work/pushed" env FIRST=1 BUILD=1 scripts/hub-release.sh)"; code=$?
is "FIRST=1 over a feed that is there is held to it" "$code" 1
feed '<item><title>none</title></item>' 200
out="$(run "$work/pushed" env BUILD=501 scripts/hub-release.sh)"; code=$?
is "a feed that names no build is refused" "$code" 1
[ ! -e "$work/calls" ] && ok "none of these reached the vault" || fail "a refusal ran: $(cat "$work/calls")"
# A build after the published ones, and FIRST=1 where no feed is, go on to the vault's key.
feed '<item><sparkle:version>500</sparkle:version></item>' 200
out="$(run "$work/pushed" env BUILD=501 scripts/hub-release.sh)"
grep -q '^op read' "$work/calls" 2>/dev/null && ok "a build after the published goes on" || fail "a later build did not go on: '$out'"
rm -f "$work/calls"
printf 'none\n404' > "$work/feed"
out="$(run "$work/pushed" env FIRST=1 BUILD=1 scripts/hub-release.sh)"
grep -q '^op read' "$work/calls" 2>/dev/null && ok "FIRST=1 lets a feed that is not there pass" || fail "a first release: '$out'"
rm -f "$work/calls"

repo "$here/../hub-release.sh" "$work/local"
out="$(run "$work/local" scripts/hub-release.sh)"; code=$?
is "a commit on no remote branch is refused" "$code" 1
case "$out" in *"on no remote branch"*) ok "and says so" ;; *) fail "an unpushed commit: said '$out'" ;; esac

out="$(run "$work/local" env NOTARISE=0 BUILD=x1 scripts/hub-release.sh)"; code=$?
is "a build number that is no number is refused" "$code" 2
out="$(run "$work/local" env NOTARISE=0 BUILD=7 URL=http://127.0.0.1:1 scripts/hub-release.sh)"; code=$?
is "a URL with no closing slash is refused" "$code" 2
out="$(run "$work/local" scripts/hub-release.sh --publish)"; code=$?
is "an unknown argument is refused" "$code" 2
[ ! -e "$work/calls" ] && ok "no refusal reached the vault, the keychain or a build" || fail "a refusal ran: $(cat "$work/calls")"

# scripts/hub-release-publish.sh, over a release script and a publish script of the test's: the
# vault's token is read out of ~/.bash_profile.local alone, the Connect variables are dropped, the
# shim's op comes first, and nothing is published when the release was not cut.
wrap="$work/wrap"
mkdir -p "$wrap/scripts" "$wrap/home/.local/shims"
cp "$here/../hub-release-publish.sh" "$wrap/scripts/"
printf '#!/bin/sh\necho "token=${OP_SERVICE_ACCOUNT_TOKEN-} connect=${OP_CONNECT_TOKEN-}${OP_CONNECT_HOST-} other=${OTHER_SECRET-} op=$(command -v op)" > "%s/saw"\nexit "${RELEASE_EXIT:-0}"\n' "$wrap" > "$wrap/scripts/hub-release.sh"
printf '#!/bin/sh\necho "published $1" > "%s/published"\n' "$wrap" > "$wrap/publish.sh"
printf '#!/bin/sh\n' > "$wrap/home/.local/shims/op"
chmod +x "$wrap/scripts/hub-release.sh" "$wrap/home/.local/shims/op"
printf 'export OP_SERVICE_ACCOUNT_TOKEN=vault-token\nexport OTHER_SECRET=other\n' > "$wrap/home/.bash_profile.local"
bare() { env -i HOME="$wrap/home" PATH=/usr/bin:/bin HUB_PUBLISH="$wrap/publish.sh" "$@"; }
bare OP_CONNECT_TOKEN=c OP_CONNECT_HOST=h "$wrap/scripts/hub-release-publish.sh" >/dev/null 2>&1; code=$?
is "a release with launchd's environment is cut and published" "$code" 0
is "with the vault's token alone, no Connect, and the shim's op" "$(cat "$wrap/saw" 2>/dev/null)" "token=vault-token connect= other= op=$wrap/home/.local/shims/op"
is "and the folder it wrote is what is published" "$(cat "$wrap/published" 2>/dev/null)" "published $wrap/build/hub/release"
rm -f "$wrap/published"
bare RELEASE_EXIT=1 "$wrap/scripts/hub-release-publish.sh" >/dev/null 2>&1; code=$?
is "a release that was not cut fails" "$code" 1
[ ! -e "$wrap/published" ] && ok "and publishes nothing" || fail "a failed release was published"
rm -f "$wrap/saw"; : > "$wrap/home/.bash_profile.local"
out="$(bare "$wrap/scripts/hub-release-publish.sh" 2>&1)"; code=$?
is "no token to read is refused" "$code" 1
[ ! -e "$wrap/saw" ] && ok "before the release is begun" || fail "a release began with no token"
out="$(env -i HOME="$wrap/home" PATH=/usr/bin:/bin OP_SERVICE_ACCOUNT_TOKEN=t HUB_PUBLISH="$wrap/none.sh" "$wrap/scripts/hub-release-publish.sh" 2>&1)"; code=$?
is "no publish script is refused" "$code" 1
[ ! -e "$wrap/saw" ] && ok "before the release is begun" || fail "a release began with nothing to publish it"

seed="$(printf '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60' | xxd -r -p | base64)"
want="$(printf 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a' | xxd -r -p | base64)"
is "ed-public gives the seed's public half" "$(printf '%s\n' "$seed" | "$here/../ed-public.swift" 2>/dev/null)" "$want"
printf 'not a key' | "$here/../ed-public.swift" >/dev/null 2>&1 && fail "ed-public took what is no seed" || ok "ed-public refuses what is no seed"

[ "$failures" -eq 0 ] && echo "hub-release-test: all passed" || { echo "hub-release-test: $failures failed"; exit 1; }
