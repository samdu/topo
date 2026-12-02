#!/usr/bin/env bash
# Cuts a release of TopoHub into build/hub/release and publishes nothing: the hub built and signed
# by scripts/hub-dev-build.sh at a build number that only rises, in a disk image a person drags to
# Applications from, and the feed Sparkle reads (docs/hub.md, *Updates*) naming that image, signed
# by the update key.
#
#   scripts/hub-release.sh
#   BUILD=42 scripts/hub-release.sh           # a build number of your choosing
#   URL=http://127.0.0.1:8000/ KEY_FILE=key scripts/hub-release.sh   # a trial's feed and key
#
# The build number is the minutes since 2026, as scripts/archive-upload.sh numbers the phone's.
# The image is TopoHub-<build>.dmg: the app beside a link to /Applications, signed as the app is.
# The feed is appcast.xml, written by Sparkle's own generate_appcast (the pinned package's, from
# the build's packages) over every image in the folder, each entry carrying the image's EdDSA
# signature and its address under URL (https://topo.hexagon.zone/hub/ without it). The folder is
# what a publish serves at that address, whole.
#
# The key is the vault's (op://Homelab/topo-hub-sparkle-key/private-key) and reaches
# generate_appcast on its standard input: never an argument, the environment, a file here or a
# keychain. KEY_FILE names a file holding another, for a trial. The hub built must carry that
# key's public half, or no hub would take the update, and the image's signature is verified
# against it before the script says it is done.
#
# It builds with the development identity, so the image runs on the Macs the team's profile
# lists and no other; it is not notarised.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

case "${1-}" in
  "") ;;
  -h|--help) sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 2 ;;
esac

build="${BUILD:-$(( ($(date +%s) - 1767225600) / 60 ))}"
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo "BUILD is not a number: $build" >&2; exit 2; }
url="${URL:-https://topo.hexagon.zone/hub/}"
[[ "$url" == */ ]] || { echo "URL does not end in /: $url" >&2; exit 2; }
out="$root/build/hub/release"
image="$out/TopoHub-$build.dmg"
mkdir -p "$out"
[ ! -e "$image" ] || { echo "$image is already there: a build number is used once" >&2; exit 1; }
newest="$(ls "$out" | sed -n 's/^TopoHub-\([0-9][0-9]*\)\.dmg$/\1/p' | sort -n | tail -1)"
[ -z "$newest" ] || [ "$build" -gt "$newest" ] || { echo "build $build is not after $newest, the newest in $out" >&2; exit 1; }

key() {
  if [ -n "${KEY_FILE-}" ]; then cat "$KEY_FILE"; else op read 'op://Homelab/topo-hub-sparkle-key/private-key'; fi
}

app="$(BUILD="$build" "$root/scripts/hub-dev-build.sh" | tail -1)"
[ -d "$app" ] || { echo "the build printed no app" >&2; exit 1; }
tools="$root/build/hub/packages/artifacts/sparkle/Sparkle/bin"
[ -x "$tools/generate_appcast" ] && [ -x "$tools/sign_update" ] || { echo "no Sparkle tools at $tools" >&2; exit 1; }

# The image: the app and where it goes, signed by the identity the app is.
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Topo Hub.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Topo Hub" -srcfolder "$stage" -fs APFS -format ULFO "$image"
identity="$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
[ -n "$identity" ] || { echo "$app names no signing identity" >&2; exit 1; }
codesign --sign "$identity" --timestamp=none "$image"

# The feed, over every image in the folder.
key | "$tools/generate_appcast" --ed-key-file - --download-url-prefix "$url" -o "$out/appcast.xml" "$out"

# The proof is the feed and the product: the entry, its signature over this image by the key the
# built hub carries.
entry="$(xmllint --xpath "//item[*[local-name()='version']='$build' or enclosure/@*[local-name()='version']='$build']" "$out/appcast.xml" 2>/dev/null)" \
  || { echo "appcast.xml has no entry for build $build" >&2; exit 1; }
grep -q "url=\"${url}TopoHub-$build.dmg\"" <<<"$entry" || { echo "the entry for build $build does not name ${url}TopoHub-$build.dmg" >&2; exit 1; }
signature="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$entry" | head -1)"
[ -n "$signature" ] || { echo "the entry for build $build carries no signature" >&2; exit 1; }
key | "$tools/sign_update" --ed-key-file - --verify "$image" "$signature" \
  || { echo "the signature in appcast.xml is not this key's over $image" >&2; exit 1; }
carried="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist")"
public="$(key | "$root/scripts/ed-public.swift")"
[ "$carried" = "$public" ] || { echo "the hub built carries another key ($carried) than the one that signed" >&2; exit 1; }

echo "$image"
echo "$out/appcast.xml"
