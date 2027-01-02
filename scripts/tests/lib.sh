# What the tests under scripts/tests share, sourced by a path relative to the test itself:
#   . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# It is not a test: the suite runs each test it names as `scripts/tests/<name>-test.sh`, which this is not.
# `fail` counts into `failures`, which the test reads at its end, and prints to stdout as `ok`
# does; a test whose failures go to stderr keeps its own.

# bash reads the file BASH_ENV names before every script it starts. One that puts a folder first on
# PATH, as buddybox's does over ssh, would put the real op and gh ahead of a test's fakes.
unset BASH_ENV

failures=0
fail() { echo "FAIL $*"; failures=$((failures + 1)); }
ok() { echo "ok   $*"; }
is() {  # is <case> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: got '$2', wanted '$3'"; fi
}

# expect_snippet <want> <case> <match> <script> — runs a workflow step's shell under `bash -eo pipefail`
# (the steps it runs set that themselves), with the environment the caller gives it. <want> is `pass` (exit 0),
# `fail` (any other exit) or an exit status; <match>, when not empty, is a grep pattern its output
# (stdout and stderr) must carry.
expect_snippet() {
  local want="$1" name="$2" match="$3" script="$4" out status
  out="$(bash -eo pipefail "$script" 2>&1)" && status=0 || status=$?
  case "$want" in
    pass) [ "$status" = 0 ] || { fail "$name: exited $status: $out"; return; } ;;
    fail) [ "$status" != 0 ] || { fail "$name: exited 0: $out"; return; } ;;
    *) [ "$status" = "$want" ] || { fail "$name: exited $status, wanted $want: $out"; return; } ;;
  esac
  if [ -n "$match" ] && ! grep -q -- "$match" <<<"$out"; then fail "$name: no '$match' in: $out"; return; fi
  ok "$name"
}

# until_true <command…> — runs the command every 0.1 s until it succeeds, for up to 10 s
# (UNTIL_TRUE_TRIES, in tenths of a second, for another bound).
until_true() { local n; for n in $(seq "${UNTIL_TRUE_TRIES:-100}"); do "$@" && return 0; perl -e 'select(undef,undef,undef,0.1)'; done; return 1; }

# repo <script> <dir> <path>... — a scratch repository holding <script> at scripts/<its name>,
# whose last commit adds each path.
repo() {
  local script="$1" dir="$2"; shift 2
  mkdir -p "$dir/scripts"
  cp "$script" "$dir/scripts/$(basename "$script")"
  # A branch of its own and no hooks: whatever hooks this machine installs are not the test's.
  git -C "$dir" init -q -b scratch
  git -C "$dir" config core.hooksPath /dev/null
  git -C "$dir" -c user.name=t -c user.email=t@t add -A
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm base
  local path
  for path in "$@"; do mkdir -p "$dir/$(dirname "$path")"; echo x > "$dir/$path"; done
  if [ "$#" -gt 0 ]; then
    git -C "$dir" -c user.name=t -c user.email=t@t add -A
    git -C "$dir" -c user.name=t -c user.email=t@t commit -qm change
  fi
}
