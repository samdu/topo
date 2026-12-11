#!/usr/bin/env bash
# scripts/hub-release.sh up to its first build step, in scratch repositories: a notarised release
# is refused from a tree with uncommitted changes or an untracked file, from a commit on no remote
# branch, for a URL that is not https, and at a build number not after the newest the published
# feed names or with a feed that cannot be read (missing, an error, no XML, no build), before anything is read from the vault or built; a build number that is no number, a URL with no
# closing slash and an argument it does not know are refused; a notarised release whose generation
# from project.yml changes the committed project is refused before the vault or a build; and scripts/ed-public.swift gives
# the public half of a seed (RFC 8032's first test vector) and refuses what is no seed. What the
# script builds, signs, notarises and writes is proved by a release (docs/hub.md, *Updates*).
# --publish is run in launchd's environment as far as the vault, which the test's op refuses.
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
# xcodegen, which writes a project the commit does not hold when $work/drift exists.
# Its dump names the project FAKE_NAME (Topo unless set).
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "Version: ${FAKE_XCODEGEN_VERSION:-2.46.0}"; exit 0; }\n[ "$1" = dump ] && { echo "{\\"name\\":\\"${FAKE_NAME:-Topo}\\"}"; exit 0; }\necho "xcodegen $*" >> "%s"\n[ ! -e "%s" ] || { mkdir -p Topo.xcodeproj; echo drift >> Topo.xcodeproj/project.pbxproj; }\n' "$work/generated" "$work/drift" > "$work/bin/xcodegen"
chmod +x "$work/bin/xcodegen"
# xcrun's stapler, which validates an image whose words are "stapled" and no other.
printf '#!/bin/sh\n[ "$1 $2" = "stapler validate" ] && grep -qx stapled "$3"\n' > "$work/bin/xcrun"
chmod +x "$work/bin/xcrun"
# A repository holding the script and mac-suite.sh, whose XcodeGen pin the release reads.
release_repo() {
  repo "$here/../hub-release.sh" "$1"
  cp "$here/../mac-suite.sh" "$1/scripts/mac-suite.sh"
  git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@t commit -qm 'mac-suite'
}
run() { ( cd "$1" && shift && PATH="$work/bin:$PATH" "$@" 2>&1 ); }

release_repo "$work/dirty"
echo changed >> "$work/dirty/scripts/hub-release.sh"
out="$(run "$work/dirty" scripts/hub-release.sh)"; code=$?
is "a dirty tree is refused" "$code" 1
case "$out" in *"uncommitted changes"*) ok "and says so" ;; *) fail "a dirty tree: said '$out'" ;; esac

release_repo "$work/untracked"
mkdir -p "$work/untracked/Packages" && echo 'let x = 1' > "$work/untracked/Packages/New.swift"
out="$(run "$work/untracked" scripts/hub-release.sh)"; code=$?
is "an untracked file is refused" "$code" 1
case "$out" in *"untracked files"*) ok "and says so" ;; *) fail "an untracked file: said '$out'" ;; esac

# A pushed commit, and a feed answered by a curl of the test's: $work/feed's words and status.
release_repo "$work/pushed"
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

release_repo "$work/local"
out="$(run "$work/local" scripts/hub-release.sh)"; code=$?
is "a commit on no remote branch is refused" "$code" 1
case "$out" in *"on no remote branch"*) ok "and says so" ;; *) fail "an unpushed commit: said '$out'" ;; esac

out="$(run "$work/local" env NOTARISE=0 BUILD=x1 scripts/hub-release.sh)"; code=$?
is "a build number that is no number is refused" "$code" 2
out="$(run "$work/local" env NOTARISE=0 BUILD=7 URL=http://127.0.0.1:1 scripts/hub-release.sh)"; code=$?
is "a URL with no closing slash is refused" "$code" 2
out="$(run "$work/local" scripts/hub-release.sh --frobnicate)"; code=$?
is "an unknown argument is refused" "$code" 2
# A trial is cut into a folder of its own, never into the release's that --publish serves.
out="$(run "$work/local" env NOTARISE=0 BUILD=7 KEY_FILE="$work/no-key" scripts/hub-release.sh)"
[ -d "$work/local/build/hub/trial" ] && [ ! -e "$work/local/build/hub/release" ] && ok "a trial is cut into build/hub/trial" \
  || fail "a trial's folder: $(ls "$work/local/build/hub" 2>&1) ('$out')"
