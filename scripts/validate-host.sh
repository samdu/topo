#!/usr/bin/env bash
# The switch that lends another Mac to validation, by hand: on for an afternoon, off after.
#
#   scripts/validate-host.sh on <host> [hours] [slots]
#   scripts/validate-host.sh off <host>
#   scripts/validate-host.sh status
#   scripts/validate-host.sh here off|on
#
# `on` names the Mac (an ssh alias) in ~/Library/Caches/topo-validate/hosts on this one, which
# is where scripts/validate-and-push.sh reads the Macs it may send `topo_unit`, `others`,
# `scripts` and `launch` to, and holds that Mac awake and unlocked from then: a `caffeinate -dimsu` there that keeps
# its display on and counts its person as present, for the hours given (six, and one to
# twelve), so it neither sleeps nor locks for idleness between suites. The Mac is unlocked by
# its person first: `on` refuses one where the session of the user it reaches is not the one
# on the screen, or is locked, since nothing here unlocks it, and names nothing. A closed lid
# still sleeps it, whatever holds it awake. It also stops that user's crash reporter
# (`launchctl bootout` of com.apple.ReportCrash in the gui domain of the uid it reaches, after a
# `disable`), so that an app that crashes under a suite has no reporter to put a "quit
# unexpectedly" dialog on the laptop's screen. A login since starts it again, whatever the
# `disable` says, and `status` then says it is running. `slots` is how many validations' suites the Mac
# runs at once, each in a checkout of its own and no two of one name: one unless two is
# said, and written there (slots.count), where the script a validation sends reads it.
#
# `off` takes the name out and ends that `caffeinate`: the one whose pid, hours and end `on`
# left on record there, and only while that pid is still that command and its hours are not
# up; and starts the crash reporter again (`enable`, and `bootstrap` of its own plist), whoever
# stopped it, since lending is what it is stopped for. `status` says which Macs are named, how
# each is held, whether each is unlocked with its lid open now, which a hold does not keep so,
# a crash reporter running while held or not running while not, and what else that Mac's own
# `scripts/mac-suite.sh --check` refuses of the suites it takes (its disk, say), which stops
# every run from sending it a suite, and whether its person has prepared it for `topo_ui`'s
# microphone part (docs/simulator.md, *A lent Mac's microphone*). `on` again starts the hours
# afresh. One `on` or `off` runs at a time on this Mac.
#
# `here off` keeps this Mac out of validation: it writes here.off in the cache, and while that
# stands scripts/validate-and-push.sh runs no suite and no hold on this Mac. Every suite goes to a
# lent Mac and a run waits for one rather than come back here; a run with suites to run and no
# Mac lent is refused before it waits, and `topo_ui`'s microphone part goes to a lent Mac its
# person has prepared for it, or the run ends before anything runs. A run or a hold from a worktree whose branch does not have this yet runs its own copy of
# validate-and-push.sh, which does not read the file. It is for
# a buddybox wanted for other work, with the laptops lent. `here on` takes the file away, and
# `status` says so while it stands. A run reads it at each look, so a run waiting already goes by it.
set -euo pipefail

cache="${TOPO_VALIDATE_CACHE:-$HOME/Library/Caches/topo-validate}"
DEFAULT_HOURS=6
MAX_HOURS=12

die() { echo "error: $*" >&2; exit 2; }
usage() { sed -n '4,7s/^#   //p' "${BASH_SOURCE[0]}" >&2; exit 2; }
# The lock is this script's alone: nothing a connection starts holds it.
ssh_to() { ssh -o BatchMode=yes -o ControlPath=none -o ConnectTimeout=10 "$@" 9>&-; }
# The names in the file, one a line: any number to a line, a `#` and what follows it no name.
named() { { sed -e 's/#.*//' "$cache/hosts" 2>/dev/null || true; } | tr -s ' \t' '\n\n' | sed '/^$/d'; }
is_named() { named | grep -qxF "$1"; }
check_name() {
  case "${1-}" in "" | *[!A-Za-z0-9._-]* | -*) die "'${1-}' is not a host: an ssh alias." ;; esac
}
# The file without the name, wherever on a line it stands: a comment stays, a line left with
# nothing goes, and so does a file left with nothing.
unname() {
  [ -f "$cache/hosts" ] || return 0
  awk -v name="$1" '
    {
      comment = ""; at = index($0, "#")
      if (at) { comment = substr($0, at); $0 = substr($0, 1, at - 1) }
      had = NF; kept = ""
      for (i = 1; i <= NF; i++) if ($i != name) kept = kept (kept == "" ? "" : " ") $i
      if (kept == "" && comment == "" && had) next
      print kept (kept != "" && comment != "" ? " " : "") comment
    }' "$cache/hosts" > "$cache/hosts.$$"
  if [ -s "$cache/hosts.$$" ]; then mv -f "$cache/hosts.$$" "$cache/hosts"; else rm -f "$cache/hosts.$$" "$cache/hosts"; fi
}
# One `on` or `off` at a time: each reads the file and writes it, and starts or ends a hold.
alone() {
  mkdir -p "$cache"
  exec 9>> "$cache/hosts.lock"
  lockf -s -t 60 9 || die "another scripts/validate-host.sh has been at the names for a minute; nothing was changed."
}

