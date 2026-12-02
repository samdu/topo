#!/usr/bin/env bash
# scripts/hub-release.sh up to its first build step, in scratch repositories: a notarised release
# is refused from a tree with uncommitted changes and from a commit on no remote branch, before
# anything is read from the vault or built; a build number that is no number, a URL with no
# closing slash and an argument it does not know are refused; and scripts/ed-public.swift gives
# the public half of a seed (RFC 8032's first test vector) and refuses what is no seed. What the
# script builds, signs, notarises and writes is proved by a release (docs/hub.md, *Updates*).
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

seed="$(printf '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60' | xxd -r -p | base64)"
want="$(printf 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a' | xxd -r -p | base64)"
is "ed-public gives the seed's public half" "$(printf '%s\n' "$seed" | "$here/../ed-public.swift" 2>/dev/null)" "$want"
printf 'not a key' | "$here/../ed-public.swift" >/dev/null 2>&1 && fail "ed-public took what is no seed" || ok "ed-public refuses what is no seed"

[ "$failures" -eq 0 ] && echo "hub-release-test: all passed" || { echo "hub-release-test: $failures failed"; exit 1; }
