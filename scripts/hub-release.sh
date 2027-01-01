#!/usr/bin/env bash
# Cuts a release of TopoHub into build/hub/release, and publishes it only when asked to: the hub archived and
# signed with the team's Developer ID at a build number after every one published, in a disk image a person
# drags to Applications from, notarised by Apple and stapled, and the feed Sparkle reads
# (docs/hub.md, *Updates*) naming that image, signed by the update key.
#
#   scripts/hub-release.sh
#   BUILD=42 scripts/hub-release.sh           # a build number of your choosing
#   FIRST=1 scripts/hub-release.sh            # the first release to an address, with no feed yet
#   scripts/hub-release.sh --publish          # and publish it: what the janitor runs on a merge
#   NOTARISE=0 URL=http://127.0.0.1:8000/ KEY_FILE=key scripts/hub-release.sh   # a trial, into build/hub/trial
#
# The build number is the minutes since 2026, as scripts/archive-upload.sh numbers the phone's.
# The hub is exported from its archive for Developer ID distribution, which signs it and what
# Sparkle nests in it with the hardened runtime: by the identity in the keychain
# ~/Library/Keychains/topo-release.keychain-db, unlocked here with the vault's password for it
# (op://Homelab/topo-developer-id), under the profile "Topo Hub Developer ID". That profile is
# for CloudKit's production environment and Apple's production push, so this hub reads the
# records a TestFlight or App Store phone writes and none a development-signed one does. Its
# entitlements are made here from Apps/TopoHub/TopoHub.entitlements, without the app sandbox,
# since the mind's `claude` reads the person's files.
#
# The image is TopoHub-<build>.dmg: the app beside a link to /Applications, signed as the app is,
# sent to Apple's notary with the App Store Connect key of the vault (op://Homelab/Topo App Store
# Connect) and stapled. NOTARISE=0 leaves that out, for a trial: such an
# image is refused by Gatekeeper on any Mac that downloaded it, and it is cut into build/hub/trial,
# never into build/hub/release, whose every image the feed names and --publish serves.
#
# The feed is appcast.xml, written by Sparkle's own generate_appcast (the pinned package's, from
# the build's packages) over every image in the folder, each entry carrying the image's EdDSA
# signature and its address under URL (https://topo.hexagon.zone/hub/ without it), and
# TopoHub.dmg is a copy of the newest image, for a page's one link, and version.json names the
# build and the commit it was cut at. The folder is what a publish serves at that address, whole.
#
# The update key is the vault's (op://Homelab/topo-hub-sparkle-key/private-key) and reaches
# Sparkle's tools on their standard input: never an argument, the environment, a file here or a
# keychain. KEY_FILE names a file holding another, for a trial, whose public half the hub is then
# built with, as it is built to ask URL's feed. The hub built must carry the public half of the
# key that signed, or no hub would take the update, and the image's signature is verified against
# the key before the script says it is done.
#
# --publish hands the folder to samdu/experiments' ota/publish-hub.sh (HUB_PUBLISH names another)
# once the release is cut, and never before. It is what the janitor runs when a merge to main
# touched what the hub is built from (docs/janitor.md), in an environment with no vault token, as
# launchd's has none: the one variable OP_SERVICE_ACCOUNT_TOKEN is then read out of
# ~/.bash_profile.local in a subshell, so nothing else the file holds reaches this run, the
# Connect variables are dropped so op answers as the service account, and ~/.local/shims goes
# first on PATH where it has an op (the shim keeps a headless op off the 1Password app's
# container, whose prompt would hold the run for ever). The token is this run's and its
# children's, never its caller's.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

publish=""
case "${1-}" in
  "") ;;
  --publish) publish="${HUB_PUBLISH:-$HOME/github/experiments/ota/publish-hub.sh}" ;;
  -h|--help) sed -n '2,50p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 2 ;;