# What runs on the Mac, as `bash -s -- <on|off|status> [seconds]`. The record is the hold's
# pid, the seconds it was started for and when they end. It is this script's to end only
# while its time is not up and the pid is still that very command: a pid alone, or any
# caffeinate, can be another's by then.
there='
what="$1" seconds="${2-}" slots="${3-1}"
cache="$HOME/Library/Caches/topo-validate"
held() {
  pid="$(sed -n 1p "$cache/awake" 2>/dev/null)"
  secs="$(sed -n 2p "$cache/awake" 2>/dev/null)"
  ends="$(sed -n 3p "$cache/awake" 2>/dev/null)"
  [ -n "$pid" ] && [ -n "$secs" ] && [ -n "$ends" ] && [ "$ends" -gt "$(date +%s)" ] \
    && [ "$(ps -o args= -p "$pid" 2>/dev/null)" = "/usr/bin/caffeinate -dimsu -t $secs" ]
}
release() { if held; then kill "$pid" 2>/dev/null; fi; rm -f "$cache/awake"; }
# The crash reporter of the user this reaches, by uid (502 for sam on thicc-boi). What stops it is
# `bootout`, which ends the one loaded now; `bootstrap` loads it again. `disable` and `enable` are
# asked too, but a system agent launchd marks force-enabled is loaded at login whatever they say
# (the one on thicc-boi ran on in December under a disable from October), so neither is relied on: what is
# judged, here and by `status`, is whether the reporter is loaded (`launchctl print` answers for
# it). One still loaded after `on`, or not loaded after `off`, is said, and the side exits 77
# once the rest is done.
reporter="com.apple.ReportCrash"
domain="gui/$(id -u)"
crash_loaded() { launchctl print "$domain/$reporter" > /dev/null 2>&1; }
crash_off() {
  launchctl disable "$domain/$reporter" 2>/dev/null
  launchctl bootout "$domain/$reporter" 2>/dev/null
  ! crash_loaded || { echo "note: on $(hostname -s) $reporter is still running for $(id -un), so a crash there can put up a dialog." >&2; return 1; }
}
crash_on() {
  launchctl enable "$domain/$reporter" 2>/dev/null
  crash_loaded || launchctl bootstrap "$domain" "/System/Library/LaunchAgents/$reporter.plist" 2>/dev/null
  crash_loaded || { echo "note: on $(hostname -s) $reporter did not start again for $(id -un); it starts at the next login of that user." >&2; return 1; }
}
# Whether the session of the user this reaches is the one on the screen and not locked, as
# scripts/mac-suite.sh --check reads it.
session_open() {
  sessions="$(ioreg -n Root -d1 2>/dev/null | tr "}" "\n" || true)"
  mine="$(grep -F "\"kCGSSessionUserNameKey\"=\"$(id -un)\"" <<<"$sessions" || true)"
  case "$mine" in
    *"\"CGSSessionScreenIsLocked\"=Yes"*) return 1 ;;
    *"\"kCGSSessionOnConsoleKey\"=Yes"*) return 0 ;;
    *) return 1 ;;
  esac
}
# Whether a lid is shut, which sleeps the Mac whatever holds it awake. Read whole, as --check does.
lid_closed() {
  case "$(ioreg -r -k AppleClamshellState -d 4 2>/dev/null || true)" in
    *"\"AppleClamshellState\" = Yes"*) return 0 ;;
    *) return 1 ;;
  esac
}
case "$what" in
  on)
    if ! session_open; then
      echo "error: on $(hostname -s) the session of $(id -un) is locked, or is not the one on the screen; unlock it there, then run this again." >&2
      exit 76
    fi
    mkdir -p "$cache" || exit 1
    release
    nohup /usr/bin/caffeinate -dimsu -t "$seconds" > /dev/null 2>&1 &
    printf "%s\n%s\n%s\n" "$!" "$seconds" "$(($(date +%s) + seconds))" > "$cache/awake"
    echo "$slots" > "$cache/slots.count" || exit 1
    crash_off || exit 77
    ;;
  off) crash_on || owed=yes; release || exit 1; [ -z "${owed-}" ] || exit 77 ;;
  status)
    # A suite running there now is the Mac taking suites, whatever its disk reads mid-suite. It is
    # read as a run there does (scripts/validate-and-push.sh, `going` and `left_in` in what it
    # sends a host): a slot whose record names a run with a process going, every process of one
    # having that run'"'"'s results directory, or its name as the last of its own arguments, in them.
    # A listing that cannot be read is a run still going.
    running=""
    for record in "$cache"/slots/*/run; do
      [ -s "$record" ] || continue
      name="$(sed -n 1p "$record")"
      processes="$(ps -axww -o args=)" && [ -n "$processes" ] || { running=yes; break; }
      if [ "$(grep -v grep <<< "$processes" | grep -c -e "$cache/logs/$name[\" ]" -e " -s -- [0-9a-f]\{40\} [a-z]* [a-z_:]* $name\$" || true)" -gt 0 ]; then
        running=yes; break
      fi
    done
    # Each thing that stops a suite there, as --check judges it, held or not: a closed lid stops
    # every suite; a locked session only topo_unit and topo_ui:quiet, and only on an encrypted disk.
    state=""
    ! lid_closed || state="its lid is closed, which sleeps it, so no suite runs there until it is opened"
    if ! session_open; then
      case "$(fdesetup status 2>/dev/null || true)" in
        *"FileVault is On"*) lock="its disk is encrypted and the session of $(id -un) is locked, or is not the one on the screen, so topo_unit and topo_ui:quiet do not run there until it is unlocked" ;;
        *) lock="the session of $(id -un) is locked, or is not the one on the screen, which stops no suite there, since its disk is not encrypted" ;;
      esac
      state="${state:+$state; and }$lock"
    fi
    # What else the Mac'"'"'s own scripts/mac-suite.sh --check refuses of the suites a lent Mac takes,
    # run as a run there runs it (a login shell that enters the checkout itself, as the session'"'"'s
    # user where the Mac has a way in), less the lid and the session said above: the disk, the
    # toolchain, a runtime. A check that cannot run is said as that. A Mac no run has reached has
    # no checkout, and one running a suite is not asked.
    refuses="" mic=""
    if [ -n "$running" ]; then
      refuses="; running a validation'"'"'s suite now"
    elif [ -d "$cache/checkout" ]; then
      session="${TOPO_VALIDATE_SESSION_RUN-/usr/local/libexec/gui-session-run}"
      as_suite() { if [ -n "$session" ] && [ -x "$session" ]; then sudo -n "$session" "$@"; else "$@"; fi; }
      code=0
      said="$(as_suite /bin/bash -lc "cd \"$cache/checkout\" && exec scripts/mac-suite.sh --check --cache \"$cache\" topo_unit others topo_ui:quiet" 2>&1 >/dev/null)" || code=$?
      refuses="$(sed -n "s/^error: //p" <<< "$said" | grep -v -e "lid is closed" -e "the session of" | sed "s/\.$//" | paste -sd ";" - | sed "s/;/; /g" || true)"
      if [ "$code" != 0 ] && [ -z "$(sed -n "/^error: /p" <<< "$said")" ]; then
        refuses="its --check could not run (exit $code): $(tail -n 1 <<< "$said")"
        refuses="; and $refuses"
      else
        refuses="${refuses:+; and its --check refuses: $refuses}"
      fi
      # And whether its person has prepared it for topo_ui'"'"'s microphone part, which its --check
      # answers with 3 when not: said only when the check answers either way, so a checkout
      # whose copy of the script predates the question says nothing of it.
      code=0
      said="$(as_suite /bin/bash -lc "cd \"$cache/checkout\" && exec scripts/mac-suite.sh --check --cache \"$cache\" topo_ui:mic" 2>&1 >/dev/null)" || code=$?
      case "$code" in
        0) mic="; prepared for topo_ui'"'"'s microphone part" ;;
        3) mic="; not prepared for topo_ui'"'"'s microphone part: $(sed -n "s/^error: //p" <<< "$said" | grep -e "microphone part" -e "microphone grant" -e "topo-mic" | sed "s/ (docs\/.*//; s/\.$//" | paste -sd ";" - | sed "s/;/; /g" || true)" ;;
      esac
    fi
    if held; then
      ! crash_loaded || state="${state:+$state; and }its crash reporter is running, so a crash there can put up a dialog (\`on\` again stops it)"
      left=$((ends - $(date +%s)))
      state="${state:+but }${state:-unlocked, its lid open}"
      echo "held awake for $((left / 3600)) h $((left % 3600 / 60)) min more, $(cat "$cache/slots.count" 2>/dev/null || echo 1) at once; $state$refuses$mic"
    else
      crash_loaded || state="${state:+$state; and }its crash reporter is not running, which \`off\` starts again"
      echo "not held awake${state:+, and }$state$refuses$mic"
    fi
    ;;
