#!/usr/bin/env bash
# Fetches the ear's models (Parakeet Ultra's bundle and the CTC spotter), or the ones named of those
# and of Silero's voice detector and Smart Turn (the open microphone's judge of a finished turn),
# into a directory, file by file from the pinned revisions — Ultra's in scripts/ear-bundle.json,
# through scripts/ear-bundle.sh, the rest in Apps/Topo/Resources/models.json — and admits each only
# when its size and sha256 match its pin. A file already there and
# matching is kept, so a restored cache costs only the hashing. The directory is what
# `TOPO_DEBUG_EAR` and the UI test's `TOPO_UITEST_EAR_MODELS` take, and, with the models it names,
# the unit suite's `TOPO_UNIT_EAR_MODELS`, which `SileroLoadTests`, `SmartTurnRealTests` and
# `HeadRepairRealTests` read. The unit suite and the microphone's part can run at once and both
# fetch Ultra into one cache, so each fetch downloads into a partial of its own process's
# (`<file>.part.<pid>`), verifies it and renames it into place: a file is whole whenever it is there.
#
#   scripts/fetch-ear-models.sh <directory> [<id>...]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest="$root/Apps/Topo/Resources/models.json"
dest="${1:?usage: scripts/fetch-ear-models.sh <directory> [<id>...]}"
shift
mkdir -p "$dest"
ear='["parakeet-ultra", "parakeet-ctc-110m-coreml"]'
if [ "$#" -gt 0 ]; then
  wanted="$(jq -cn '$ARGS.positional' --args "$@")"
  bad="$(jq -rn --argjson w "$wanted" --argjson e "$ear" '$w - $e - ["silero-vad-coreml", "smart-turn-v3"] | join(" ")')"
  [ -z "$bad" ] || { echo "error: not one of the ear's models: $bad" >&2; exit 1; }
else
  wanted="$ear"
fi

if jq -e --argjson w "$wanted" '$w | index("parakeet-ultra")' -n >/dev/null; then
  "$root/scripts/ear-bundle.sh" "$dest" >/dev/null
fi
jq -r --argjson wanted "$wanted" '.models[] | select(.id as $id | $wanted | index($id))
       | . as $m | .files[] | [$m.id, $m.repo, $m.revision, .path, (.size|tostring), .sha256] | @tsv' "$manifest" |
while IFS=$'\t' read -r id repo revision path size sha; do
  file="$dest/$id/$path"
  if [ -f "$file" ] && [ "$(stat -f %z "$file")" = "$size" ] && [ "$(shasum -a 256 "$file" | cut -d' ' -f1)" = "$sha" ]; then
    continue
  fi
  mkdir -p "$(dirname "$file")"
  part="$file.part.$$"
  curl -fsSL --retry 3 -o "$part" "https://huggingface.co/$repo/resolve/$revision/$path" || { rm -f "$part"; exit 1; }
  got_size="$(stat -f %z "$part")"
  got_sha="$(shasum -a 256 "$part" | cut -d' ' -f1)"
  if [ "$got_size" != "$size" ] || [ "$got_sha" != "$sha" ]; then
    echo "error: $id/$path: $got_size bytes, sha256 $got_sha; the manifest says $size bytes, $sha" >&2
    rm -f "$part"
    exit 1
  fi
  mv "$part" "$file"
done
echo "ear models ($(jq -rn --argjson w "$wanted" '$w | join(", ")')) verified in $dest"