[ ! -e "$work/calls" ] && ok "no refusal reached the vault, the keychain or a build" || fail "a refusal ran: $(cat "$work/calls")"

# --publish in launchd's environment, over a pushed commit and a published feed: the vault's token
# is read out of ~/.bash_profile.local alone, the Connect variables are dropped, the shim's op is
# the one asked, and nothing is published when the release was not cut (the shim's op fails here).
home="$work/home"
mkdir -p "$home/.local/shims"
printf '#!/bin/sh\necho "token=${OP_SERVICE_ACCOUNT_TOKEN-} connect=${OP_CONNECT_TOKEN-}${OP_CONNECT_HOST-} other=${OTHER_SECRET-}" >> "%s/saw"\nexit 1\n' "$work" > "$home/.local/shims/op"
printf '#!/bin/sh\necho published >> "%s/published"\n' "$work" > "$work/publish.sh"
chmod +x "$home/.local/shims/op"
printf 'export OP_SERVICE_ACCOUNT_TOKEN=vault-token\nexport OTHER_SECRET=other\n' > "$home/.bash_profile.local"
feed '<item><sparkle:version>500</sparkle:version></item>' 200
bare() { ( cd "$work/pushed" && env -i HOME="$home" PATH="$work/bin:/usr/bin:/bin" HUB_PUBLISH="$work/publish.sh" "$@" 2>&1 ); }
out="$(bare OP_CONNECT_TOKEN=c OP_CONNECT_HOST=h BUILD=501 scripts/hub-release.sh --publish)"; code=$?
# The scratch repo has no ed-public.swift, so the key's pipeline fails with its status and not op's;
# what is shown is that the run ends there, at the first read the vault refused.
[ "$code" -ne 0 ] && ok "a release the vault refuses fails" || fail "a release the vault refused passed"
is "at its first read of the vault" "$(wc -l < "$work/saw" 2>/dev/null | tr -d ' ')" 1
is "having asked the shim's op with the vault's token alone and no Connect" "$(head -1 "$work/saw" 2>/dev/null)" "token=vault-token connect= other="
[ ! -e "$work/calls" ] && ok "and no other op" || fail "another op was asked: $(cat "$work/calls")"
[ ! -e "$work/published" ] && ok "and nothing is published" || fail "a release that was not cut was published"
rm -f "$work/saw"; : > "$home/.bash_profile.local"
out="$(bare BUILD=501 scripts/hub-release.sh --publish)"; code=$?
is "--publish with no token to read is refused" "$code" 1
out="$(bare OP_SERVICE_ACCOUNT_TOKEN=t HUB_PUBLISH="$work/none.sh" BUILD=501 scripts/hub-release.sh --publish)"; code=$?
is "--publish with no publish script is refused" "$code" 1
out="$(bare OP_SERVICE_ACCOUNT_TOKEN=t NOTARISE=0 BUILD=501 scripts/hub-release.sh --publish)"; code=$?
is "--publish of a trial is refused" "$code" 2
[ ! -e "$work/saw" ] && [ ! -e "$work/calls" ] && ok "none of these reached the vault" || fail "a refusal reached the vault"