esac
if [ -n "$publish" ]; then
  [ "${NOTARISE:-1}" != 0 ] || { echo "--publish is a release's: a trial (NOTARISE=0) is not published" >&2; exit 2; }
  [ -f "$publish" ] || { echo "no publish script at $publish" >&2; exit 1; }
  if [ -z "${OP_SERVICE_ACCOUNT_TOKEN-}" ]; then
    [ -f "$HOME/.bash_profile.local" ] || { echo "no OP_SERVICE_ACCOUNT_TOKEN, and no ~/.bash_profile.local to read one from" >&2; exit 1; }
    token="$(set +eu; source "$HOME/.bash_profile.local" >/dev/null 2>&1; printf '%s' "${OP_SERVICE_ACCOUNT_TOKEN-}")"
    [ -n "$token" ] || { echo "~/.bash_profile.local sets no OP_SERVICE_ACCOUNT_TOKEN" >&2; exit 1; }
    export OP_SERVICE_ACCOUNT_TOKEN="$token"
    unset token
  fi
  unset OP_CONNECT_HOST OP_CONNECT_TOKEN
  if [ -x "$HOME/.local/shims/op" ]; then PATH="$HOME/.local/shims:$PATH"; fi
fi

team=4A5NSJ6Y3G
identity="Developer ID Application: Sam du Rose ($team)"
profile="Topo Hub Developer ID"
keychain="$HOME/Library/Keychains/topo-release.keychain-db"
build="${BUILD:-$(( ($(date +%s) - 1767225600) / 60 ))}"
commit="$(git -C "$root" rev-parse HEAD)"
# A notarised image is one that may be published, and its source is the commit it was cut at:
# a clean tree whose commit is on GitHub (as scripts/archive-upload.sh asks of a TestFlight build).
if [ "${NOTARISE:-1}" != 0 ]; then
  # Untracked files count: a source file no commit holds is built into the archive all the same.
  [ -z "$(git -C "$root" status --porcelain)" ] \
    || { echo "the tree has uncommitted changes or untracked files; a release cut from it has no commit that is its source" >&2; exit 1; }
  [ -n "$(git -C "$root" branch -r --contains "$(git -C "$root" rev-parse HEAD)")" ] \
    || { echo "$(git -C "$root" rev-parse --short HEAD) is on no remote branch; push it first" >&2; exit 1; }
  # The committed project is what this builds, and the suites build one generated from project.yml:
  # a tree whose generation changes the committed one is refused, since what was validated is not
  # what would ship (scripts/mac-suite.sh holds the two the same before every suite).
  # Another XcodeGen writes another project: generation is held to the suites' pin (scripts/mac-suite.sh).
  xcodegen_pin="$(sed -n 's/^XCODEGEN_VERSION="\(.*\)"$/\1/p' scripts/mac-suite.sh)"
  [ -n "$xcodegen_pin" ] && [ "$(xcodegen --version 2>/dev/null)" = "Version: $xcodegen_pin" ] \
    || { echo "xcodegen is '$(xcodegen --version 2>&1 | head -n 1)', not Version: ${xcodegen_pin:-(no pin in scripts/mac-suite.sh)}, so its project cannot be compared with the committed one" >&2; exit 1; }
  generates="$(xcodegen dump --spec project.yml --type json 2>/dev/null | jq -r '.name // empty' 2>/dev/null)" || generates=""
  [ "$generates" = Topo ] \
    || { echo "project.yml generates ${generates:-(a name xcodegen dump could not say)}.xcodeproj, not the Topo.xcodeproj this builds" >&2; exit 1; }
  xcodegen generate --spec project.yml >/dev/null \
    || { echo "xcodegen could not generate the project, so whether the committed one is current is unknown" >&2; exit 1; }
  drift="$(git -C "$root" status --porcelain --untracked-files=all -- '*.xcodeproj/*' ':(exclude)Womble/*' ':(exclude)*.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved')" \
    || { echo "git could not say whether generation changed the committed Topo.xcodeproj" >&2; exit 1; }
  [ -z "$drift" ] || { echo "generating from project.yml changes the committed Topo.xcodeproj; commit what \`xcodegen generate\` writes:" >&2; echo "$drift" >&2; exit 1; }
