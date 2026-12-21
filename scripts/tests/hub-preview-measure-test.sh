#!/usr/bin/env bash
# scripts/hub-preview-measure.sh against a fake hub `topo` and a working directory whose path has a
# space, as the hub's does: each picture is read from its path printed from the working directory,
# a run of pictures like the foreground's is told from one unlike it, the never-taken (3) and
# taken-and-not-answered (4) calls are counted apart, and more than one in ten failed is past the
# bar. No hub, no phone, no network.
#
#   scripts/tests/hub-preview-measure-test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
script="$here/../hub-preview-measure.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

cat > "$scratch/topo" <<'FAKE'
#!/usr/bin/env bash
# One line of $STATE/plan a call, in order: "<status> [same|other]".
n=$(( $(cat "$STATE/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STATE/n"
read -r code kind <<<"$(sed -n "${n}p" "$STATE/plan")"
if [ "$code" = 0 ]; then
  d="$TOPO_WORK/previews/call-$n"; mkdir -p "$d"
  if [ "${kind:-same}" = same ]; then printf one > "$d/1.png"; else printf ONE > "$d/1.png"; fi
  printf two > "$d/2.png"
  echo "preview: measure: nothing was set; topo widget set measure with the same document puts it live"
  echo "previews/call-$n/1.png | Home Screen, small · 170×170 pt · light"
  echo "previews/call-$n/2.png | Lock Screen, inline · 257×26 pt · light"
  echo "show: the person sees a picture only when your reply carries it"
fi
exit "$code"
FAKE
chmod +x "$scratch/topo"

# measure <case> <plan lines…>: runs the script for the plan's calls after the foreground's.
measure() {
  local name="$1"; shift
  local state="$scratch/$name"; mkdir -p "$state/Topo Hub/home"
  printf '%s\n' "$@" > "$state/plan"
  out="$(printf '\n\n' | STATE="$state" TOPO="$scratch/topo" TOPO_WORK="$state/Topo Hub/home" bash "$script" $(($# - 1)) 2>&1)"
  status=$?
}
has() { grep -qF -- "$2" <<<"$out" && ok "$1" || fail "$1: no '$2' in: $out"; }

measure drawn "0" "0" "0" "0"
is "every preview drawn passes" "$status" 0
has "the counts" "drawn 3 of 3; never taken 0; taken and not answered 0; other 0"
has "the locked pictures read through the space" "locked pictures unlike the foreground's: 0 of 3"

measure unlike "0" "0" "0 other" "0"
is "a picture unlike the foreground's is not past the bar" "$status" 0
has "it is counted" "locked pictures unlike the foreground's: 1 of 3"

measure failed "0" "0" "3" "4" "0" "0" "0" "0" "0" "0" "0"
is "two failed of ten is past the bar" "$status" 1
has "never taken and not answered apart" "drawn 8 of 10; never taken 1; taken and not answered 1; other 0"
has "the bar is said" "past the bar"

measure one "0" "0" "0" "0" "3" "0" "0" "0" "0" "0" "0"
is "one failed of ten is not past it" "$status" 0

measure nothing "3"
is "a foreground preview that draws nothing stops" "$status" 1
has "and says so" "the foreground preview did not draw (status 3)"

[ "$failures" = 0 ] || { echo "$failures failed"; exit 1; }