esac
'

# That this Mac is kept out of validation, as `status` says it first while here.off stands, and
# nothing while it does not: no colon and space in it, which the janitor reads as a Mac's name
# and what is said of it.
here_said() {
  [ ! -e "$cache/here.off" ] || echo "No suite or hold runs on this Mac while $cache/here.off stands (\`scripts/validate-host.sh here on\` takes it away)."
}

case "${1-}" in
  here)
    case "${2-}" in
      off) alone; : > "$cache/here.off" || die "could not write $cache/here.off."
        echo "This Mac is kept out of validation: no suite or hold runs here while $cache/here.off stands, and runs wait for a lent Mac. \`$0 here on\` takes it away." ;;
      on) alone; rm -f "$cache/here.off" || die "could not remove $cache/here.off."
        echo "This Mac runs suites again, when no lent Mac takes them." ;;
      *) usage ;;
    esac
    ;;
  on)
    host="${2-}"; hours="${3:-$DEFAULT_HOURS}"; slots="${4:-1}"
    check_name "$host"
    case "$hours" in [1-9] | [1-9][0-9]) ;; *) die "'$hours' is not a number of hours: 1 to $MAX_HOURS." ;; esac
    [ "$hours" -le "$MAX_HOURS" ] || die "$hours hours is more than $MAX_HOURS."
    case "$slots" in 1 | 2) ;; *) die "'$slots' is not a number of validations at once: 1 or 2." ;; esac
    alone
    status=0
    ssh_to "$host" bash -s -- on "$((hours * 3600))" "$slots" <<<"$there" || status=$?
    case "$status" in
      0) reporter="its crash reporter stopped" ;;
      77) reporter="its crash reporter still running, as the note above says" ;;
      76) exit 1 ;;
      *)
        # It may have been started there before the connection went: asked to end, once.
        ssh_to "$host" bash -s -- off <<<"$there" 2>/dev/null || true
        die "$host was not reached, or the connection did not last (ssh exited $status); it is not named."
        ;;
    esac
    if ! is_named "$host"; then
      # After a last line that has no newline of its own, on a line of its own.
      [ ! -s "$cache/hosts" ] || [ -z "$(tail -c 1 "$cache/hosts")" ] || echo >> "$cache/hosts"
      echo "$host" >> "$cache/hosts"
    fi
    echo "$host is named in $cache/hosts and held awake for $hours hours with its display on, so it does not lock for idleness, $slots validation(s) at once, $reporter; a closed lid still sleeps it and a lock by hand stops it, and \`$0 status\` says so. \`$0 off $host\` ends the hold and starts the crash reporter again."
    ;;
  off)
    host="${2-}"
    check_name "$host"
    alone
    unname "$host"
    status=0
    ssh_to "$host" bash -s -- off <<<"$there" || status=$?
    case "$status" in
      0) echo "$host is no longer named, the hold this started there is ended, and its crash reporter is running again." ;;
      77) echo "$host is no longer named and the hold this started there is ended; its crash reporter starts at that user's next login, as the note above says." ;;
      *) echo "$host is no longer named; it was not reached, so the hold this started there ends by itself when its hours are up, and its crash reporter stays stopped until \`$0 off $host\` reaches it or that user next logs in." ;;
    esac
    ;;
  status)
    here_said
    [ -n "$(named)" ] || { echo "No Mac is named in $cache/hosts."; exit 0; }
    named | while IFS= read -r host; do
      case "$host" in *[!A-Za-z0-9._-]* | -*) echo "$host: not a host"; continue ;; esac
      echo "$host: $(ssh_to "$host" bash -s -- status <<<"$there" 2>/dev/null || echo "not reached")"
    done
    ;;
  *) usage ;;
esac
