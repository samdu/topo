#!/usr/bin/env bash
# scripts/validate-host.sh, against a fake `ssh` that runs what it is given in a scratch home
# and a fake `ioreg` that says whose session is on the screen there and whether it is locked.
# The `caffeinate` is the real one, for an hour at most, and every one started is ended by the
# test. `on` names the Mac and holds it with the very command the script says; again, it
# starts the hours afresh with one name in the file; a Mac that is locked, on another user's
# screen or not reached is not named, and none is asked anything for a name or hours that are
# not; two at once leave one hold, which `off` ends; `off` takes the name out wherever on a
# line it stands, leaves the rest, and ends no process but the hold on record; and the number
# of validations at once is one unless two is said, written on that Mac and said by `status`;
# `on` stops the crash reporter of the uid it reaches (disabled, then booted out), `off` starts it
# (enabled, then bootstrapped), each judged by whether it is loaded after and saying one that
# is not as asked, a Mac refused is left as it was, and `status` says one running under a hold
# or not running without one, whatever its disable says. `here off` writes the file that keeps
# this Mac out of validation, `status` says it first while it stands, and `here on` takes it away.
#
#   scripts/tests/validate-host-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../validate-host.sh"
work="$(mktemp -d -t validate-host-test)"
export FAKE_HOSTS="$work/hosts" TOPO_VALIDATE_CACHE="$work/cache" SSH_CALLS="$work/ssh.calls" STARTED="$work/started"
# No way into a session here: the check runs as the user the connection reaches.
export TOPO_VALIDATE_SESSION_RUN=""
: > "$SSH_CALLS"; : > "$STARTED"
# Every hold a case started, whatever became of its record: the fake `nohup` notes each.
cleanup() {
  local pid
  while IFS= read -r pid; do
    case "$(ps -o args= -p "$pid" 2>/dev/null)" in "/usr/bin/caffeinate -dimsu -t "*) kill "$pid" 2>/dev/null ;; esac
  done < "$STARTED"
  rm -rf "$work"
}
trap cleanup EXIT
unset FAKE_LOCKED FAKE_AWAY FAKE_UNREACHABLE FAKE_DROP

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
is() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: got '$2', wanted '$3': $out"; fi; }  # appends $out, which lib.sh's does not

mkdir -p "$work/bin"
cat > "$work/bin/ssh" <<'SSH'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in -o) shift 2 ;; -*) shift ;; *) break ;; esac; done
host="$1"; shift
echo "$host $*" >> "$SSH_CALLS"
[ "${FAKE_UNREACHABLE-}" != "$host" ] || exit 255
mkdir -p "$FAKE_HOSTS/$host"
cd "$FAKE_HOSTS/$host" || exit 255
# A connection that goes once the Mac has done what it was asked.
case "${FAKE_DROP-}:$*" in 1:*" on "*) HOME="$FAKE_HOSTS/$host" bash -c "$*"; exit 255 ;; esac
HOME="$FAKE_HOSTS/$host" exec bash -c "$*"
SSH
# Two sessions: another user's, and this one's, which is on the screen unless FAKE_AWAY.
cat > "$work/bin/ioreg" <<'IOREG'
#!/usr/bin/env bash
case "$*" in *AppleClamshellState*) echo "    \"AppleClamshellState\" = ${FAKE_LID:-No}"; exit 0 ;; esac
if [ -n "${FAKE_AWAY-}" ]; then theirs=Yes mine=No; else theirs=No mine=Yes; fi
echo "    \"IOConsoleUsers\" = ({\"kCGSSessionOnConsoleKey\"=$theirs,\"kCGSSessionUserNameKey\"=\"another\"},{\"kCGSSessionOnConsoleKey\"=$mine,\"kCGSSessionUserNameKey\"=\"$(id -un)\"${FAKE_LOCKED:+,\"CGSSessionScreenIsLocked\"=Yes}})"
IOREG
printf '#!/bin/sh\necho "FileVault is ${FAKE_VAULT:-On}."\n' > "$work/bin/fdesetup"; chmod +x "$work/bin/fdesetup"
# The real one, with the pid it becomes on a list this test ends.
cat > "$work/bin/nohup" <<'NOHUP'
#!/usr/bin/env bash
echo $$ >> "$STARTED"
exec /usr/bin/nohup "$@"
NOHUP
# The crash reporter's switch, kept per Mac in its scratch home rather than this Mac's own: each
# call is noted in $LAUNCHCTL_CALLS, and print-disabled answers as the real one lists a service.
cat > "$work/bin/launchctl" <<'LAUNCHCTL'
#!/usr/bin/env bash
echo "$(basename "$HOME") $*" >> "$LAUNCHCTL_CALLS"
state="$HOME/.reportcrash"
loaded="$HOME/.reportcrash-unloaded"
case "$1" in
  disable) echo disabled > "$state" ;;
  enable) echo enabled > "$state" ;;
  print-disabled) echo "disabled services = {"; [ "$(cat "$state" 2>/dev/null)" != disabled ] || echo '	"com.apple.ReportCrash" => disabled'; echo "}" ;;
  print) [ ! -e "$loaded" ] || exit 113 ;;
  bootout) [ -z "${FAKE_STAYS-}" ] || exit 1; [ ! -e "$loaded" ] || exit 3; : > "$loaded" ;;
  bootstrap) [ -z "${FAKE_NOLOAD-}" ] || exit 5; [ -e "$loaded" ] || exit 5; rm -f "$loaded" ;;
  *) exit 64 ;;