fi
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo "BUILD is not a number: $build" >&2; exit 2; }
url="${URL:-https://topo.hexagon.zone/hub/}"
[[ "$url" == */ ]] || { echo "URL does not end in /: $url" >&2; exit 2; }
# A release's feed is https: the hub asks nothing else (App Transport Security), and a feed in the
# clear is one anybody on the path can hold back.
[ "${NOTARISE:-1}" = 0 ] || [[ "$url" == https://* ]] || { echo "a release's URL is https: $url" >&2; exit 2; }
work="$root/build/hub"
out="$work/release"
[ "${NOTARISE:-1}" != 0 ] || out="$work/trial"
image="$out/TopoHub-$build.dmg"
mkdir -p "$out"
# A commit is cut once. Where this folder already holds the release cut at this commit, whole (its
# version.json is the cut's last write), --publish publishes that one again and cuts nothing: a
# publish that failed with the feed already up would otherwise put a second build of one commit
# before every hub. Its image is published again only stapled, as only a notarised cut is: one
# that is not is a trial's left in the folder, and is refused rather than served.
if [ -n "$publish" ] && [ -f "$out/version.json" ]; then
  kept="$(/usr/bin/python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(0)
if isinstance(d, dict) and d.get("commit") == sys.argv[2] and isinstance(d.get("build"), int): print(d["build"])
' "$out/version.json" "$(git rev-parse HEAD)")"
  if [ -n "$kept" ] && [ -f "$out/TopoHub-$kept.dmg" ] && [ -f "$out/appcast.xml" ]; then
    xcrun stapler validate "$out/TopoHub-$kept.dmg" > /dev/null 2>&1 \
      || { echo "build $kept in $out was cut at this commit, but TopoHub-$kept.dmg is not notarised and stapled (a trial's); nothing is published, and the folder is cleared by hand" >&2; exit 1; }
    echo "build $kept was cut at this commit; publishing it again, cutting nothing"
    exec bash "$publish" "$out"
  fi
fi
[ ! -e "$image" ] || { echo "$image is already there: a build number is used once" >&2; exit 1; }
newest="$(ls "$out" | sed -n 's/^TopoHub-\([0-9][0-9]*\)\.dmg$/\1/p' | sort -n | tail -1)"
[ -z "$newest" ] || [ "$build" -gt "$newest" ] || { echo "build $build is not after $newest, the newest in $out" >&2; exit 1; }
# What is published is the authority, since this folder may be a fresh checkout's: a release is
# after every build the feed at URL names, read as XML, by every sparkle:version an item or its
# enclosure carries. A feed that cannot be read, a missing one included, refuses the release.
# FIRST=1 is for the first release to an address: it lets a feed that is not there (404) pass and
# nothing else, so a feed that is there is read and held to all the same.
if [ "${NOTARISE:-1}" != 0 ]; then
  feed="$(curl -sS --max-time 30 -w '\n%{http_code}' "${url}appcast.xml")" || { echo "${url}appcast.xml could not be asked for the builds published" >&2; exit 1; }
  status="${feed##*$'\n'}"
  [ "$status" = 200 ] || { [ "$status" = 404 ] && [ "${FIRST:-0}" = 1 ]; } \
    || { echo "${url}appcast.xml answered $status; the builds published are not known (FIRST=1 where 404 is an address's first release)" >&2; exit 1; }
  published=0
  if [ "$status" = 200 ]; then
    published="$(/usr/bin/python3 -c '
import re, sys, xml.etree.ElementTree as tree
name = "{http://www.andymatuschak.org/xml-namespaces/sparkle}version"
root = tree.parse(sys.stdin).getroot()
builds = [(e.text or "").strip() for e in root.iter(name)] + [e.get(name).strip() for e in root.iter() if e.get(name) is not None]
if not builds or not all(re.fullmatch("[0-9]+", b) for b in builds): sys.exit(1)
print(max(int(b) for b in builds))
' <<<"${feed%$'\n'*}" 2>/dev/null)" || { echo "${url}appcast.xml is not a feed whose builds can be read" >&2; exit 1; }
  fi
  [ "$build" -gt "$published" ] || { echo "build $build is not after $published, the newest ${url}appcast.xml names" >&2; exit 1; }
fi

key() {
  if [ -n "${KEY_FILE-}" ]; then cat "$KEY_FILE"; else op read 'op://Homelab/topo-hub-sparkle-key/private-key'; fi
}
public="$(key | "$root/scripts/ed-public.swift")"

# The identity's keychain, unlocked for this run.
security unlock-keychain -p "$(op read 'op://Homelab/topo-developer-id/keychain-password')" "$keychain"

# xcodebuild writes its environment into the build description: secrets are kept out of it.
source "$root/scripts/secret-env.sh"

# Every scheme resolves the packages whose frameworks these make, the hub's included.
"$root/scripts/build-ish.sh"
"$root/scripts/fetch-phonon.sh"

plist() { /usr/libexec/PlistBuddy "$@"; }
entitlements="$work/TopoHub-release.entitlements"
cp Apps/TopoHub/TopoHub.entitlements "$entitlements"
plist -c 'Delete :com.apple.security.app-sandbox' "$entitlements" 2>/dev/null || true
plist -c 'Add :com.apple.developer.aps-environment string production' "$entitlements"
plist -c 'Add :com.apple.developer.icloud-container-environment string Production' "$entitlements"

# Package state per pin, as scripts/archive-upload.sh keeps it (docs/testing.md).
pins=Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
packages="$work/packages"
pins_now="$(jq -cS 'del(.originHash)' "$pins" 2>/dev/null)" && pins_kept="$(jq -cS 'del(.originHash)' "$packages/Package.resolved" 2>/dev/null)" \
  && [ -n "$pins_now" ] && [ "$pins_now" = "$pins_kept" ] \
  || { rm -f "$packages/Package.resolved"; rm -rf "$packages"; }
mkdir -p "$packages"
cp "$pins" "$packages/Package.resolved" 2>/dev/null || true

archive="$work/TopoHub.xcarchive"
exported="$work/export"
rm -rf "$archive" "$exported"
"${scrubbed[@]}" xcodebuild archive \
  -project Topo.xcodeproj \
  -scheme TopoHub \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$archive" \
  -derivedDataPath "$work/DerivedData-release" \
  -packageAuthorizationProvider netrc \
  -clonedSourcePackagesDirPath "$packages" \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="$team" \
  CODE_SIGN_IDENTITY="$identity" \
  TOPO_HUB_PROFILE="$profile" \
  CODE_SIGN_ENTITLEMENTS="$entitlements" \
  ENABLE_HARDENED_RUNTIME=YES \
  OTHER_CODE_SIGN_FLAGS="--keychain $keychain" \
  CURRENT_PROJECT_VERSION="$build" \
  TOPO_SOURCE_COMMIT="$commit" \
  TOPO_UPDATE_KEY="$public" \
  TOPO_UPDATE_FEED="${url}appcast.xml"

options="$work/export-options.plist"
rm -f "$options"
plist -c 'Add :method string developer-id' -c "Add :teamID string $team" -c 'Add :signingStyle string manual' \
  -c "Add :signingCertificate string $identity" -c 'Add :provisioningProfiles dict' \
  -c "Add :provisioningProfiles:zone.hexagon.topo.hub string $profile" "$options" >/dev/null
"${scrubbed[@]}" xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" -exportPath "$exported"
app="$exported/TopoHub.app"

# The product is the proof, not the settings.
[ -d "$app" ] || { echo "no app at $app" >&2; exit 1; }
codesign --verify --deep --strict "$app" || { echo "$app does not verify" >&2; exit 1; }
signed="$(codesign -dvv "$app" 2>&1)"
grep -qx "Authority=$identity" <<<"$signed" || { echo "$app is not signed by $identity" >&2; exit 1; }
grep -q 'flags=.*runtime' <<<"$signed" || { echo "$app has no hardened runtime" >&2; exit 1; }
built="$work/built-release.entitlements"
codesign -d --entitlements - --xml "$app" 2>/dev/null > "$built"
entitled() { plist -c "Print :$1" "$built" 2>/dev/null; }
[ "$(entitled com.apple.developer.aps-environment)" = production ] || { echo "$app has no production push entitlement" >&2; exit 1; }
[ "$(entitled com.apple.developer.icloud-container-environment)" = Production ] || { echo "$app is not entitled to the production container environment" >&2; exit 1; }
[ -z "$(entitled com.apple.security.app-sandbox)" ] || { echo "$app is sandboxed" >&2; exit 1; }
[ -z "$(entitled com.apple.security.get-task-allow)" ] || { echo "$app can be debugged, which the notary refuses" >&2; exit 1; }
info="$app/Contents/Info.plist"
[ "$(plist -c 'Print :CFBundleVersion' "$info")" = "$build" ] || { echo "$app is not build $build" >&2; exit 1; }
[ "$(plist -c 'Print :TopoSourceCommit' "$info")" = "$commit" ] || { echo "$app does not name commit $commit" >&2; exit 1; }
[ "$(plist -c 'Print :SUFeedURL' "$info")" = "${url}appcast.xml" ] || { echo "$app does not ask ${url}appcast.xml for updates" >&2; exit 1; }
[ "$(plist -c 'Print :SUPublicEDKey' "$info")" = "$public" ] || { echo "$app carries another update key than the one that signs" >&2; exit 1; }
[ "$(plist -c 'Print :Label' "$app/Contents/Library/LaunchAgents/zone.hexagon.topo.hub.agent.plist" 2>/dev/null)" = zone.hexagon.topo.hub.agent ] \
  || { echo "$app carries no launch agent zone.hexagon.topo.hub.agent" >&2; exit 1; }

# The image: the app and where it goes, signed by the identity the app is.
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Topo Hub.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Topo Hub" -srcfolder "$stage" -fs APFS -format ULFO "$image"
codesign --sign "$identity" --keychain "$keychain" --timestamp "$image"

if [ "${NOTARISE:-1}" != 0 ]; then
  # The App Store Connect key, from the vault in whatever shape it was kept (scripts/asc-pem.sh),
  # in a file for the notary's tool and nowhere after.
  asc() { op read "op://Homelab/Topo App Store Connect/$1"; }
  ( umask 077; asc private_key | "$root/scripts/asc-pem.sh" > "$stage/AuthKey.p8" ) \
    || { echo "the App Store Connect API key is not a .p8 in any shape scripts/asc-pem.sh reads" >&2; rm -f "$image"; exit 1; }
  xcrun notarytool submit "$image" --key "$stage/AuthKey.p8" --key-id "$(asc key_id)" --issuer "$(asc issuer_id)" --wait \
    > "$work/notary.log" 2>&1 || true
  cat "$work/notary.log"
  grep -q 'status: Accepted' "$work/notary.log" || { echo "the notary did not accept $image ($work/notary.log)" >&2; rm -f "$image"; exit 1; }
  xcrun stapler staple "$image"
  spctl --assess --type open --context context:primary-signature "$image" \
    || { echo "Gatekeeper refuses $image" >&2; rm -f "$image"; exit 1; }
fi

# The feed, over every image in the folder, and the page's one link.
tools="$packages/artifacts/sparkle/Sparkle/bin"
[ -x "$tools/generate_appcast" ] && [ -x "$tools/sign_update" ] || { echo "no Sparkle tools at $tools" >&2; exit 1; }
rm -f "$out/TopoHub.dmg"
# No deltas: the image is a few megabytes, and a delta needs every earlier image kept here.
key | "$tools/generate_appcast" --ed-key-file - --maximum-deltas 0 --download-url-prefix "$url" -o "$out/appcast.xml" "$out"
cp "$image" "$out/TopoHub.dmg"

# The entry, and its signature over this image by the key the built hub carries.
entry="$(xmllint --xpath "//item[enclosure[contains(@url,'TopoHub-$build.dmg')]]" "$out/appcast.xml" 2>/dev/null)" \
  || { echo "appcast.xml has no entry for build $build" >&2; exit 1; }
grep -q "url=\"${url}TopoHub-$build.dmg\"" <<<"$entry" || { echo "the entry for build $build does not name ${url}TopoHub-$build.dmg" >&2; exit 1; }
signature="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$entry" | head -1)"
[ -n "$signature" ] || { echo "the entry for build $build carries no signature" >&2; exit 1; }
key | "$tools/sign_update" --ed-key-file - --verify "$image" "$signature" \
  || { echo "the signature in appcast.xml is not this key's over $image" >&2; exit 1; }

# What this release is, for whatever decides the next one (scripts/janitor.py): the build and the
# commit it was cut at, published after the feed.
printf '{"build": %s, "commit": "%s"}\n' "$build" "$(git -C "$root" rev-parse HEAD)" > "$out/version.json"

echo "$image"
echo "$out/appcast.xml"
if [ -n "$publish" ]; then bash "$publish" "$out"; fi
