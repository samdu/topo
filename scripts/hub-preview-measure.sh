#!/usr/bin/env bash
# Measures the hub's widget preview against the phone (docs/plans/preview-in-app.md §5), on the
# Mac running Topo Hub, through the hub's own `topo` as its mind runs it.
#
#   scripts/hub-preview-measure.sh [COUNT]       # COUNT previews, 20 unless given
#
# First, with Topo in front on the phone, one preview of a document with nothing that moves (no
# date, timer or image), kept as the foreground's pictures. Then, once the person has locked the
# phone and said so, COUNT previews of the same document, one after another. For each it records
# the seconds from the call to the paths printed and what came of it: drawn (status 0 with a
# picture that can be read for each of the foreground's), answered with a picture missing (status 0
# without: the hub could not fetch or place one), never taken (status 3, the phone did not pick the
# call up), taken and not answered (status 4), or anything else. It prints the median and slowest time of those drawn, the counts,
# and whether every locked preview's pictures are the foreground's byte for byte. It exits 1 when
# more than one in ten failed or the median passed 30 s: the bar past which the Mac drawing the
# pictures is filed as an issue for the repo owner, with these numbers.
#
# TOPO names the hub's command, the hub's `bin/topo` in its mind's root unless set, and TOPO_WORK
# its mind's working directory, which the printed paths are from.
set -u
count="${1:-20}"
case "$count" in ''|*[!0-9]*) echo "usage: $0 [COUNT]" >&2; exit 2 ;; esac
topo="${TOPO:-$HOME/Library/Application Support/Topo Hub/bin/topo}"
work="${TOPO_WORK:-$HOME/Library/Application Support/Topo Hub/home}"
[ -x "$topo" ] || { echo "no hub command at $topo; is Topo Hub running? (TOPO= names another)" >&2; exit 2; }
doc='{"families": {"default": {"kind": "vstack", "children": [{"kind": "text", "text": "Measure"}, {"kind": "glyph", "symbol": "sparkles"}]}}}'

# One preview: sets status, seconds and paths, the pictures' files in order. Each picture's line
# is "previews/<call>/<n>.png | caption", its path from the working directory.
preview() {
  local start end out rel
  start=$(python3 -c 'import time; print(time.time())')
  out="$("$topo" widget preview measure "$doc" 2>&1)"; status=$?
  end=$(python3 -c 'import time; print(time.time())')
  seconds=$(python3 -c "print(round($end - $start, 2))")
  paths=()
  while IFS= read -r rel; do paths+=("$work/$rel"); done < <(printf '%s\n' "$out" | awk -F ' [|] ' '$1 ~ /^previews\/.*\.png$/ { print $1 }')
}

# Whether the preview printed $1 pictures, or any when $1 is 0, and each is a file with bytes in it.
whole() {
  local path
  [ ${#paths[@]} -gt 0 ] && { [ "$1" = 0 ] || [ ${#paths[@]} = "$1" ]; } || return 1
  for path in "${paths[@]}"; do [ -r "$path" ] && [ -s "$path" ] || return 1; done
}

# The pictures' bytes, in order, as one digest.
digest() { [ $# -gt 0 ] && cat "$@" | shasum -a 256 | cut -d' ' -f1; }

echo "With Topo in front on the phone, press return."
read -r _
preview
[ "$status" = 0 ] && whole 0 || { echo "the foreground preview did not draw (status $status); nothing to compare against" >&2; exit 1; }
front="$(digest "${paths[@]}")"; fronts=${#paths[@]}
echo "foreground: drawn in ${seconds} s"

echo "Lock the phone, wait until its screen is dark, and press return."
read -r _
times=(); drawn=0; missing=0; never=0; unanswered=0; other=0; differ=0
for i in $(seq 1 "$count"); do
  preview
  case "$status" in
    0) if whole "$fronts"; then
         drawn=$((drawn + 1)); times+=("$seconds")
         [ "$(digest "${paths[@]}")" = "$front" ] || differ=$((differ + 1))
       else
         missing=$((missing + 1))
       fi ;;
    3) never=$((never + 1)) ;;
    4) unanswered=$((unanswered + 1)) ;;
    *) other=$((other + 1)) ;;
  esac
  echo "$i/$count: status $status in ${seconds} s"
done
stats="$(printf '%s\n' "${times[@]:-}" | python3 -c '
import statistics, sys
t = [float(x) for x in sys.stdin.read().split()]
print(f"{statistics.median(t):.1f} {max(t):.1f}" if t else "- -")')"
read -r median slowest <<<"$stats"
failed=$((count - drawn))
echo "drawn $drawn of $count; a picture missing $missing; never taken $never; taken and not answered $unanswered; other $other"
echo "median ${median} s, slowest ${slowest} s"
echo "locked pictures unlike the foreground's: $differ of $drawn"
if [ $((failed * 10)) -gt "$count" ] || python3 -c "import sys; sys.exit(0 if '$median' != '-' and float('$median') > 30 else 1)"; then
  echo "past the bar (more than one in ten failed, or a median over 30 s): file the Mac-drawn alternative as an issue for the repo owner, with these numbers"
  exit 1
fi
exit 0