esac
LAUNCHCTL
export LAUNCHCTL_CALLS="$work/launchctl.calls"; : > "$LAUNCHCTL_CALLS"
chmod +x "$work/bin/ssh" "$work/bin/ioreg" "$work/bin/nohup" "$work/bin/launchctl"

run() { out="$(PATH="$work/bin:$PATH" "$script" "$@" 2>&1)" && status=0 || status=$?; }
awake() { sed -n 1p "$FAKE_HOSTS/$1/Library/Caches/topo-validate/awake" 2>/dev/null; }
args() { ps -o args= -p "${1:-0}" 2>/dev/null; }
# A hold just started is `nohup` for a moment before it is the command: waited for, two seconds.
settled() {
  local n=0
  while [ "$n" -lt 20 ] && case "$(args "$1")" in *nohup*) true ;; *) false ;; esac; do
    perl -e 'select(undef,undef,undef,0.1)'; n=$((n + 1))
  done
}
# The holds this test started that still stand, counted from its own list and from the records
# `on` leaves: another copy of this test, on a Mac lent for two, runs holds of the very same
# command, which are not this one's to count. The record is written before `on` returns and the
# list by the hold itself as it starts, so a hold just started can be on the one and not yet on
# the other. Each is let settle first, since one just started is still `nohup` for a moment.
holds() {
  local pid n=0
  while IFS= read -r pid; do
    settled "$pid"
    [ "$(args "$pid")" = "/usr/bin/caffeinate -dimsu -t 3600" ] && n=$((n + 1))
  done < <({ cat "$STARTED"; for record in "$FAKE_HOSTS"/*/Library/Caches/topo-validate/awake; do
    [ -f "$record" ] && sed -n 1p "$record"; done; } | grep -E '^[0-9]+$' | sort -u)
  echo "$n"
}
file() { tr '\n' '|' < "$TOPO_VALIDATE_CACHE/hosts" 2>/dev/null; }
before="$(holds)"

run on laptop 1
first="$(awake laptop)"
settled "$first"
is "on: exits 0" "$status" 0
is "on: named" "$(file)" "laptop|"
is "on: held by the command it says, for the hour asked" "$(args "$first")" "/usr/bin/caffeinate -dimsu -t 3600"
case "$out" in *"closed lid still sleeps it"*) ok "on: the lid is said" ;; *) fail "on: $out" ;; esac
case "$out" in *"its crash reporter stopped"*) ok "on: the crash reporter is said" ;; *) fail "on, crash reporter: $out" ;; esac
run status
case "$out" in "laptop: held awake for "[01]" h "*" min more, 1 at once; unlocked, its lid open") ok "status: held, for how long, and one validation at once unless said" ;; *) fail "status: $out" ;; esac
count() { cat "$FAKE_HOSTS/$1/Library/Caches/topo-validate/slots.count" 2>/dev/null; }
is "on: one validation at once, written there" "$(count laptop)" 1
uid="$(id -u)"
reporter_calls() { grep "^$1 " "$LAUNCHCTL_CALLS" | grep -v -E ' print(-disabled)? ' | cut -d' ' -f2- | paste -sd'|' -; }
is "on: the crash reporter of the uid it reaches is disabled and the running one ended" "$(reporter_calls laptop)" "disable gui/$uid/com.apple.ReportCrash|bootout gui/$uid/com.apple.ReportCrash"
run on laptop 1 2
is "on, two at once: exits 0" "$status" 0
is "on, two at once: written there" "$(count laptop)" 2
case "$out" in *"2 validation(s) at once"*) ok "on, two at once: it is said" ;; *) fail "on, two at once: $out" ;; esac
run status
case "$out" in "laptop: held awake for "*" min more, 2 at once; unlocked, its lid open") ok "status: two at once" ;; *) fail "status: $out" ;; esac

run on laptop 1
is "on again with no number: one at once, written over the two" "$(count laptop)" 1
run status
case "$out" in "laptop: held awake for "*" min more, 1 at once; unlocked, its lid open") ok "status: one at once again" ;; *) fail "status after on with no number: $out" ;; esac
# A hold keeps neither the screen unlocked nor the lid open: status reads both now.
held_for='laptop: held awake for [01] h * min more, 1 at once; '
me="$(id -un)"
locked_encrypted="its disk is encrypted and the session of $me is locked, or is not the one on the screen, so topo_unit and topo_ui:quiet do not run there until it is unlocked"
shut="its lid is closed, which sleeps it, so no suite runs there until it is opened"
FAKE_LOCKED=1 run status
case "$out" in $held_for"but $locked_encrypted") ok "status: a held, encrypted Mac since locked names the two suites a lock stops" ;; *) fail "status, locked since: $out" ;; esac
FAKE_LOCKED=1 FAKE_VAULT=Off run status
case "$out" in $held_for"but the session of $me is locked, or is not the one on the screen, which stops no suite there, since its disk is not encrypted") ok "status: a lock on a Mac with no FileVault is said to stop no suite" ;; *) fail "status, locked, no FileVault: $out" ;; esac
FAKE_LID=Yes run status
case "$out" in $held_for"but $shut") ok "status: a held Mac whose lid is since closed is said" ;; *) fail "status, lid closed since: $out" ;; esac
FAKE_LID=Yes FAKE_LOCKED=1 run status
case "$out" in $held_for"but $shut; and $locked_encrypted") ok "status: a Mac both shut and locked names both" ;; *) fail "status, shut and locked: $out" ;; esac
# A crash reporter running again under a hold (a login since, its disable notwithstanding):
# status says it, judged by whether it is loaded and not by the disable.
rm -f "$FAKE_HOSTS/laptop/.reportcrash-unloaded"
run status
case "$out" in $held_for"but its crash reporter is running, so a crash there can put up a dialog (\`on\` again stops it)") ok "status: a held Mac whose crash reporter runs again, though disabled, says so" ;; *) fail "status, crash reporter running: $out" ;; esac
: > "$FAKE_HOSTS/laptop/.reportcrash-unloaded"
# What the Mac's own --check refuses, run from its validation checkout, is said after the rest,
# less the lid and the session already said: here, its disk. The check is asked once, by a login
# shell that enters the checkout itself, for the suites a lent Mac takes.
hostcache="$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
checkout="$hostcache/checkout"
mkdir -p "$checkout/scripts"
cat > "$checkout/scripts/mac-suite.sh" <<'CHECK'
#!/bin/sh
echo "$(pwd -P) $*" >> "$CHECKS"
echo "error: 7 GB available under the cache, and a suite wants 10." >&2
echo "error: this Mac's lid is closed." >&2
exit 1
CHECK
chmod +x "$checkout/scripts/mac-suite.sh"
export CHECKS="$work/checks"; : > "$CHECKS"
run status
case "$out" in $held_for"unlocked, its lid open; and its --check refuses: 7 GB available under the cache, and a suite wants 10") ok "status: what the Mac's own --check refuses is said" ;; *) fail "status, --check refuses: $out" ;; esac
is "status: the check is asked in the checkout, for the suites a lent Mac takes, then for the microphone part" "$(cat "$CHECKS")" "$(cd "$checkout" && pwd -P) --check --cache $hostcache topo_unit others topo_ui:quiet
$(cd "$checkout" && pwd -P) --check --cache $hostcache topo_ui:mic"
# The microphone part's answer: 3 is a Mac not prepared, its lacks said; 0 one prepared.
cat > "$checkout/scripts/mac-suite.sh" <<'CHECK'
#!/bin/sh
case "$*" in
  *topo_ui:mic) echo "error: no tmux session topo-mic is running for t: the microphone part runs in one its person starts (docs/simulator.md, *A lent Mac's microphone*)." >&2; echo "error: 7 GB available under the cache, and a suite wants 10." >&2; exit 3 ;;
esac
exit 0
CHECK
run status
case "$out" in $held_for"unlocked, its lid open; not prepared for topo_ui's microphone part: no tmux session topo-mic is running for t: the microphone part runs in one its person starts") ok "status: a Mac not prepared for the microphone part says what it lacks" ;; *) fail "status, unprepared: $out" ;; esac
printf '#!/bin/sh
exit 0
' > "$checkout/scripts/mac-suite.sh"
run status
case "$out" in $held_for"unlocked, its lid open; prepared for topo_ui's microphone part") ok "status: a prepared Mac says so" ;; *) fail "status, prepared: $out" ;; esac
cat > "$checkout/scripts/mac-suite.sh" <<'CHECK'
#!/bin/sh
echo "$(pwd -P) $*" >> "$CHECKS"
echo "error: 7 GB available under the cache, and a suite wants 10." >&2
echo "error: this Mac's lid is closed." >&2
exit 1
CHECK
# A login profile that moves to the home does not move the check out of the checkout.
echo 'cd "$HOME"' > "$FAKE_HOSTS/laptop/.bash_profile"
: > "$CHECKS"; run status
is "status: a profile that changes directory: each check still runs in the checkout" "$(cut -d' ' -f1 "$CHECKS" | sort -u)" "$(cd "$checkout" && pwd -P)"
rm -f "$FAKE_HOSTS/laptop/.bash_profile"
# A check that cannot run is said as that, not as a Mac with nothing refused.
printf '#!/bin/sh\necho "scripts/mac-suite.sh: line 1: jq: command not found" >&2\nexit 127\n' > "$checkout/scripts/mac-suite.sh"
run status
case "$out" in $held_for"unlocked, its lid open; and its --check could not run (exit 127): scripts/mac-suite.sh: line 1: jq: command not found") ok "status: a check that cannot run is said" ;; *) fail "status, check cannot run: $out" ;; esac
cat > "$checkout/scripts/mac-suite.sh" <<'CHECK'
#!/bin/sh
echo "$(pwd -P) $*" >> "$CHECKS"
echo "error: 7 GB available under the cache, and a suite wants 10." >&2
exit 1
CHECK
# A suite running there now, its slot's record naming a run with a process going: the Mac is
# taking suites, and its check is not asked (its disk is the suite's, mid-suite).
mkdir -p "$hostcache/slots/1"
printf 'run-1\ntopo_unit\n' > "$hostcache/slots/1/run"
bash -c 'sleep 30; :' "exec scripts/mac-suite.sh --lane fast --results \"$hostcache/logs/run-1\" topo_unit" &
suite=$!
: > "$CHECKS"; run status
kill "$suite" 2>/dev/null; wait "$suite" 2>/dev/null
case "$out" in $held_for"unlocked, its lid open; running a validation's suite now") ok "status: a Mac running a suite says so" ;; *) fail "status, running a suite: $out" ;; esac
is "status: a Mac running a suite is not asked its check" "$(wc -l < "$CHECKS" | tr -d ' ')" 0
# A process that only reads an old run's log is no suite: the slot's record names no run going.
bash -c 'sleep 30; :' "$hostcache/logs/old/mac-suite.log" &
reader=$!
: > "$CHECKS"; run status
kill "$reader" 2>/dev/null; wait "$reader" 2>/dev/null
case "$out" in $held_for"unlocked, its lid open; and its --check refuses: 7 GB available under the cache, and a suite wants 10") ok "status: a process reading an old run's log is no suite" ;; *) fail "status, old log read: $out" ;; esac
rm -rf "$checkout" "$hostcache/slots/1/run"
run on laptop 1
second="$(awake laptop)"
settled "$second"
is "on again: exits 0" "$status" 0
is "on again: named once" "$(file)" "laptop|"
is "on again: the first hold is ended" "$(args "$first")" ""
is "on again: held afresh" "$(args "$second")" "/usr/bin/caffeinate -dimsu -t 3600"

: > "$LAUNCHCTL_CALLS"
FAKE_LOCKED=1 run on locked 1
is "a locked Mac: its crash reporter is left as it was" "$(reporter_calls locked)" ""
is "a locked Mac: exits 1" "$status" 1
is "a locked Mac: not named" "$(file)" "laptop|"
is "a locked Mac: nothing started there" "$(awake locked)" ""
case "$out" in *"unlock it there"*) ok "a locked Mac: it is said" ;; *) fail "a locked Mac: $out" ;; esac
FAKE_AWAY=1 run on away 1
is "another user's session on the screen: exits 1" "$status" 1
is "another user's session on the screen: nothing started there" "$(awake away)" ""
# A crash reporter that will not stop: the Mac is lent all the same, and that is said.
FAKE_STAYS=1 run on refusing 1
is "a crash reporter that will not stop: exits 0" "$status" 0
case "$out" in *"com.apple.ReportCrash is still running for"*"its crash reporter still running"*) ok "a crash reporter that will not stop: said, and not said stopped" ;; *) fail "a crash reporter that will not stop: $out" ;; esac
grep -qx refusing "$TOPO_VALIDATE_CACHE/hosts" && ok "a crash reporter that will not stop: named" || fail "a crash reporter that will not stop: not named: $(file)"
run off refusing
# A Mac that cannot write its own record (a full disk, say) is not named, as before.
mkdir -p "$FAKE_HOSTS/full/Library/Caches/topo-validate/slots.count"
run on full 1
is "a Mac that cannot write its count: exits 2" "$status" 2
is "a Mac that cannot write its count: not named" "$(file)" "laptop|"
FAKE_UNREACHABLE=gone run on gone 1
is "a Mac not reached: exits 2" "$status" 2
is "a Mac not reached: not named" "$(file)" "laptop|"
FAKE_DROP=1 run on dropped 1
is "a connection that went: exits 2" "$status" 2
is "a connection that went: not named" "$(file)" "laptop|"
is "a connection that went: what it started there is ended" "$(holds)" "$((before + 1))"
: > "$SSH_CALLS"
for bad in "on laptop 1 0" "on laptop 1 3" "on laptop 1 two" "on lap;top" "on -laptop" "on laptop 0" "on laptop 00" "on laptop 08" "on laptop 010" "on laptop 13" "on laptop soon" "on" "off" "off -laptop" "sideways laptop"; do
  # shellcheck disable=SC2086
  run $bad
  is "'$bad': exits 2" "$status" 2
done
is "a name or hours that are not: no Mac was asked anything" "$(wc -l < "$SSH_CALLS" | tr -d ' ')" 0
is "a name or hours that are not: nothing named" "$(file)" "laptop|"

# Two at once: one hold, one name, and `off` ends it.
run off laptop
PATH="$work/bin:$PATH" "$script" on twin 1 > /dev/null 2>&1 &
one=$!
PATH="$work/bin:$PATH" "$script" on twin 1 > /dev/null 2>&1 &
two=$!
wait "$one" "$two"
is "two at once: one hold" "$(holds)" "$((before + 1))"
is "two at once: named once" "$(file)" "twin|"
run off twin
is "two at once, then off: no hold left" "$(holds)" "$before"

# The name wherever it stands in the file, and nothing else of the file.
printf 'other' > "$TOPO_VALIDATE_CACHE/hosts"
run on laptop 1
is "after a last line with no newline: on a line of its own" "$(file)" "other|laptop|"
printf 'laptop2 # not laptop\n' > "$TOPO_VALIDATE_CACHE/hosts"
run on laptop 1
is "a name inside another, and in a comment: neither is it" "$(file)" "laptop2 # not laptop|laptop|"
printf 'laptop   # the den\nmacXlocal laptop\n# a note\nmac.local\n' > "$TOPO_VALIDATE_CACHE/hosts"
run on laptop 1
is "named on a line with a comment already: not named again" "$(file)" "laptop   # the den|macXlocal laptop|# a note|mac.local|"
held="$(awake laptop)"
settled "$held"
run off laptop
is "off: exits 0" "$status" 0
is "off: out of every line it was on, the rest left" "$(file)" "# the den|macXlocal|# a note|mac.local|"
is "off: the hold is ended" "$(args "$held")" ""
is "off: the crash reporter is enabled and loaded again" "$(grep '^laptop ' "$LAUNCHCTL_CALLS" | grep -v -E ' print(-disabled)? ' | tail -n 2 | cut -d' ' -f2- | paste -sd'|' -)" "enable gui/$uid/com.apple.ReportCrash|bootstrap gui/$uid /System/Library/LaunchAgents/com.apple.ReportCrash.plist"
case "$out" in *"its crash reporter is running again"*) ok "off: it is said" ;; *) fail "off, crash reporter: $out" ;; esac
# Not held with its crash reporter still stopped (a lapsed hold, an `off` that never reached it): said.
: > "$FAKE_HOSTS/laptop/.reportcrash-unloaded"
printf 'laptop\n' >> "$TOPO_VALIDATE_CACHE/hosts"
run status
case "$out" in *"laptop: not held awake, and its crash reporter is not running, which \`off\` starts again"*) ok "status: a Mac not held whose crash reporter is stopped says so" ;; *) fail "status, not held, reporter stopped: $out" ;; esac
# An `off` whose bootstrap is refused: the name and the hold go all the same, and that is said.
FAKE_NOLOAD=1 run off laptop
is "off, a crash reporter that will not start: exits 0" "$status" 0
case "$out" in *"did not start again"*"starts at that user's next login"*) ok "off, a crash reporter that will not start: said" ;; *) fail "off, crash reporter will not start: $out" ;; esac
printf 'laptop\n' >> "$TOPO_VALIDATE_CACHE/hosts"
unname_laptop() { grep -vx laptop "$TOPO_VALIDATE_CACHE/hosts" > "$TOPO_VALIDATE_CACHE/hosts.t"; mv "$TOPO_VALIDATE_CACHE/hosts.t" "$TOPO_VALIDATE_CACHE/hosts"; }
unname_laptop
rm -f "$FAKE_HOSTS/laptop/.reportcrash"
[ ! -e "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/awake" ] && ok "off: no record left there" || fail "off: the record is still there"
run off mac.local
is "off: a dot in a name is a dot" "$(file)" "# the den|macXlocal|# a note|"
run status
case "$out" in "macXlocal: not held awake") ok "status: a Mac named and not held" ;; *) fail "status: $out" ;; esac
# Not held, the lid and the lock are still said: a hold that lapsed keeps neither.
FAKE_LID=Yes FAKE_LOCKED=1 run status
case "$out" in "macXlocal: not held awake, and $shut; and "*"so topo_unit and topo_ui:quiet do not run there until it is unlocked") ok "status: a Mac not held, since shut and locked, names both" ;; *) fail "status, not held, shut and locked: $out" ;; esac
run off macXlocal
is "off: the last name out, the comments left" "$(file)" "# the den|# a note|"
run status
case "$out" in *"No Mac is named"*) ok "status: a file of comments names nobody" ;; *) fail "status: $out" ;; esac

# A record is the script's to end only while it is that command, inside its hours.
mkdir -p "$FAKE_HOSTS/stale/Library/Caches/topo-validate"
/usr/bin/caffeinate -i -t 120 & stray=$!
printf '%s\n%s\n%s\n' "$stray" 3600 "$(($(date +%s) + 3600))" > "$FAKE_HOSTS/stale/Library/Caches/topo-validate/awake"
run off stale
is "off: another caffeinate under a recorded pid is left alone" "$(args "$stray")" "/usr/bin/caffeinate -i -t 120"
kill "$stray" 2>/dev/null; wait "$stray" 2>/dev/null
/usr/bin/caffeinate -dimsu -t 3600 & old=$!
echo "$old" >> "$STARTED"
perl -e 'select(undef,undef,undef,0.3)'
printf '%s\n%s\n%s\n' "$old" 3600 "$(($(date +%s) - 60))" > "$FAKE_HOSTS/stale/Library/Caches/topo-validate/awake"
run off stale
is "off: a record whose hours are up ends nothing" "$(args "$old")" "/usr/bin/caffeinate -dimsu -t 3600"
kill "$old" 2>/dev/null; wait "$old" 2>/dev/null
is "nothing this test started is left" "$(holds)" "$before"

# `here off` keeps this Mac out of validation by a file a run reads; `status` says so first while
# it stands, and nothing of it while it does not; `here on` takes it away. Nothing is asked of
# any other Mac.
calls="$(grep -c . "$SSH_CALLS")"
run here off
is "here off: exits 0" "$status" 0
[ -e "$TOPO_VALIDATE_CACHE/here.off" ] && ok "here off: the file stands" || fail "here off: no file: $out"
run status
case "$out" in "No suite or hold runs on this Mac while $TOPO_VALIDATE_CACHE/here.off stands"*) ok "status: kept out is said first" ;; *) fail "status, kept out: $out" ;; esac
case "$out" in *": "*) fail "status, kept out: a colon and space, which the janitor reads as a Mac: $out" ;; *) ok "status: kept out reads as no Mac to the janitor" ;; esac
run here off
is "here off again: exits 0, the file still there" "$status:$([ -e "$TOPO_VALIDATE_CACHE/here.off" ] && echo there)" "0:there"
run here on
is "here on: exits 0" "$status" 0
[ ! -e "$TOPO_VALIDATE_CACHE/here.off" ] && ok "here on: the file is gone" || fail "here on: the file stands"
run status
case "$out" in *"here.off"*) fail "status, here on: $out" ;; *) ok "status: nothing said of here.off while it is not there" ;; esac
run here
is "here with neither: usage" "$status" 2
run here maybe
is "here maybe: usage" "$status" 2
is "here: no other Mac was asked anything" "$(grep -c . "$SSH_CALLS")" "$calls"

[ "$failures" = 0 ] && echo "all passed" || { echo "$failures failure(s)"; exit 1; }
