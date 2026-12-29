#!/usr/bin/env bash
# Fetches mikefarah's yq at its pin into a directory and admits it only when its size and sha256
# match the pin below, for scripts/ci-select-suites.sh, which reads project.yml and the PR
# workflow with it on the select job's Linux VM and in scripts/validate-and-push.sh on a Mac. A
# file already there and matching is kept, so a second run costs only the hashing. Prints the
# binary's path; a platform with no pin, a download that fails or a file that does not match exits
# 1 and prints nothing, and the selector, given no yq, runs every suite for what it would have read.
#
#   scripts/fetch-yq.sh <directory>
set -euo pipefail

version=v4.54.3
dest="${1:?usage: scripts/fetch-yq.sh <directory>}"

case "$(uname -s) $(uname -m)" in
  "Linux aarch64" | "Linux arm64")
    asset=yq_linux_arm64 size=14352544 sha=89f69310b61b68d1245065a1241d1fc843f7a36cd6103ffd77ad987613bd1b67 ;;
  "Linux x86_64")
    asset=yq_linux_amd64 size=15499424 sha=129534601871538efe0ba4c5e62a34fb1d5f469bcb975c4fddeb467d82974973 ;;
  "Darwin arm64")
    asset=yq_darwin_arm64 size=14637666 sha=a2aebb93b5bdcb61bb76f630e42a0ef6a3ee10842a6516cd7b9e4080786ec593 ;;
  *) echo "error: fetch-yq: no yq is pinned for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac

# Portable: the VM has GNU coreutils, a Mac has BSD stat and shasum.
digest() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
bytes() { wc -c < "$1" | tr -d ' '; }
matches() { [ -f "$1" ] && [ "$(bytes "$1")" = "$size" ] && [ "$(digest "$1")" = "$sha" ]; }

mkdir -p "$dest"
file="$dest/yq-$version-$asset"
if ! matches "$file"; then
  part="$file.part.$$"
  trap 'rm -f "$part"' EXIT
  curl -fsSL --retry 3 -o "$part" "https://github.com/mikefarah/yq/releases/download/$version/$asset" \
    || { echo "error: fetch-yq: could not download $asset $version" >&2; exit 1; }
  if ! matches "$part"; then
    echo "error: fetch-yq: $asset is $(bytes "$part") bytes, sha256 $(digest "$part"); the pin says $size bytes, $sha" >&2
    exit 1
  fi
  chmod +x "$part"
  mv "$part" "$file"
fi
[ -x "$file" ] || chmod +x "$file"
echo "$file"