# A commit already cut in this folder is published again and not cut again: the publish gets the
# folder, and neither the feed nor the vault is asked.
rel="$work/pushed/build/hub/release"
mkdir -p "$rel" && echo 'build/' >> "$work/pushed/.git/info/exclude"
printf '{"build": 499, "commit": "%s"}\n' "$(git -C "$work/pushed" rev-parse HEAD)" > "$rel/version.json"
echo stapled > "$rel/TopoHub-499.dmg"; : > "$rel/appcast.xml"
printf '#!/bin/sh\necho "published $1 token=${OP_SERVICE_ACCOUNT_TOKEN-}" >> "%s/published"\n' "$work" > "$work/publish.sh"
rm -f "$work/saw" "$work/calls" "$work/published"; : > "$work/feed"
out="$(bare OP_SERVICE_ACCOUNT_TOKEN=t scripts/hub-release.sh --publish)"; code=$?
is "a commit cut already is published again" "$code" 0
case "$(cat "$work/published" 2>/dev/null)" in "published "*"/pushed/build/hub/release token=t") ok "from its folder, with the token" ;; *) fail "the publish got '$(cat "$work/published" 2>/dev/null)'" ;; esac
[ ! -e "$work/saw" ] && [ ! -e "$work/calls" ] && [ -z "$(ls "$rel" | grep -v -e 499 -e appcast -e version)" ] && ok "and nothing is cut" || fail "a commit cut already was cut again"
# A trial's cut of this commit left in the folder, its image not stapled, is not published.
echo trial > "$rel/TopoHub-499.dmg"; rm -f "$work/published"
out="$(bare OP_SERVICE_ACCOUNT_TOKEN=t scripts/hub-release.sh --publish)"; code=$?
is "a cut whose image is not stapled is refused" "$code" 1
case "$out" in *"not notarised and stapled"*) ok "and says so" ;; *) fail "an unstapled cut: said '$out'" ;; esac
[ ! -e "$work/published" ] && [ ! -e "$work/saw" ] && [ ! -e "$work/calls" ] && ok "and nothing is published or cut" || fail "an unstapled cut was published or cut"
echo stapled > "$rel/TopoHub-499.dmg"
printf '{"build": 499, "commit": "0000000"}\n' > "$rel/version.json"; rm -f "$work/published"
out="$(bare OP_SERVICE_ACCOUNT_TOKEN=t scripts/hub-release.sh --publish)"; code=$?
[ "$code" -ne 0 ] && [ ! -e "$work/published" ] && ok "a folder that holds another commit's release is not published for this one" || fail "another commit's release was published"
rm -rf "$rel"

# A release whose generation changes the committed project is refused before the vault or a build.
release_repo "$work/drifted"
git -C "$work/drifted" update-ref refs/remotes/origin/scratch HEAD
: > "$work/drift"; rm -f "$work/calls"
out="$(run "$work/drifted" env BUILD=9999 scripts/hub-release.sh)"; code=$?
rm -f "$work/drift"
is "a release whose generation changes the committed project is refused" "$code" 1
case "$out" in *"changes the committed Topo.xcodeproj"*"Topo.xcodeproj/project.pbxproj"*) ok "and says so, naming the file" ;; *) fail "a drifted project: said '$out'" ;; esac
[ ! -e "$work/calls" ] && ok "and nothing is read from the vault or built" || fail "a drifted project reached $(cat "$work/calls")"
rm -f "$work/generated"; rm -r "$work/drifted/Topo.xcodeproj"
out="$(run "$work/drifted" env FAKE_XCODEGEN_VERSION=2.45.0 BUILD=9999 scripts/hub-release.sh)"; code=$?
is "a release with another XcodeGen is refused" "$code" 1
case "$out" in *"not Version: 2.46.0"*) ok "and says which" ;; *) fail "another XcodeGen: said '$out'" ;; esac
[ ! -e "$work/generated" ] && ok "and generates nothing" || fail "another XcodeGen generated"
rm -f "$work/generated"
out="$(run "$work/drifted" env FAKE_NAME=build/TopoNext BUILD=9999 scripts/hub-release.sh)"; code=$?
is "a release whose project.yml names a project under build/ is refused" "$code" 1
case "$out" in *"generates build/TopoNext.xcodeproj, not the Topo.xcodeproj"*) ok "and says which" ;; *) fail "a project under build/: said '$out'" ;; esac
[ ! -e "$work/generated" ] && ok "and generates nothing" || fail "a project under build/ was generated"
: > "$work/generated"; run "$work/drifted" env BUILD=9999 scripts/hub-release.sh >/dev/null
grep -q "^xcodegen generate --spec project.yml$" "$work/generated" && ok "a release generates the project to compare" || fail "no generation: $(cat "$work/generated" 2>/dev/null)"

seed="$(printf '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60' | xxd -r -p | base64)"
want="$(printf 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a' | xxd -r -p | base64)"
is "ed-public gives the seed's public half" "$(printf '%s\n' "$seed" | "$here/../ed-public.swift" 2>/dev/null)" "$want"
printf 'not a key' | "$here/../ed-public.swift" >/dev/null 2>&1 && fail "ed-public took what is no seed" || ok "ed-public refuses what is no seed"

[ "$failures" -eq 0 ] && echo "hub-release-test: all passed" || { echo "hub-release-test: $failures failed"; exit 1; }
