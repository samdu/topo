#!/usr/bin/env bash
# Holds scripts/validate-and-push.sh in scratch repositories with a bare `origin`, the real
# select scripts and workflow, a fake `gh` that logs every call, and a fake scripts/mac-suite.sh
# committed in the scratch repository, which records the commit, the checkout and the files it
# was run in, once a suite, and answers as the case says. No suite runs, nothing leaves the
# machine.
#
# What it holds: the suites and the lane are the ones the commit's paths select; the suite runs
# in the validation worktree at exactly the commit, without the worktree's uncommitted or
# untracked files; a green run pushes that commit and then posts `success` for each suite to that
# commit and no other, with `local/real_ear` only beside a green `topo_ui` on the full lane; a
# red suite pushes nothing and posts nothing, unless origin's branch was already at the commit,
# when it posts what happened; a suite that wrote no result is a failure; a push that fails is
# tried three times, and one that lands on a later try is posted; a push origin refuses (its branch
# moved past the commit), one that never lands and a status GitHub refuses post nothing more and
# exit 2; --no-push refuses a commit origin's
# branch is not at before any suite runs; a suite with two results is red; a description keeps
# the logs' path; a head run again keeps the earlier run's logs, five runs a commit; the
# `test` job is re-run, by job, only when the commit's newest run has concluded with it red;
# and a head whose tree differs from the branch's green head only where no suite looks runs
# nothing and carries that head's successes, while one with a suite's success missing, failed
# or on the fast lane where the full one is wanted, one that changed code, one whose green
# head's statuses could not be read, and one given --suites run the suites.
#
# And of two runs at once: each is in a checkout of its own and a third waits for one; a run
# whose first suite a sibling is running goes on with its next; one suite of a name runs at a
# time; a wait that runs out exits 2 with nothing pushed or posted, the suites already green
# included; a suite an earlier run left going keeps its checkout and its name, and is named with its pid; a process
# a suite leaves behind holds nothing; and a signal in a run's second suite ends that suite.
#
# And of another Mac, behind a fake `ssh` that runs what it is given in a scratch home: none is
# asked anything unless named; one named runs `topo_unit` and `others`, at the commit, and
# never `topo_ui` whole: its quiet part runs there and its microphone's part here, last, the
# two one status that is a success when both are, and whole here when the Mac is busy or
# loses the part; its name is in the status; a Mac that is not reached, says it cannot run
# the suite, loses it partway or passes it as the connection drops runs nothing more and the
# suite runs here; a busy one is left alone and the suite runs here; a suite red there is
# red; and a signal ends the suite there, or comes before it and starts none.
# And of a Mac lent for two: two validations' suites run there at once, each in a checkout of
# its own; a second suite of one name is refused as busy meanwhile; a live run's logs are not pruned; a suite a killed run left going keeps its
# checkout and its name; and a Mac lent for one runs one.
#
# And a shell with no microphone grant is refused a run with topo_ui before it waits for anything.
#
# And of this Mac kept out (TOPO_VALIDATE_HERE=off, or here.off): its suites run on a lent Mac and
# never here; a busy or refusing Mac is waited for, a run that loses its last one or has none
# exits 2; topo_ui's microphone part goes to the lent Mac first, whatever this shell's grant, and
# runs in a window of its topo-mic session, the statuses naming that Mac, a signal ending it
# there, as does a connection lost under it; a Mac not prepared for it is asked once and passed over for one that is, and with none
# the run exits 2 before anything else runs; nothing is pushed or posted then;
# a commit that needs no suite needs no Mac; a hold runs nothing, one already waiting included; a
# switch made mid-run holds from the next look, a lost suite there not coming back here; and a run
# waiting is out of the line, holding up nobody here, its mark in waiting/ until it ends.
#
# And of the line for a slot: runs that wait have it in the order they began, a prototype's before the rest, whichever asks
# oftener or reached the line first; a run's ticket taken from under it is back under its own name; a ticket of a pid
# that is gone or another's, or one not whole, is removed and holds nobody, and a file that is
# no ticket is left; a run or a hold in a line that moves, or behind a slot that changes hands,
# waits past the allowance, keeping its place, as does a run waiting for a suite's name whose
# holder's slot changes hands, and one behind a line that stands still while its names flicker,
# or behind a suite's name that stands still, gives up on time;
# a run signalled in the line leaves no ticket; a run trying a busy Mac
# keeps its place, and is out of the line while its suite runs there. And of --hold: the
# command runs with the slot held and its own status, in any tree, a validation waiting
# meanwhile; nothing is pushed or posted; what it leaves behind holds nothing; a signal ends
# it, one that ignores SIGTERM too; its slot's holder goes as it ends, by a signal too; its
# command is ended at its limit, which is on the slot's record, by the process group its keeper
# kept, with the record gone or naming the keeper; a limit that is no time is refused; one a
# SIGKILL left running is an orphan the next run starts nothing beside, read so when ps cannot
# answer for it; a keeper whose start cannot be read starts nothing and ends on time; and its
# command has a simulator of its own, made from the pinned runtime and deleted as it ends, or
# nothing runs.
#
# And of the verdict a run says on the branch's open PR: one comment a run, its first line the
# githubpr channel's marker, a line for each suite; `failed` for a red commit origin never gets;
# `incomplete`, never `passed`, for a run whose suites passed and whose push or statuses did not
# land, for one that gave up waiting and for one a signal ended, in a suite or after them all, or cut off, each suite with no result saying
# so; a carry and a commit that needs no suite say it too; a branch with no PR, a fork's PR of the
# same branch name, a refusal before the suites and a hold say nothing; and a comment that fails
# or hangs changes no exit.
#
#   scripts/tests/validate-and-push-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/../.."
work="$(mktemp -d -t validate-and-push-test)"
# This Mac as the script names it in a status: in lower case, as ssh names a lent Mac.
this_mac="$(hostname -s | tr '[:upper:]' '[:lower:]')"
trap 'rm -rf "$work"' EXIT

# What a session running this may have set for its own run is not this test's: every case
# names what it means. A wait no case bounds is a minute, so a lock left held fails a case
# and does not hang the test.
unset TOPO_VALIDATE_SLOTS TOPO_VALIDATE_HOSTS TOPO_VALIDATE_HERE TOPO_VALIDATE_REPO TOPO_VALIDATE_CACHE TOPO_VALIDATE_LOGS POST_RETRY \
  FAKE_MIC FAKE_UNPREPARED FAKE_NO_WINDOW FAKE_CUT FAKE_HOLD_SILENT MIC_BEAT FAKE_DROP FAKE_CHECK_SEQ FAKE_CHECK_TIMES FAKE_SUITE_SLOW FAKE_LSTART FAKE_CHECK_SLOW FAKE_SUITES FAKE_HOLD FAKE_HOLD_SUITE FAKE_LEAVE FAKE_CHECK FAKE_CHECK_ONCE FAKE_LOST_IN FAKE_UNREACHABLE FAKE_POST FAKE_RUN FAKE_TEST_JOB \
  FAKE_SIM_RUNTIME FAKE_SIM_CREATE HOLD_SIM_BOUND FAKE_PS_HOME FAKE_PS_SILENT_PID FAKE_PS_NO_LISTING FAKE_PS_LISTING_FIRST \
  FAKE_PS_HIDE_ALL FAKE_PS_NO_START FAKE_PS_HIDE FAKE_PS_START_ONCE FAKE_PS_HIDE_HELD FAKE_PS_TURN
export LOCK_WAIT=60 LOCK_POLL=1
# A Mac with a way into its login session is not asked for it by a fake suite.
export TOPO_VALIDATE_SESSION_RUN=

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
g() { git -c user.name=t -c user.email=t@t "$@"; }

mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
case "$*" in
  "api --silent -X POST repos/samdu/topo/statuses/"*)
    [ "${FAKE_POST:-ok}" = ok ] || exit 1
    # Held at the post for as long as FAKE_POST_HOLD is there, and saying so once.
    if [ -n "${FAKE_POST_HOLD-}" ]; then
      : > "$FAKE_POST_HOLD.reached"
      while [ -e "$FAKE_POST_HOLD" ]; do perl -e "select(undef,undef,undef,0.1)"; done
    fi
    # What origin's branch held as the status was posted: GitHub refuses one for a commit it lacks.
    git ls-remote "$FAKE_ORIGIN" refs/heads/topic | cut -f1 >> "$GH_CALLS.origin"
    ;;
  "api repos/samdu/topo/actions/workflows/pr-validate.yaml/runs?head_sha="*)
    if [ -n "${FAKE_RUN_HOLD-}" ]; then
      : > "$FAKE_RUN_HOLD.reached"
      while [ -e "$FAKE_RUN_HOLD" ]; do perl -e "select(undef,undef,undef,0.1)"; done
    fi
    printf '%s\n' "${FAKE_RUN-}" ;;
  "api repos/samdu/topo/actions/runs/99/jobs?"*) printf '%s\n' "${FAKE_TEST_JOB-}" ;;
  "run rerun --repo samdu/topo --job 4242") ;;
  # A commit's statuses as GitHub's combined status (FAKE_STATUSES), through the script's --jq.
  "api repos/samdu/topo/commits/"*"/status?per_page=100 "*) [ "${FAKE_STATUS_READ-}" != fail ] || exit 1; none='{"statuses": []}'; jq -r "${@: -1}" <<<"${FAKE_STATUSES:-$none}" ;;
  # The branch's open PRs and a PR's comments as GitHub's JSON (FAKE_PRS, FAKE_COMMENTS), put
  # through the script's own --jq query, its last argument, as gh does.
  "pr list --repo samdu/topo --head topic --state open "*) [ "${FAKE_PR_LIST-}" != fail ] || exit 1; jq -r "${@: -1}" <<<"${FAKE_PRS:-[]}" ;;
  # What a run says on its PR, whole: each comment's body in $GH_CALLS.said, after a line of its own.
  "api --silent -X POST repos/samdu/topo/issues/"*"/comments -f body="*)
    [ "${FAKE_SAY-}" != fail ] || exit 1
    [ "${FAKE_SAY-}" != hang ] || exec perl -e "sleep 60"
    printf '=== %s\n%s\n' "$5" "${7#body=}" >> "$GH_CALLS.said" ;;
  "api --paginate repos/samdu/topo/issues/7/comments "*) [ "${FAKE_COMMENTS_READ-}" != fail ] || exit 1; jq -r "${@: -1}" <<<"${FAKE_COMMENTS:-[]}" ;;
  *) echo "unexpected gh call: $*" >&2; exit 64 ;;
esac
GH
chmod +x "$work/bin/gh"
# osascript, as the script asks it for this shell's microphone grant: FAKE_MIC, authorized (3)
# unless a case says otherwise.
printf '#!/bin/sh\necho "${FAKE_MIC:-3}"\n' > "$work/bin/osascript"
chmod +x "$work/bin/osascript"
# ssh [-o option]... <host> <command> — the command, in that host's scratch home.
cat > "$work/bin/ssh" <<'SSH'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in -o) shift 2 ;; -*) shift ;; *) break ;; esac; done
host="$1"; shift
echo "$host $*" >> "$SSH_CALLS"
[ "${FAKE_UNREACHABLE-}" != "$host" ] || exit 255
mkdir -p "$FAKE_HOSTS/$host"
cd "$FAKE_HOSTS/$host" || exit 255
# A connection that ends badly once the suite there has ended: what ran, and then ssh's own failure.
case "${FAKE_DROP-}:$*" in 1:"bash -s"*) HOME="$FAKE_HOSTS/$host" bash -c "$*"; exit 255 ;; esac
# A connection whose reader is gone from the start: every write there fails.
case "${FAKE_CUT-}:$*" in 1:"bash -s"*) HOME="$FAKE_HOSTS/$host" bash -c "$*" | true; exit 255 ;; esac
HOME="$FAKE_HOSTS/$host" exec bash -c "$*"
SSH
chmod +x "$work/bin/ssh"
# tmux new-window, as a lent Mac's topo-mic session takes the microphone part: its command run
# in the background, as a window of that session runs it, unless FAKE_NO_WINDOW. Each call logged.
cat > "$work/bin/tmux" <<'TMUX'
#!/usr/bin/env bash
echo "tmux $*" >> "$SSH_CALLS.tmux"
case "$1" in
  new-window)
    [ -z "${FAKE_NO_WINDOW-}" ] || { echo "can't find session: topo-mic" >&2; exit 1; }
    nohup bash -c "${@: -1}" > /dev/null 2>&1 &
    ;;
  *) exit 1 ;;
esac
TMUX
chmod +x "$work/bin/tmux"

# xcrun simctl, as a hold asks it: each device a file under FAKE_SIMS/devices named for its udid,
# holding its name, type and runtime, and every call noted in FAKE_SIMS/calls. The runtime the
# Mac has is FAKE_SIM_RUNTIME (the pin unless a case says otherwise); a create prints simctl's
# progress before the udid, and FAKE_SIM_CREATE fails it or hangs it.
cat > "$work/bin/xcrun" <<'XCRUN'
#!/usr/bin/env bash
[ "$1" = simctl ] || { echo "unexpected xcrun call: $*" >&2; exit 64; }
shift
mkdir -p "$FAKE_SIMS/devices"
echo "$*" >> "$FAKE_SIMS/calls"
case "$*" in
  "list devices available --json")
    printf '{"devices":{"%s":[{"name":"iPhone 17 Pro","udid":"11111111-1111-1111-1111-111111111111","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"},{"name":"iPhone 17","udid":"22222222-2222-2222-2222-222222222222","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}],"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[{"name":"iPhone 16","udid":"33333333-3333-3333-3333-333333333333","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-16"}]}}\n' "${FAKE_SIM_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-3}" ;;
  "list devices --json")
    if [ -n "${FAKE_SIM_LIST-}" ] && [ -e "$FAKE_SIM_LIST" ]; then
      case "$(cat "$FAKE_SIM_LIST")" in hang) exec /bin/sleep 600 ;; *) echo "CoreSimulatorService connection became invalid" >&2; exit 1 ;; esac
    fi
    cat "$FAKE_SIMS"/devices/* 2>/dev/null | jq -s '{devices: (group_by(.runtime) | map({key: .[0].runtime, value: map({name, udid, deviceTypeIdentifier: .type})}) | from_entries)}' ;;
  create\ *)
    case "${FAKE_SIM_CREATE-}" in fail) echo "An error was encountered processing the command" >&2; exit 1 ;; hang) exec /bin/sleep 600 ;; esac
    udid="$(uuidgen)"
    jq -n --arg n "$2" --arg u "$udid" --arg t "$3" --arg r "$4" '{name: $n, udid: $u, type: $t, runtime: $r}' > "$FAKE_SIMS/devices/$udid"
    echo "Creating $2 ... 50%"; echo "Created."; echo "$udid" ;;
  shutdown\ *) [ -z "${FAKE_SIM_SHUTDOWN_SLOW-}" ] || /bin/sleep "$FAKE_SIM_SHUTDOWN_SLOW" ;;
  delete\ *)
    case "${FAKE_SIM_DELETE-}" in fail) echo "Unable to delete a device in the current state" >&2; exit 1 ;; hang) exec /bin/sleep 600 ;; esac
    rm -f "$FAKE_SIMS/devices/$2" ;;
  *) echo "unexpected simctl call: $*" >&2; exit 64 ;;
esac
XCRUN
chmod +x "$work/bin/xcrun"
export FAKE_SIMS="$work/sims"
sims_left() { ls "$FAKE_SIMS/devices" 2>/dev/null | tr '\n' ' '; }
# The devices a hold made, by the name it gives them: topo-validate-hold-<its script's pid>.
sims_of() { grep -l "\"topo-validate-hold-$1\"" "$FAKE_SIMS"/devices/* 2>/dev/null | tr '\n' ' '; }

# ps as a case asks it to answer, each by a variable the case sets; with none, /bin/ps. With
# FAKE_PS_HOME set, only for a script whose HOME it is (a lent Mac's). Asked a process's start
# (`-o lstart= -p <pid>`): nothing at all with FAKE_PS_HIDE_ALL, while the file FAKE_PS_NO_START
# stands, for the pid in the file FAKE_PS_HIDE, for a held command (a process whose parent and
# grandparent are a hold's script: its keeper and the script), or once for each pid with
# FAKE_PS_START_ONCE (a directory); another's start for the pid in FAKE_PS_TURN (`<pid>`, or
# `<pid> missing` for none); FAKE_LSTART for any live pid. Asked anything of FAKE_PS_SILENT_PID:
# nothing. Asked for every process's arguments: nothing while the file FAKE_PS_NO_LISTING stands,
# or FAKE_PS_LISTING_FIRST and then more than a pipe holds.
mkdir -p "$work/psbin"
cat > "$work/psbin/ps" <<'PS'
#!/bin/sh
[ -z "${FAKE_PS_HOME-}" ] || [ "$HOME" = "$FAKE_PS_HOME" ] || exec /bin/ps "$@"
if [ -n "${FAKE_PS_SILENT_PID-}" ]; then case " $* " in *" -p $FAKE_PS_SILENT_PID "*) exit 1 ;; esac; fi
if [ "$*" = "-axww -o args=" ]; then
  [ -z "${FAKE_PS_NO_LISTING-}" ] || [ ! -e "$FAKE_PS_NO_LISTING" ] || exit 1
  if [ -n "${FAKE_PS_LISTING_FIRST-}" ]; then
    echo "$FAKE_PS_LISTING_FIRST"
    perl -e 'print "filler process number $_ with arguments enough to fill a pipe\n" for 1..200000'
    exit 0
  fi
fi
case " $* " in
  *" -o lstart= -p "*)
    for pid in "$@"; do :; done
    [ -z "${FAKE_PS_HIDE_ALL-}" ] || exit 1
    [ -z "${FAKE_PS_NO_START-}" ] || [ ! -e "$FAKE_PS_NO_START" ] || exit 1
    [ -z "${FAKE_PS_HIDE-}" ] || [ "$pid" != "$(cat "$FAKE_PS_HIDE" 2>/dev/null)" ] || exit 1
    if [ -n "${FAKE_PS_START_ONCE-}" ] && [ ! -e "$FAKE_PS_START_ONCE/asked.$pid" ]; then : > "$FAKE_PS_START_ONCE/asked.$pid"; exit 1; fi
    if [ -n "${FAKE_PS_HIDE_HELD-}" ]; then
      parent="$(/bin/ps -o ppid= -p "$pid" | tr -d ' ')"
      grand="$(/bin/ps -o ppid= -p "${parent:-0}" | tr -d ' ')"
      case "$(/bin/ps -o args= -p "${parent:-0}")" in *"validate-and-push.sh --hold"*)
        case "$(/bin/ps -o args= -p "${grand:-0}")" in *"validate-and-push.sh --hold"*) exit 1 ;; esac ;;
      esac
    fi
    if [ -n "${FAKE_PS_TURN-}" ] && [ -s "$FAKE_PS_TURN" ] && [ "$pid" = "$(cut -d' ' -f1 "$FAKE_PS_TURN")" ]; then
      [ "$(cut -s -d' ' -f2 "$FAKE_PS_TURN")" = missing ] || echo "Mon Jan  1 00:00:00 2001"
      exit 0
    fi
    if [ -n "${FAKE_LSTART-}" ]; then kill -0 "$pid" 2>/dev/null && echo "$FAKE_LSTART"; exit 0; fi
    ;;
esac
exec /bin/ps "$@"
PS
chmod +x "$work/psbin/ps"

# bounded <seconds> <command…> — the command in a process group of its own, which is killed
# whole past the bound: a keeper that hangs holding the output a case reads fails the case
# rather than the whole test.
bounded() {
  perl -e 'my $t = shift; my $p = fork // die "fork: $!\n";
    if (!$p) { setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127 }
    $SIG{ALRM} = sub { kill "KILL", -$p; exit 142 }; alarm $t;
    waitpid($p, 0); exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$@"
}

# The fake suite: records where it ran, then writes FAKE_SUITES' lines (`topo_unit=failure …`;
# a suite it does not name succeeded) unless FAKE_SUITES is `died`.
fake_suite='#!/usr/bin/env bash
results=""; suites=(); check=no
while [ $# -gt 0 ]; do
  case "$1" in --check) check=yes; shift ;; --lane) lane="$2"; shift 2 ;; --results) results="$2"; shift 2 ;; --cache) shift 2 ;; *) suites+=("$1"); shift ;; esac
done
if [ "$check" = yes ]; then
  echo "check ${suites[*]}" >> "$FAKE_RECORD.checks"
  [ -z "${FAKE_CHECK_TIMES-}" ] || perl -MTime::HiRes=time -e "printf q(%.2f), time; print qq(\\n)" >> "$FAKE_CHECK_TIMES"
  [ -z "${FAKE_CHECK_SLOW-}" ] || perl -e "select(undef,undef,undef,3)"
  [ -z "${FAKE_CHECK-}" ] || { echo "error: $FAKE_CHECK" >&2; exit 1; }
  # A Mac FAKE_UNPREPARED names is not prepared for the microphone part, as the real check exits 3.
  case " ${suites[*]} " in *" topo_ui:mic "*) case " ${FAKE_UNPREPARED-} " in *" ${HOME##*/} "*) echo "error: no tmux session topo-mic is running for t" >&2; exit 3 ;; esac ;; esac
  # One answer an ask, off the top of a file: a line is the reason for a refusal, "ok" a pass, and an
  # empty file a pass.
  if [ -n "${FAKE_CHECK_SEQ-}" ] && [ -s "$FAKE_CHECK_SEQ" ]; then
    answer="$(head -n 1 "$FAKE_CHECK_SEQ")"; tail -n +2 "$FAKE_CHECK_SEQ" > "$FAKE_CHECK_SEQ.next"; mv "$FAKE_CHECK_SEQ.next" "$FAKE_CHECK_SEQ"
    [ "$answer" = ok ] || { echo "error: $answer" >&2; exit 1; }
  fi
  # As the real check refuses a python3 that does not run: here, one in a directory named badbin.
  case "$(command -v python3)" in *badbin*) echo "error: python3 ($(command -v python3)) does not run." >&2; exit 1 ;; esac
  # Refused at the first ask alone, as a lid shut for a minute is.
  [ -z "${FAKE_CHECK_ONCE-}" ] || [ -e "$FAKE_CHECK_ONCE" ] || { : > "$FAKE_CHECK_ONCE"; echo "error: the lid is closed." >&2; exit 1; }
  exit 0
fi
echo $$ > "$results/mac-suite.pids"
: > "$results/suites.txt"   # as the suite itself starts its results afresh, each call
# A Mac that loses the suite partway: no result, in a checkout under the path named.
case "$(pwd -P)" in *"${FAKE_LOST_IN:-no such path}"*) exit 1 ;; esac
before="$(sed -n "s/^suites=//p" "$FAKE_RECORD" 2>/dev/null)"
{ echo "head=$(git rev-parse HEAD)"; echo "gitconfig=${GIT_CONFIG_GLOBAL-}"; echo "lane=$lane"; echo "suites=$before${before:+ }${suites[*]}"; echo "checkout=$(pwd -P)"; echo "files=$(ls | tr "\n" " ")"; echo "status=$(git status --porcelain | tr "\n" " ")"; } > "$FAKE_RECORD.new"
mv -f "$FAKE_RECORD.new" "$FAKE_RECORD"
[ "${FAKE_SUITES-}" != died ] || exit 1
# A suite that takes this many seconds.
[ -z "${FAKE_SUITE_SLOW-}" ] || perl -e "select(undef,undef,undef,$FAKE_SUITE_SLOW)"
# Left running after the suite, with whatever descriptors the suite was given.
[ -z "${FAKE_LEAVE-}" ] || { nohup perl -e "sleep 60" > /dev/null 2>&1 & echo $! > "$FAKE_LEAVE"; }
# Held in every suite, or in each FAKE_HOLD_SUITE names, for as long as the marker has its
# pid, two minutes at most: a case that failed before its `release` does not hold the test.
if [ "${FAKE_SUITES-}" = held ] && case " ${FAKE_HOLD_SUITE-} " in "  " | *" ${suites[0]} "*) true ;; *) false ;; esac; then
  echo $$ > "$FAKE_HOLD"
  [ -n "${FAKE_HOLD_SILENT-}" ] || echo "held: ${suites[*]}"
  held=0
  while [ -s "$FAKE_HOLD" ] && [ "$held" -lt 1200 ]; do perl -e "select(undef,undef,undef,0.1)"; held=$((held + 1)); done
fi
if [ "${FAKE_SUITES-}" = twice ]; then
  for suite in "${suites[@]}"; do echo "$suite=failure" >> "$results/suites.txt"; echo "$suite=success" >> "$results/suites.txt"; done
  exit 1
fi
status=0
for suite in "${suites[@]}"; do
  case " ${FAKE_SUITES-} " in *" $suite=failure "*) echo "Fake.swift:1:2: error: $suite does not compile"; echo "$suite=failure" >> "$results/suites.txt"; status=1 ;; *) echo "$suite=success" >> "$results/suites.txt" ;; esac
done
exit "$status"
'

# scratch <name> <changed path>... — origin with main, and a worktree on branch `topic` whose one
# commit adds the paths. Sets $repo, $sha.
scratch() {
  local name="$1" path; shift
  repo="$work/$name/repo"
  mkdir -p "$repo/scripts" "$repo/.github/workflows"
  cp "$root/scripts/validate-and-push.sh" "$root/scripts/ci-select-suites.sh" "$root/scripts/ci-select-lane.sh" "$repo/scripts/"
  cp "$root/.github/workflows/pr-validate.yaml" "$repo/.github/workflows/"
  # The app path most cases change, Apps/Client/SettingsView.swift, on the press path too, so a
  # case's topo_ui takes its microphone part as every topo_ui did before the list; a case that
  # wants the quiet part alone changes a path off it (Apps/Client/Quiet.swift).
  perl -0pi -e 's/(\n( +)PRESS_PATHS: \|\n)/$1$2  Apps\/Client\/SettingsView.swift\n/' "$repo/.github/workflows/pr-validate.yaml"
  printf '%s' "$fake_suite" > "$repo/scripts/mac-suite.sh"
  chmod +x "$repo/scripts/mac-suite.sh"
  git -C "$repo" init -q -b main
  git -C "$repo" config core.hooksPath /dev/null
  g -C "$repo" add -A && g -C "$repo" commit -qm base
  git init -q --bare "$work/$name/origin.git"
  git -C "$repo" remote add origin "$work/$name/origin.git"
  git -C "$repo" push -q origin main
  git -C "$repo" checkout -q -b topic
  for path in "$@"; do mkdir -p "$repo/$(dirname "$path")"; echo x > "$repo/$path"; done
  g -C "$repo" add -A && g -C "$repo" commit -qm change
  sha="$(git -C "$repo" rev-parse HEAD)"
  : > "$work/$name/gh.calls"
  : > "$work/$name/gh.calls.origin"
  : > "$work/$name/ssh.calls"
  export GH_CALLS="$work/$name/gh.calls" FAKE_ORIGIN="$work/$name/origin.git" FAKE_RECORD="$work/$name/record" \
    TOPO_VALIDATE_CACHE="$work/$name/cache" TOPO_VALIDATE_LOGS="$work/$name/logs" \
    SSH_CALLS="$work/$name/ssh.calls" FAKE_HOSTS="$work/$name/hosts"
}
# sibling <name> <branch> <changed path>... — a second worktree of $repo, on a branch of its own
# from main with one commit adding the paths: another session's, on the same Mac. Sets $other.
sibling() {
  local name="$1" branch="$2" path; shift 2
  other="$work/$name/$branch"
  git -C "$repo" worktree add -q -b "$branch" "$other" main
  for path in "$@"; do mkdir -p "$other/$(dirname "$path")"; echo x > "$other/$path"; done
  g -C "$other" add -A && g -C "$other" commit -qm change
}
# begin <directory> <record> <marker> [VAR=value...] — a run of the script there in the
# background, held in its suite (FAKE_HOLD_SUITE, or every one) until `release`. Its pid in $run.
begin() {
  local at="$1" record="$2" marker="$3"; shift 3
  : > "$marker"
  (cd "$at" && exec env PATH="$work/bin:$PATH" FAKE_SUITES=held FAKE_RECORD="$record" FAKE_HOLD="$marker" "$@" scripts/validate-and-push.sh > "$record.out" 2>&1) &
  run=$!
  for _ in $(seq 300); do [ -s "$marker" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
  [ -s "$marker" ] || fail "a run in $at never reached the suite it was to be held in: $(cat "$record.out")"
}
release() { : > "$1"; }
# validate [args] — runs the script in $repo; its output in $out, its exit in $status, and what
# its suites recorded in place of any earlier run's.
validate() {
  rm -f "$FAKE_RECORD"
  out="$(cd "$repo" && PATH="$work/bin:$PATH" scripts/validate-and-push.sh "$@" 2>&1)" && status=0 || status=$?
}
origin_head() { git -C "$repo" ls-remote origin refs/heads/topic | cut -f1; }
posted() { sed -n "s|^api --silent -X POST repos/samdu/topo/statuses/$sha -f context=\([^ ]*\) -f state=\([^ ]*\) .*|\1=\2|p" "$GH_CALLS" | tr '\n' ' '; }
posts_elsewhere() { grep 'statuses/' "$GH_CALLS" | grep -vc "statuses/$sha "; }
recorded() { sed -n "s/^$1=//p" "$FAKE_RECORD" 2>/dev/null; }
is() {  # is <case> <got> <want>; appends $out, which lib.sh's does not
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: got '$2', wanted '$3': $out"; fi
}

# listed <pattern> — whether a process of this Mac has it in its arguments. The listing is read
# whole and counted, as the script's own `going` does: a grep that left at its first match can end
# what writes to it with SIGPIPE, which pipefail reads as no match, and a wait on it then runs out
# its bound with the process there.
listed() { [ "$(ps -axww -o args= | grep -v grep | grep -c -e "$1")" -gt 0 ]; }

# A documentation change: no suite, pushed, no status.
scratch docs docs/design.md
validate
is "docs: exits 0" "$status" 0
is "docs: pushed" "$(origin_head)" "$sha"
is "docs: no suite ran" "$(recorded head)" ""
is "docs: no gh call but the PR's state and the look for a red test job" "$(grep -vcE 'actions/workflows|^pr list ' "$GH_CALLS")" 0

# A head whose tree differs from the branch's green head only where no suite looks: main
# moved on in documentation and the branch merged it. Nothing runs, and each success the green
# head has is posted to the new one, carried; anything short of that runs the suites.
st() { printf '{"context":"local/%s","state":"%s","description":"%s passed, %s lane, 3 min on h; logs x"}' "$1" "$2" "$1" "$3"; }
# A green head's statuses, with the microphone part's beside them unless NO_MIC is set: the
# fixture's app path is on the press path, so a carry of topo_ui wants local/mic too.
mic_st='{"context":"local/mic","state":"success","description":"the microphone part passed on h; logs x"}'
statuses() { local IFS=,; if [ -n "${NO_MIC-}" ]; then printf '{"statuses":[%s]}' "$*"; else printf '{"statuses":[%s]}' "$*,$mic_st"; fi; }
merge_docs() {  # main gains a documentation commit, which the branch merges; $sha is the merge
  local main_wt="$work/$1/main"
  [ -d "$main_wt" ] || git -C "$repo" worktree add -q "$main_wt" main
  git -C "$main_wt" pull -q --ff-only origin main 2>/dev/null || true
  mkdir -p "$main_wt/docs"; echo "$RANDOM" >> "$main_wt/docs/testing.md"
  g -C "$main_wt" add -A && g -C "$main_wt" commit -qm docs && git -C "$main_wt" push -q origin main
  g -C "$repo" merge -q --no-edit main
  sha="$(git -C "$repo" rev-parse HEAD)"
}
scratch carry Apps/Client/SettingsView.swift
validate
is "carry: the branch's first head runs its suites and is pushed" "$status:$(origin_head)" "0:$sha"
green="$sha"
export FAKE_STATUSES="$(statuses "$(st topo_unit success fast)" "$(st topo_ui success fast)" "$(st others success fast)")"
merge_docs carry
# With the microphone not granted, which a carry never asks after, and no slot made beforehand.
rm -rf "$TOPO_VALIDATE_CACHE/slots"
FAKE_MIC=0 validate
is "carry: exits 0" "$status" 0
is "carry: no suite ran" "$(recorded head)" ""
is "carry: pushed" "$(origin_head)" "$sha"
is "carry: each success posted to the new head" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
is "carry: the green head's statuses were read" "$(grep -c "commits/$green/status" "$GH_CALLS")" 1
is "carry: each status says what it carries, by its whole sha" "$(grep "statuses/$sha " "$GH_CALLS" | grep -c "carried from $green$")" 4
case "$out" in *"carry: ${sha:0:7} differs from ${green:0:7}"*) ok "carry: says so" ;; *) fail "carry: $out" ;; esac
is "carry: no status names logs, which no run here made" "$(grep "statuses/$sha " "$GH_CALLS" | grep -c " logs ")" 0
[ ! -e "$TOPO_VALIDATE_CACHE/slots" ] && ok "carry: no slot is made" || fail "carry: a slot was made: $out"
# A carry of a carry: the statuses the carry posted are the green head's.
carried_statuses() {  # the statuses posted to $sha, as GitHub's combined status
  sed -n "s|^api --silent -X POST repos/samdu/topo/statuses/$sha -f context=\([^ ]*\) -f state=\([^ ]*\) -f description=\(.*\)$|\1\t\2\t\3|p" "$GH_CALLS" \
    | jq -R -s -c '{statuses: [split("\n")[] | select(length > 0) | split("\t") | {context: .[0], state: .[1], description: .[2]}]}'
}
export FAKE_STATUSES="$(carried_statuses)"
green="$sha"
merge_docs carry
: > "$GH_CALLS"
validate
is "carry of a carry: no suite ran" "$status:$(recorded head)" "0:"
is "carry of a carry: carried from the carry" "$(grep "statuses/$sha " "$GH_CALLS" | grep -c "carried from $green$")" 4
# Already pushed: the green head is the commit's first parent.
: > "$GH_CALLS"
validate
is "carry, already pushed: no suite ran" "$status:$(recorded head)" "0:"
is "carry, already pushed: the first parent's statuses were read" "$(grep -c "commits/$(git -C "$repo" rev-parse "$sha^1")/status" "$GH_CALLS")" 1
# The same tree as the green head: carried.
green="$sha"
g -C "$repo" commit -q --allow-empty -m nothing; sha="$(git -C "$repo" rev-parse HEAD)"
validate
is "carry, the same tree: no suite ran" "$status:$(recorded head)" "0:"
is "carry, the same tree: carried" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
# Full-lane successes serve the fast lane.
export FAKE_STATUSES="$(statuses "$(st topo_unit success full)" "$(st topo_ui success full)" "$(st others success full)")"
merge_docs carry
validate
is "carry, full-lane successes on the fast lane: no suite ran" "$status:$(recorded head)" "0:"
# --lane: the suites run.
export FAKE_STATUSES="$(statuses "$(st topo_unit success fast)" "$(st topo_ui success fast)" "$(st others success fast)")"
merge_docs carry
validate --lane fast
is "carry, --lane named: the suites run" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
green="$sha"
# Origin's branch head unread at the carry, the second read of it: the suites run.
mkdir -p "$work/lsfail"
printf '#!/bin/sh\nif [ "$1" = ls-remote ]; then n=$(($(cat "%s/lsfail/n" 2>/dev/null || echo 0) + 1)); echo $n > "%s/lsfail/n"; [ "$n" != 2 ] || exit 128; fi\nexec %s "$@"\n' "$work" "$work" "$(command -v git)" > "$work/lsfail/git"
chmod +x "$work/lsfail/git"
merge_docs carry
rm -f "$work/lsfail/n"
PATH="$work/lsfail:$PATH" validate
is "origin's branch head unread at the carry: the suites run" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
green="$sha"
# A suite red, or missing, on the green head: the suites run.
export FAKE_STATUSES="$(statuses "$(st topo_unit success fast)" "$(st topo_ui failure fast)" "$(st others success fast)")"
merge_docs carry
validate
is "a suite red on the green head: the suites run" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
green="$sha"
export FAKE_STATUSES="$(statuses "$(st topo_unit success fast)" "$(st others success fast)")"
merge_docs carry
validate
is "a suite missing on the green head: the suites run" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
# Its statuses unread: the suites run.
export FAKE_STATUSES="$(statuses "$(st topo_unit success fast)" "$(st topo_ui success fast)" "$(st others success fast)")"
merge_docs carry
FAKE_STATUS_READ=fail validate
is "the green head's statuses unread: the suites run" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
# --suites: they run.
merge_docs carry
validate --suites topo_unit
is "carry, --suites named: they run" "$status:$(recorded suites)" "0:topo_unit"
# A code change since the green head, beside the documentation: the suites run, and nothing
# about the green head is asked.
merge_docs carry
echo y >> "$repo/Apps/Client/SettingsView.swift"; g -C "$repo" commit -qam code; sha="$(git -C "$repo" rev-parse HEAD)"
: > "$GH_CALLS"
validate
is "code since the green head: the suites run" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
is "code since the green head: its statuses are not asked for" "$(grep -c '/status?' "$GH_CALLS")" 0
# A green head that is not an ancestor: the suites run, though the trees are the same.
export FAKE_STATUSES="$(statuses "$(st topo_unit success fast)" "$(st topo_ui success fast)" "$(st others success fast)")"
green="$(origin_head)"
sha="$(git -C "$repo" commit-tree "$green^{tree}" -p "$green^" -m beside)"
g -C "$repo" reset -q --hard "$sha"
validate
is "a green head that is no ancestor: the suites run" "$(recorded suites)" "topo_unit topo_ui others"
g -C "$repo" reset -q --hard "$green"; sha="$green"
# The full lane: a green head on the fast lane serves it not, nor one with no real ear beside
# topo_ui; one on the full lane with it does, and the real ear is carried with topo_ui.
scratch carryvoice Apps/Client/Ear.swift
validate
is "carry, voice: the first head runs on the full lane" "$status:$(recorded lane)" "0:full"
for case in fast "full no-ear" "full ear"; do
  set -- $case
  ear=""; [ "${2-}" != ear ] || ear=',{"context":"local/real_ear","state":"success","description":"Parakeet heard the fixture on h; logs x"}'
  export FAKE_STATUSES="$(statuses "$(st topo_unit success "$1")" "$(st topo_ui success "$1")" "$(st others success "$1")")"
  FAKE_STATUSES="${FAKE_STATUSES%]\}}$ear]}"
  merge_docs carryvoice
  validate
  case "$case" in
    "full ear")
      is "carry, full lane with the real ear: no suite ran" "$status:$(recorded head)" "0:"
      is "carry, full lane with the real ear: it is carried too" "$(posted)" "local/topo_unit=success local/topo_ui=success local/real_ear=success local/mic=success local/others=success " ;;
    *) is "carry, full lane wanted, green head $case: the suites run" "$status:$(recorded lane)" "0:full" ;;
  esac
done
unset FAKE_STATUSES
# A green head whose topo_ui ran without its microphone part (no local/mic: its quiet part, or a
# head from before the status) carries nothing to a head that needs the part: the suites run.
scratch carry-nomic Apps/Client/SettingsView.swift
validate
export NO_MIC=1 FAKE_STATUSES="$(NO_MIC=1 statuses "$(st topo_unit success fast)" "$(st topo_ui success fast)" "$(st others success fast)")"
merge_docs carry-nomic
validate
is "carry, no local/mic on the green head: the suites run" "$status:$(recorded head)" "0:$sha"
unset NO_MIC FAKE_STATUSES

# The commit's own yq fetcher is run with the validation's cache, and what it prints is the selector's
# YQ; a fetcher that fails gives the selector none. The commit's selector here says which it saw.
for fetched in yes no; do
  scratch "yq-$fetched" docs/yq.md
  if [ "$fetched" = yes ]; then
    printf '#!/usr/bin/env bash\necho "$1" > "%s"\necho /fetched/yq\n' "$work/yq-$fetched/fetch.arg" > "$repo/scripts/fetch-yq.sh"
  else
    printf '#!/usr/bin/env bash\necho "$1" > "%s"\nexit 1\n' "$work/yq-$fetched/fetch.arg" > "$repo/scripts/fetch-yq.sh"
  fi
  printf '#!/usr/bin/env bash\nif [ "$YQ" = /fetched/yq ]; then printf "topo_unit=false\\ntopo_ui=false\\nothers=false\\nscripts=true\\nreason=yq\\n"; else printf "topo_unit=false\\ntopo_ui=false\\nothers=true\\nscripts=false\\nreason=no yq\\n"; fi\n' > "$repo/scripts/ci-select-suites.sh"
  g -C "$repo" add -A && g -C "$repo" commit -qm yq
  sha="$(git -C "$repo" rev-parse HEAD)"
  validate
  is "yq ($fetched): the commit's fetcher is given the validation's cache" "$(cat "$work/yq-$fetched/fetch.arg" 2>/dev/null)" "$TOPO_VALIDATE_CACHE/yq"
  case "$fetched" in
    yes) is "yq fetched: the selector is given it" "$status:$(recorded suites)" "0:scripts" ;;
    no) is "yq not fetched: the selector is given none" "$status:$(recorded suites)" "0:others"
        grep -q 'yq could not be fetched' <<<"$out" && ok "yq not fetched: said" || fail "yq not fetched: no warning: $out" ;;
  esac
done

# An app change off the voice path: every suite, the fast lane, at the commit and nothing else.
scratch app Apps/Client/SettingsView.swift
echo dirty > "$repo/Apps/Client/SettingsView.swift"
echo stray > "$repo/Untracked.swift"
# Selectors edited and not committed, which would choose no suite and the fast lane for anything.
printf '#!/usr/bin/env bash\nprintf "topo_unit=false\\ntopo_ui=false\\nothers=false\\nreason=edited\\n"\n' > "$repo/scripts/ci-select-suites.sh"
printf '#!/usr/bin/env bash\necho lane=full\n' > "$repo/scripts/ci-select-lane.sh"
validate
is "app: exits 0" "$status" 0
is "app: the suite ran at the commit" "$(recorded head)" "$sha"
is "app: every suite, in order" "$(recorded suites)" "topo_unit topo_ui others"
is "app: the fast lane" "$(recorded lane)" fast
is "app: the validation worktree is clean" "$(recorded status)" ""
case " $(recorded files)" in *" Untracked.swift "*) fail "app: the untracked file reached the validation worktree" ;; *) ok "app: no untracked file from the engineer's worktree" ;; esac
is "app: the engineer's uncommitted change is left alone" "$(cat "$repo/Apps/Client/SettingsView.swift")" dirty
grep -q 'uncommitted changes or untracked files' <<<"$out" && ok "app: the uncommitted change is said" || fail "app: no warning: $out"
is "app: pushed the commit" "$(origin_head)" "$sha"
is "app: one success per suite, on the commit, and no real ear" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
is "app: no status on another commit" "$(posts_elsewhere)" 0
is "app: no other Mac is asked anything" "$(wc -l < "$SSH_CALLS" | tr -d ' ')" 0
is "app: origin's branch was at the commit as each status was posted" "$(sort -u "$GH_CALLS.origin")" "$sha"
[ -d "$TOPO_VALIDATE_LOGS/$sha" ] && ok "app: the logs are kept under the commit" || fail "app: no $TOPO_VALIDATE_LOGS/$sha"
is "app: no suite's or slot's holder is left behind it" "$(cd "$TOPO_VALIDATE_CACHE" && ls -1 suite-*.holder slots/*/holder 2>/dev/null)" ""
# A second commit reuses the worktree, at the new commit.
git -C "$repo" checkout -q -- Apps/Client/SettingsView.swift
echo y > "$repo/Apps/Client/Other.swift"; g -C "$repo" add Apps; g -C "$repo" commit -qm more
sha="$(git -C "$repo" rev-parse HEAD)"
validate
is "app, second commit: the suite ran at the new commit" "$(recorded head)" "$sha"
is "app, second commit: pushed" "$(origin_head)" "$sha"

# A shell with no microphone grant, as one started over ssh: a run with topo_ui exits 2 at
# once, saying why and where to start it, and waits for nothing, runs nothing and pushes and
# posts nothing; a run without topo_ui is not asked.
scratch no-mic Apps/Client/SettingsView.swift
FAKE_MIC=0 LOCK_WAIT=0 validate
is "no microphone grant: exits 2" "$status" 2
case "$out" in *"no microphone grant (auth=0)"*"buddy's tmux server"*"tmux -N new-session -d -s validate-"*"docs/testing.md"*) ok "no microphone grant: the cause and the fix are said" ;; *) fail "no microphone grant: $out" ;; esac
# The recipe's -N: with no server on the socket (one that ended after any check), new-session
# fails and starts none, so a run is never begun on a server ssh made.
# Each on a socket of this test's own, with no configuration read; and beside a server that
# is running, the same recipe makes its session, so the refusal above is -N's and not a
# tmux that cannot run it.
if ! command -v tmux > /dev/null; then
  echo "SKIP the recipe's -N: no tmux on this Mac's PATH, so the recipe is not tried here"
else
  tmux_sock="$work/tmux-none"
  if tmux -f /dev/null -N -S "$tmux_sock" new-session -d -s validate-probe true 2> "$work/tmux-none.err"; then
    fail "the recipe's -N: new-session started a server"; tmux -S "$tmux_sock" kill-server 2>/dev/null
  elif [ -e "$tmux_sock" ]; then fail "the recipe's -N: a socket was made"
  else
    case "$(cat "$work/tmux-none.err")" in
      "error connecting to $tmux_sock (No such file or directory)") ok "the recipe's -N: with no server, new-session fails for want of one and starts none" ;;
      *) fail "the recipe's -N: new-session failed for another reason: $(cat "$work/tmux-none.err")" ;;
    esac
  fi
  tmux_live="$work/tmux-live"
  tmux -f /dev/null -S "$tmux_live" new-session -d -s standing "sleep 60"
  if tmux -f /dev/null -N -S "$tmux_live" new-session -d -s validate-probe "sleep 60" 2> "$work/tmux-live.err" \
    && tmux -S "$tmux_live" has-session -t =validate-probe 2>/dev/null; then
    ok "the recipe's -N: beside a running server, new-session makes the session"
  else fail "the recipe's -N: beside a running server, no session: $(cat "$work/tmux-live.err")"; fi
  tmux -S "$tmux_live" kill-server 2>/dev/null
fi
is "no microphone grant: no suite ran" "$(recorded suites)" ""
is "no microphone grant: nothing pushed" "$(origin_head)" ""
is "no microphone grant: no status" "$(posted)" ""
is "no microphone grant: no place taken in the line" "$(ls -A "$TOPO_VALIDATE_CACHE/queue" 2>/dev/null)" ""
FAKE_MIC=0 validate --suites others
is "no microphone grant, no topo_ui: exits 0" "$status" 0
is "no microphone grant, no topo_ui: its suite ran" "$(recorded suites)" "others"
# topo_ui without its microphone part asks after no grant: the quiet part runs, here.
scratch no-mic-quiet Apps/Client/Quiet.swift
FAKE_MIC=0 validate
is "no microphone grant, quiet part alone: exits 0" "$status" 0
is "no microphone grant, quiet part alone: the quiet part ran" "$(recorded suites)" "topo_unit topo_ui:quiet others"
is "no microphone grant, quiet part alone: no local/mic" "$(posted)" "local/topo_unit=success local/topo_ui=success local/others=success "

# The voice path: the full lane, and the real ear's status beside a green topo_ui.
scratch voice Apps/Client/Ear.swift
validate
is "voice: the full lane" "$(recorded lane)" full
is "voice: the real ear is posted" "$(posted)" "local/topo_unit=success local/topo_ui=success local/real_ear=success local/mic=success local/others=success "
scratch voice-red Apps/Client/Ear.swift
git -C "$repo" push -q origin topic
FAKE_SUITES="topo_ui=failure" validate
is "voice, topo_ui red on a pushed head: exits 1" "$status" 1
is "voice, topo_ui red: failure for it, no real ear" "$(posted)" "local/topo_unit=success local/topo_ui=failure local/others=success "

# The hub: `others` alone.
scratch hub Apps/TopoHub/HubApp.swift
validate
is "hub: others alone" "$(recorded suites)" others
is "hub: one status" "$(posted)" "local/others=success "
# The harness alone: the scripts' tests, one status, and no other suite.
scratch harness scripts/janitor.py scripts/tests/janitor_test.py
validate
is "harness: exits 0" "$status" 0
is "harness: scripts alone" "$(recorded suites)" scripts
is "harness: one status" "$(posted)" "local/scripts=success "
is "harness: pushed" "$(origin_head)" "$sha"
scratch harness-red scripts/janitor.py
FAKE_SUITES="scripts=failure" validate
is "harness, red: exits 1" "$status" 1
is "harness, red: nothing pushed" "$(origin_head)" ""
# Beside a change `others` covers, `others` runs the scripts' tests: one suite, one status.
scratch harness-link scripts/janitor.py Apps/TopoHub/HubModel.swift
validate
is "harness beside the hub: others alone" "$(recorded suites)" others
is "harness beside the hub: one status" "$(posted)" "local/others=success "
validate --suites all
is "--suites all: the three that cover the product" "$(recorded suites)" "topo_unit topo_ui others"
# Off both lists, --lane full and --suites naming topo_ui each run it whole, its microphone part in.
scratch quiet-override Apps/Client/Quiet.swift
validate --lane full
is "off both lists, --lane full: topo_ui whole" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
is "off both lists, --lane full: the real ear and the microphone part posted" "$(posted)" "local/topo_unit=success local/topo_ui=success local/real_ear=success local/mic=success local/others=success "
validate --suites topo_ui
is "off both lists, --suites topo_ui: topo_ui whole" "$status:$(recorded suites)" "0:topo_ui"
validate --suites scripts
is "--suites scripts: the scripts' tests alone" "$(recorded suites)" scripts
# launch, which no path selects: run when named, its own status, and never by `all` (above).
scratch launch Apps/Client/Quiet.swift
validate --suites "launch topo_unit"
is "--suites launch: it runs, in the order asked for" "$status:$(recorded suites)" "0:launch topo_unit"
is "--suites launch: its own status" "$(posted)" "local/launch=success local/topo_unit=success "
FAKE_MIC=0 validate --suites launch
is "--suites launch: no microphone grant asked for" "$status:$(recorded suites)" "0:launch"
# --suites and --lane override the choice.
scratch override Apps/TopoHub/HubApp.swift
validate --suites "topo_ui others" --lane full
is "override: the suites asked for" "$(recorded suites)" "topo_ui others"
is "override: the lane asked for" "$(recorded lane)" full
validate --suites bogus
is "override: a suite that does not exist exits 2" "$status" 2

# A red suite on a commit origin does not have: nothing pushed, nothing posted.
scratch red Apps/Client/SettingsView.swift
FAKE_SUITES="others=failure" validate
is "red: exits 1" "$status" 1
is "red: nothing pushed" "$(origin_head)" ""
is "red: nothing posted" "$(grep -c 'statuses/' "$GH_CALLS")" 0
grep -q 'RED at .*: others' <<<"$out" && ok "red: names the suite" || fail "red: $out"
grep -qx 'Fake.swift:1:2: error: others does not compile' <<<"$out" && ok "red: the compiler's error is in the summary" || fail "red: no compiler error in the summary: $out"
# A suite that died without a result is every suite red.
scratch died Apps/Client/SettingsView.swift
git -C "$repo" push -q origin topic
FAKE_SUITES=died validate
is "died: exits 1" "$status" 1
is "died: every suite failed" "$(posted)" "local/topo_unit=failure local/topo_ui=failure local/others=failure "

# --no-push: only for a commit origin's branch is at, decided before any suite runs.
scratch nopush Apps/Client/SettingsView.swift
validate --no-push
is "--no-push, origin behind: exits 2" "$status" 2
is "--no-push, origin behind: no suite ran" "$(recorded head)" ""
git -C "$repo" push -q origin topic
validate --no-push
is "--no-push, origin at the commit: exits 0" "$status" 0
is "--no-push, origin at the commit: posted" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "

# A push origin refuses (its branch moved on) posts nothing.
scratch refused Apps/Client/SettingsView.swift
git clone -q "$work/refused/origin.git" "$work/refused/other"
git -C "$work/refused/other" config core.hooksPath /dev/null
g -C "$work/refused/other" checkout -q -b topic && echo z > "$work/refused/other/z" && g -C "$work/refused/other" add -A \
  && g -C "$work/refused/other" commit -qm theirs && git -C "$work/refused/other" push -q origin topic
validate
is "refused push: exits 2" "$status" 2
is "refused push: nothing posted" "$(grep -c 'statuses/' "$GH_CALLS")" 0
grep -q 'does not carry' <<<"$out" && ! grep -q 'try 1 of 3' <<<"$out" && ok "refused push: not tried again, saying why" || fail "refused push: $out"

# A push GitHub fails and then takes (a 500): tried again, pushed and posted.
scratch flaky Apps/TopoHub/HubModel.swift
mkdir -p "$work/flaky/origin.git/hooks"
printf '#!/bin/sh\nn=$(cat "$0.count" 2>/dev/null || echo 0); echo $((n + 1)) > "$0.count"\n[ "$n" -ge 1 ] || { echo "HTTP 500" >&2; exit 1; }\n' > "$work/flaky/origin.git/hooks/pre-receive"
chmod +x "$work/flaky/origin.git/hooks/pre-receive"
git -C "$work/flaky/origin.git" config core.hooksPath "$work/flaky/origin.git/hooks"
POST_RETRY=0 validate
is "a push that fails once: exits 0" "$status" 0
is "a push that fails once: pushed" "$(origin_head)" "$sha"
is "a push that fails once: tried twice" "$(cat "$work/flaky/origin.git/hooks/pre-receive.count")" 2
is "a push that fails once: posted" "$(posted)" "local/others=success "

# A push that never lands: three tries, nothing posted, and it says the suites passed.
scratch downpush Apps/TopoHub/HubModel.swift
mkdir -p "$work/downpush/origin.git/hooks"
printf '#!/bin/sh\nn=$(cat "$0.count" 2>/dev/null || echo 0); echo $((n + 1)) > "$0.count"; exit 1\n' > "$work/downpush/origin.git/hooks/pre-receive"
chmod +x "$work/downpush/origin.git/hooks/pre-receive"
git -C "$work/downpush/origin.git" config core.hooksPath "$work/downpush/origin.git/hooks"
POST_RETRY=0 validate
is "a push that never lands: exits 2" "$status" 2
is "a push that never lands: tried three times" "$(cat "$work/downpush/origin.git/hooks/pre-receive.count")" 3
is "a push that never lands: nothing posted" "$(grep -c 'statuses/' "$GH_CALLS")" 0
grep -q 'The suites passed' <<<"$out" && ok "a push that never lands: says the suites passed" || fail "a push that never lands: $out"

# A push that lands and still answers with a failure (a connection dropped after the ref
# moved): origin is at the commit, so it counts as pushed, is not tried again, and is posted.
scratch landed Apps/TopoHub/HubModel.swift
mkdir -p "$work/landed/bin"
real_git="$(command -v git)"
printf '#!/bin/sh\n"%s" "$@"; rc=$?\ncase "$1" in push) echo push >> "%s"; exit 1 ;; esac\nexit $rc\n' "$real_git" "$work/landed/pushes" > "$work/landed/bin/git"
chmod +x "$work/landed/bin/git"
PATH="$work/landed/bin:$PATH" POST_RETRY=0 validate
is "a push that lands but fails: exits 0" "$status" 0
is "a push that lands but fails: pushed" "$(origin_head)" "$sha"
is "a push that lands but fails: tried once" "$(wc -l < "$work/landed/pushes" | tr -d ' ')" 1
is "a push that lands but fails: posted" "$(posted)" "local/others=success "
grep -q "answered with a failure, and origin's topic is at it" <<<"$out" && ok "a push that lands but fails: it is said" || fail "a push that lands but fails: $out"

# The backoff between tries is the try times POST_RETRY: a sleep that records, in place of
# the one that waits.
mkdir -p "$work/sleeps"
printf '#!/bin/sh\necho "$*" >> "$SLEEPS"\n' > "$work/sleeps/sleep"; chmod +x "$work/sleeps/sleep"
scratch backoff-push Apps/TopoHub/HubModel.swift
mkdir -p "$work/backoff-push/origin.git/hooks"
printf '#!/bin/sh\nexit 1\n' > "$work/backoff-push/origin.git/hooks/pre-receive"
chmod +x "$work/backoff-push/origin.git/hooks/pre-receive"
git -C "$work/backoff-push/origin.git" config core.hooksPath "$work/backoff-push/origin.git/hooks"
SLEEPS="$work/backoff-push/sleeps" PATH="$work/sleeps:$PATH" POST_RETRY=5 validate
is "a push that never lands, backing off: exits 2" "$status" 2
is "a push that never lands, backing off: 5 s, then 10, and none after the third" "$(tr '\n' ' ' < "$work/backoff-push/sleeps" 2>/dev/null)" "5 10 "
grep -q 'trying again in 5 s' <<<"$out" && grep -q 'trying again in 10 s' <<<"$out" && ok "a push that never lands, backing off: each wait is said" || fail "a push backing off: $out"
scratch backoff-post Apps/TopoHub/HubModel.swift
SLEEPS="$work/backoff-post/sleeps" PATH="$work/sleeps:$PATH" FAKE_POST=fail POST_RETRY=5 validate
is "a status never posted, backing off: exits 2" "$status" 2
is "a status never posted, backing off: 5 s, 10, then 15" "$(tr '\n' ' ' < "$work/backoff-post/sleeps" 2>/dev/null)" "5 10 15 "

# A ready PR whose newest verdict read an earlier head: refused before any suite runs, unless
# --after-verdict says the push is meant. A draft, or a ready PR with no verdict yet, pushes.
# comments <login> <body> [<login> <body>...] — a PR's comments, oldest first, as GitHub's JSON.
comments() { local out="[]"; while [ $# -gt 1 ]; do out="$(jq -c --arg l "$1" --arg b "$2" '. + [{user: {login: $l}, body: $b}]' <<<"$out")"; shift 2; done; echo "$out"; }
bot="github-actions[bot]"
verdict() { printf '<!-- agent-review: codex -->\n<!-- agent-review-sha: %s -->\n%s' "$1" "${2:-### Codex review}"; }
ready_pr='[{"number": 7, "isDraft": false}]'
scratch ready Apps/TopoHub/HubModel.swift
FAKE_PRS="$ready_pr" FAKE_COMMENTS="$(comments "$bot" "$(verdict 1111111aaaa old)" "$bot" "$(verdict 2222222bbbb)" samdu "$(verdict 3333333cccc 'a person quoting a header, newest')")" validate
is "ready, a verdict stands: exits 2" "$status" 2
is "ready, a verdict stands: no suite ran" "$(recorded suites)" ""
is "ready, a verdict stands: nothing pushed" "$(origin_head)" ""
grep -q 'newest Codex verdict read 2222222' <<<"$out" && grep -q -- '--after-verdict' <<<"$out" && ok "ready, a verdict stands: names the newest verdict's head and the flag, not a person's comment" || fail "ready, a verdict stands: $out"
# A finding that quotes the commit being pushed as a marker is the finding's: the verdict's head is its second line.
FAKE_PRS="$ready_pr" FAKE_COMMENTS="$(comments "$bot" "$(verdict 2222222bbbb "- [P1] the body carried <!-- agent-review-sha: $sha -->")")" validate
is "a verdict quoting this commit's marker: exits 2" "$status" 2
grep -q 'newest Codex verdict read 2222222' <<<"$out" && ok "a verdict quoting this commit's marker: its own head is read" || fail "a verdict quoting this commit's marker: $out"
FAKE_PRS="$ready_pr" FAKE_COMMENTS="$(comments "$bot" "$(verdict 2222222bbbb)")" validate --after-verdict
is "ready, a verdict stands, --after-verdict: pushed" "$(origin_head)" "$sha"
# Pushed already: origin's branch is at this commit, so the run posts and starts no round.
FAKE_PRS="$ready_pr" FAKE_COMMENTS="$(comments "$bot" "$(verdict 2222222bbbb)")" validate
is "already pushed, an older verdict: exits 0" "$status" 0
scratch ready-draft Apps/TopoHub/HubModel.swift
FAKE_PRS='[{"number": 7, "isDraft": true}]' FAKE_COMMENTS="$(comments "$bot" "$(verdict 2222222bbbb)")" validate
is "a draft with a verdict: pushed" "$(origin_head)" "$sha"
scratch ready-unread Apps/TopoHub/HubModel.swift
FAKE_PRS="$ready_pr" validate
is "ready with no verdict yet: pushed" "$(origin_head)" "$sha"
scratch ready-noread Apps/TopoHub/HubModel.swift
FAKE_PRS="$ready_pr" FAKE_COMMENTS_READ=fail validate
is "a comments read that fails: pushed" "$(origin_head)" "$sha"
grep -q "could not read #7's comments" <<<"$out" && ok "a comments read that fails: says so" || fail "a comments read that fails: $out"
scratch ready-unknown Apps/TopoHub/HubModel.swift
FAKE_PR_LIST=fail validate
is "a PR list that fails: pushed" "$(origin_head)" "$sha"
grep -q "could not ask GitHub for topic's open PR" <<<"$out" && ok "a PR list that fails: says so" || fail "a PR list that fails: $out"

# A status GitHub does not take: exit 2, and it says how to post again.
scratch nopost Apps/TopoHub/HubModel.swift
FAKE_POST=fail POST_RETRY=0 validate
is "refused status: exits 2" "$status" 2
grep -q 'run again with --no-push' <<<"$out" && ok "refused status: says how to post again" || fail "refused status: $out"

# The test job is re-run by job, and only when the newest run has concluded with it red.
scratch rerun Apps/TopoHub/HubModel.swift
FAKE_RUN="99 completed" FAKE_TEST_JOB=4242 validate
is "rerun: exits 0" "$status" 0
is "rerun: the test job, by job" "$(grep -c '^run rerun --repo samdu/topo --job 4242$' "$GH_CALLS")" 1
is "rerun: nothing else is re-run" "$(grep -c '^run rerun' "$GH_CALLS")" 1
for case in "99 in_progress|4242" "99 completed|" "|"; do
  scratch norerun Apps/TopoHub/HubModel.swift
  FAKE_RUN="${case%%|*}" FAKE_TEST_JOB="${case#*|}" validate
  is "no rerun for run '${case%%|*}', red test job '${case#*|}'" "$(grep -c '^run rerun' "$GH_CALLS")" 0
  rm -rf "$work/norerun"
done
# A red suite re-runs nothing: the test job would only go red again.
scratch redrerun Apps/TopoHub/HubModel.swift
git -C "$repo" push -q origin topic
FAKE_SUITES="others=failure" FAKE_RUN="99 completed" FAKE_TEST_JOB=4242 validate
is "red suite: no rerun" "$(grep -c '^run rerun' "$GH_CALLS")" 0

# A head run again after a red: each run has its own logs under the commit, and the red run's
# are still there. Past five runs of a commit the oldest go.
runs() { ls -1 "$TOPO_VALIDATE_LOGS/$sha" | grep -cE '^[0-9]{8}T[0-9]{6}Z-[0-9]+$'; }
is "the red run: one run's logs under the commit" "$(runs)" 1
red_run="$(ls -1 "$TOPO_VALIDATE_LOGS/$sha" | grep -E '^[0-9]{8}T[0-9]{6}Z-[0-9]+$')"
validate
is "run again: exits 0" "$status" 0
is "run again: two runs' logs under the commit" "$(runs)" 2
is "run again: the red run's result is kept" "$(cat "$TOPO_VALIDATE_LOGS/$sha/$red_run/suites.txt" 2>/dev/null)" "others=failure"
[ -f "$TOPO_VALIDATE_LOGS/$sha/$red_run/mac-suite.log" ] && ok "run again: the red run's log is kept" || fail "run again: the red run's mac-suite.log is gone"
# What is not a run is left where it is, and earlier runs made to look newer than the one in
# hand do not have it removed in their place.
for _ in 1 2 3; do validate; done
echo kept > "$TOPO_VALIDATE_LOGS/$sha/notes.txt"
touch -t 203001010000 "$TOPO_VALIDATE_LOGS/$sha"/*Z-*
FAKE_SUITES="others=failure" validate
is "a sixth run, red: exits 1" "$status" 1
case "$out" in *"No such file"*) fail "a sixth run, red: its own logs were removed: $out" ;; *) ok "a sixth run, red: its own logs are there to read" ;; esac
is "a sixth run: five kept" "$(runs)" 5
[ ! -e "$TOPO_VALIDATE_LOGS/$sha/$red_run" ] && ok "a sixth run: the oldest is gone" || fail "a sixth run: the oldest run is still there"
is "a sixth run: a file that is not a run is left" "$(cat "$TOPO_VALIDATE_LOGS/$sha/notes.txt" 2>/dev/null)" kept

# Runs a signal ended are counted like any other: seven of them leave five.
scratch signalled Apps/TopoHub/HubModel.swift
git -C "$repo" push -q origin topic
export FAKE_HOLD="$work/signalled/hold" LOCK_POLL=1
for _ in 1 2 3 4 5 6 7; do
  : > "$FAKE_HOLD"
  (cd "$repo" && PATH="$work/bin:$PATH" FAKE_SUITES=held exec scripts/validate-and-push.sh --no-push) > "$work/signalled/out" 2>&1 &
  held=$!
  for _ in $(seq 300); do [ -s "$FAKE_HOLD" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
  [ -s "$FAKE_HOLD" ] || fail "signalled runs: a run's suite never started"
  kill -TERM "$held"; wait "$held" 2>/dev/null
done
unset FAKE_HOLD
is "seven runs ended by a signal: five kept" "$(runs)" 5
own="$(sed -n 's/^RED at .* Logs: \(.*\)\/mac-suite.log$/\1/p' <<<"$out")"
is "a sixth run: the logs it names hold its own result" "$(cat "$own/suites.txt" 2>/dev/null)" "others=failure"

scratch no-slots Apps/Client/SettingsView.swift
TOPO_VALIDATE_SLOTS=0 validate
is "no slots at all: exits 2" "$status" 2

# The script that began a run is the one that ends it: the worktree's copy rewritten in place
# while a suite runs, with a line that exits 99 just past the block the run is waiting in, is
# not read into the run.
scratch edited Apps/Client/SettingsView.swift
begin "$repo" "$work/edited/record" "$work/edited/hold" FAKE_HOLD_SUITE=topo_unit
edited="$repo/scripts/validate-and-push.sh"
past="$(awk '/^if \[ "\$\{#chosen\[@\]\}" -gt 0 \]/ { inside = 1 } inside && /^fi$/ { print NR; exit }' "$edited")"
[ -n "$past" ] || fail "an edit mid-run: no end to the suites' block in the script"
{ head -n "$past" "$edited"; echo 'echo EDITED-MID-RUN >&2; exit 99'; tail -n +"$((past + 1))" "$edited"; } > "$work/edited/script"
cat "$work/edited/script" > "$edited"
release "$work/edited/hold"
wait "$run"; status=$?
out="$(cat "$work/edited/record.out")"
is "an edit mid-run: the run exits 0" "$status" 0
is "an edit mid-run: the run pushed" "$(origin_head)" "$sha"
case "$out" in *EDITED-MID-RUN*) fail "an edit mid-run: the run read the edit: $out" ;; *) ok "an edit mid-run: the run did not read the edit" ;; esac

# One checkout unless more are asked for: a second run waits for the first whatever its
# suites are, so one suite's simulators are booted on this Mac at a time.
scratch single Apps/Client/SettingsView.swift
sibling single theirs Apps/TopoHub/HubModel.swift
begin "$repo" "$work/single/first" "$work/single/first.hold" FAKE_HOLD_SUITE=topo_unit
first=$run
out="$(cd "$other" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/single/second" LOCK_WAIT=2 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "one checkout by default: a second run exits 2" "$status" 2
case "$out" in *"Waiting for a checkout"*) ok "one checkout by default: it waited for the checkout" ;; *) fail "one checkout by default: $out" ;; esac
[ ! -e "$work/single/second" ] && ok "one checkout by default: the second run started no suite" || fail "one checkout by default: a second suite ran beside the first"
[ ! -e "$TOPO_VALIDATE_CACHE/slots/2" ] && ok "one checkout by default: no second checkout" || fail "one checkout by default: a second slot was made"
release "$work/single/first.hold"
wait "$first"; is "one checkout by default: the first run exits 0" "$?" 0
out="$(cd "$other" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/single/second" scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "one checkout by default: the second run, the first done, exits 0" "$status" 0

# Two checkouts from here on, as an afternoon with room would ask for.
export TOPO_VALIDATE_SLOTS=2
# Two runs at once. The first is held in topo_unit, in the first checkout. The second, another
# branch's whose paths need `others` alone, runs it in a checkout of its own and is pushed and
# posted while the first is still in its suite.
scratch overlap Apps/Client/SettingsView.swift
sibling overlap theirs Apps/TopoHub/HubModel.swift
begin "$repo" "$work/overlap/first" "$work/overlap/first.hold" FAKE_HOLD_SUITE=topo_unit
first=$run
out="$(cd "$other" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/overlap/second" LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "overlap: the second run exits 0 with the first in its suite" "$status" 0
kill -0 "$(cat "$work/overlap/first.hold")" 2>/dev/null && ok "overlap: the first run's suite is still going" || fail "overlap: the first run's suite ended"
is "overlap: the first run is in the first checkout" "$(sed -n 's/^checkout=//p' "$work/overlap/first")" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
is "overlap: the second in a checkout of its own" "$(sed -n 's/^checkout=//p' "$work/overlap/second")" "$(cd "$TOPO_VALIDATE_CACHE/slots/2/checkout" 2>/dev/null && pwd -P)"
is "overlap: the second ran its commit" "$(sed -n 's/^head=//p' "$work/overlap/second")" "$(git -C "$other" rev-parse HEAD)"
is "overlap: the second is pushed" "$(git -C "$repo" ls-remote origin refs/heads/theirs | cut -f1)" "$(git -C "$other" rev-parse HEAD)"
is "overlap: the second is posted" "$(grep -c "statuses/$(git -C "$other" rev-parse HEAD) -f context=local/others -f state=success" "$GH_CALLS")" 1
# A second run of `others` while one is going waits for it, and a third run for a checkout.
begin "$other" "$work/overlap/second" "$work/overlap/second.hold" FAKE_HOLD_SUITE=others
second=$run
sibling overlap third Apps/TopoHub/HubModel.swift
out="$(cd "$other" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/overlap/third.record" LOCK_WAIT=2 scripts/validate-and-push.sh --suites scripts 2>&1)" && status=0 || status=$?
is "two checkouts held: a third run exits 2" "$status" 2
case "$out" in *"Waiting for a checkout (slot 1: topic "*"; slot 2: theirs "*) ok "two checkouts held: it says who holds them" ;; *) fail "two checkouts held: $out" ;; esac
[ ! -e "$work/overlap/third.record" ] && ok "two checkouts held: no suite of the third ran" || fail "two checkouts held: a suite ran"
out="$(cd "$other" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/overlap/third.record" LOCK_WAIT=2 TOPO_VALIDATE_SLOTS=3 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "others held by a sibling: a run that needs it exits 2" "$status" 2
case "$out" in *"Waiting for a suite (others: theirs "*) ok "others held by a sibling: it says who holds it" ;; *) fail "others held by a sibling: $out" ;; esac
[ ! -e "$work/overlap/third.record" ] && ok "others held by a sibling: it did not run beside it" || fail "others held by a sibling: a second ran beside it"
is "others held by a sibling: nothing pushed" "$(git -C "$repo" ls-remote origin refs/heads/third | cut -f1)" ""
# The first run goes on past the suite its sibling holds, and comes back to it.
release "$work/overlap/first.hold"
for _ in $(seq 100); do grep -q '^suites=topo_unit topo_ui$' "$work/overlap/first" && break; perl -e 'select(undef,undef,undef,0.1)'; done
is "others held by a sibling: the first run has run its other two" "$(sed -n 's/^suites=//p' "$work/overlap/first")" "topo_unit topo_ui"
kill -0 "$first" 2>/dev/null && ok "others held by a sibling: the first run waits for it" || fail "others held by a sibling: the first run ended: $(cat "$work/overlap/first.out")"
# Between two of its suites the first run holds no checkout: a third run is held off by the
# suite's name alone. And a signal still ends it.
out="$(cd "$other" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/overlap/third.record" LOCK_WAIT=2 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a run waiting between its suites: a third run exits 2" "$status" 2
case "$out" in *"Waiting for a suite (others: theirs "*) ok "a run waiting between its suites: the third waits for the suite, not a checkout" ;; *) fail "a run waiting between its suites: $out" ;; esac
is "a run waiting between its suites: its checkout is free" "$(lockf -k -s -t 0 "$TOPO_VALIDATE_CACHE/slots/1/lock" echo free 2>/dev/null || echo held)" free
(cd "$other" && exec env PATH="$work/bin:$PATH" FAKE_RECORD="$work/overlap/third.record" TOPO_VALIDATE_SLOTS=3 scripts/validate-and-push.sh > "$work/overlap/third.out" 2>&1) &
third=$!
for _ in $(seq 100); do grep -q 'Waiting for a suite' "$work/overlap/third.out" && break; perl -e 'select(undef,undef,undef,0.1)'; done
kill -TERM "$third"; wait "$third"
is "a signal to a run waiting for a suite: exits 143" "$?" 143
release "$work/overlap/second.hold"
wait "$second"; is "the second run, released: exits 0" "$?" 0
wait "$first"; is "the first run, its sibling done: exits 0" "$?" 0
is "the first run: every suite, others last" "$(sed -n 's/^suites=//p' "$work/overlap/first")" "topo_unit topo_ui others"
is "the first run: pushed" "$(origin_head)" "$sha"
is "the first run: one success per suite" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
is "the first run: its logs name every suite" "$(cat "$TOPO_VALIDATE_LOGS/$sha"/*/suites.txt | tr '\n' ' ')" "topo_unit=success topo_ui=success others=success "

# A process a suite leaves running holds no lock: the next run takes the same checkout and
# the same suite at once.
scratch left Apps/TopoHub/HubModel.swift
FAKE_LEAVE="$work/left/pid" validate
is "a process left behind: its run exits 0" "$status" 0
left="$(cat "$work/left/pid" 2>/dev/null)"
kill -0 "$left" 2>/dev/null && ok "a process left behind: it is still running" || fail "a process left behind: it is not running"
echo y > "$repo/more"; g -C "$repo" add -A; g -C "$repo" commit -qm more; sha="$(git -C "$repo" rev-parse HEAD)"
LOCK_WAIT=0 validate
is "a process left behind: the next run waits for nothing" "$status" 0
is "a process left behind: the next run has the first checkout" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
kill "$left" 2>/dev/null

# A signal in a run's second suite ends that suite and the run, and leaves nothing on record.
scratch second-suite Apps/Client/SettingsView.swift
begin "$repo" "$work/second-suite/record" "$work/second-suite/hold" FAKE_HOLD_SUITE=topo_ui
held="$(cat "$work/second-suite/hold")"
kill -TERM "$run"; wait "$run"
is "a signal in the second suite: exits 143" "$?" 143
kill -0 "$held" 2>/dev/null && fail "a signal in the second suite: the suite is still running" || ok "a signal in the second suite: the suite is ended"
is "a signal in the second suite: no suite on record" "$(ls "$TOPO_VALIDATE_CACHE"/slots/*/suite 2>/dev/null)" ""
is "a signal in the second suite: nothing pushed" "$(origin_head)" ""
validate
is "the run after the signal: exits 0" "$status" 0

# A suite whose script was killed outright is still running with its locks free. With one
# checkout the next run refuses to start beside it, from a session in another time zone and
# locale as from this one. With two it takes the other, runs the suites the orphan is not in,
# and waits for that one; and it runs whole once the orphan has gone. The record is the
# script's own, of the suite it started.
scratch orphan Apps/Client/SettingsView.swift
begin "$repo" "$work/orphan/first" "$work/orphan/hold" FAKE_HOLD_SUITE=topo_unit
orphan="$(cat "$work/orphan/hold" 2>/dev/null)"
kill -KILL "$run"; wait "$run" 2>/dev/null
# Held by what started the suite, so from before the suite began.
keeper="$(ps -o ppid= -p "$orphan" | tr -d ' ')"
[ "$keeper" != 1 ] && [ "$keeper" != "$run" ] && ok "orphan suite: what started it outlives the script" || fail "orphan suite: the suite's parent is $keeper"
TOPO_VALIDATE_SLOTS=1 validate
is "orphan suite, one checkout: exits 2" "$status" 2
is "orphan suite, one checkout: no suite ran" "$(recorded head)" ""
is "orphan suite, one checkout: nothing pushed" "$(origin_head)" ""
case "$out" in *"kill $orphan"*) ok "orphan suite, one checkout: names the pid to end" ;; *) fail "orphan suite: does not name pid $orphan: $out" ;; esac
TZ=Asia/Tokyo LC_ALL=en_GB.UTF-8 TOPO_VALIDATE_SLOTS=1 validate
is "orphan suite, from another zone and locale: exits 2" "$status" 2
LOCK_WAIT=2 validate
is "orphan suite, two checkouts: exits 2 once the wait for its suite runs out" "$status" 2
is "orphan suite, two checkouts: the other two suites ran" "$(recorded suites)" "topo_ui others"
is "orphan suite, two checkouts: in the other checkout" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/2/checkout" && pwd -P)"
case "$out" in *"topo_unit: still running without its script, pid $orphan, end it with \`kill $orphan\`"*) ok "orphan suite, two checkouts: names the suite and the pid to end" ;; *) fail "orphan suite, two checkouts: $out" ;; esac
is "orphan suite, two checkouts: nothing pushed, two suites green" "$(origin_head)" ""
is "orphan suite, two checkouts: nothing posted" "$(grep -c 'statuses/' "$GH_CALLS")" 0
release "$work/orphan/hold"
for _ in $(seq 100); do kill -0 "$orphan" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
validate
is "orphan gone: exits 0" "$status" 0
is "orphan gone: in the first checkout again" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
is "orphan gone: pushed" "$(origin_head)" "$sha"
# Whoever reads a killed script's output is not kept reading by the suite it left going.
scratch reader Apps/Client/SettingsView.swift
mkfifo "$work/reader/pipe"; : > "$work/reader/hold"
cat "$work/reader/pipe" > "$work/reader/out" & reader=$!
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_SUITES=held FAKE_RECORD="$work/reader/first" FAKE_HOLD="$work/reader/hold" scripts/validate-and-push.sh > "$work/reader/pipe" 2>&1) &
run=$!
for _ in $(seq 300); do [ -s "$work/reader/hold" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
left="$(cat "$work/reader/hold")"
kill -KILL "$run"; wait "$run" 2>/dev/null
for _ in $(seq 30); do kill -0 "$reader" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
kill -0 "$left" 2>/dev/null && ok "a killed script's reader: its suite is still going" || fail "a killed script's reader: the suite is not going"
kill -0 "$reader" 2>/dev/null && fail "a killed script's reader: still reading, three seconds on" || ok "a killed script's reader: done reading at once"
kill "$reader" 2>/dev/null; release "$work/reader/hold"
for _ in $(seq 100); do kill -0 "$left" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
# A run still going keeps its logs however many runs of its commit have begun since.
scratch sameprune Apps/Client/SettingsView.swift
begin "$repo" "$work/sameprune/first" "$work/sameprune/first.hold" FAKE_HOLD_SUITE=topo_unit
first=$run
live="$(ls -1 "$TOPO_VALIDATE_LOGS/$sha")"
for n in 1 2 3 4 5; do mkdir -p "$TOPO_VALIDATE_LOGS/$sha/2999010${n}T000000Z-1"; done
out="$(cd "$repo" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/sameprune/second" scripts/validate-and-push.sh --suites others 2>&1)" && status=0 || status=$?
is "a sixth run of a commit beside a live one: exits 0" "$status" 0
[ -d "$TOPO_VALIDATE_LOGS/$sha/$live" ] && ok "a sixth run of a commit beside a live one: the live run's logs are kept" || fail "a sixth run of a commit removed the logs of one still going"
# And while it pushes and posts, its suites over: held at its first status.
: > "$work/sameprune/post.hold"
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_RECORD="$work/sameprune/third" FAKE_POST_HOLD="$work/sameprune/post.hold" scripts/validate-and-push.sh --suites others > "$work/sameprune/third.out" 2>&1) &
third=$!
for _ in $(seq 300); do [ -e "$work/sameprune/post.hold.reached" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
[ -e "$work/sameprune/post.hold.reached" ] || fail "a run held at its status never reached it: $(cat "$work/sameprune/third.out")"
posting="$(ls -1 "$TOPO_VALIDATE_LOGS/$sha" | grep -- "-$third\$")"
for n in 1 2 3 4 5; do mkdir -p "$TOPO_VALIDATE_LOGS/$sha/2999020${n}T000000Z-1"; done
out="$(cd "$repo" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/sameprune/fourth" scripts/validate-and-push.sh --suites others 2>&1)" && status=0 || status=$?
[ -n "$posting" ] && [ -d "$TOPO_VALIDATE_LOGS/$sha/$posting" ] && ok "a later run of a commit beside one still posting: its logs are kept" || fail "a later run of a commit removed the logs of one still posting ('$posting')"
rm -f "$work/sameprune/post.hold"; wait "$third" 2>/dev/null
[ ! -e "$TOPO_VALIDATE_LOGS/$sha/$posting/running" ] && ok "a run that is over leaves no mark on its logs" || fail "a finished run's mark is still on its logs"
# A mark whose pid is by now another process's keeps nothing.
mkdir -p "$TOPO_VALIDATE_LOGS/$sha/20000101T000000Z-1"
printf '%s\n%s\n' "$$" "Sat Jan  1 00:00:00 2000" > "$TOPO_VALIDATE_LOGS/$sha/20000101T000000Z-1/running"
out="$(cd "$repo" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/sameprune/fifth" scripts/validate-and-push.sh --suites others 2>&1)" && status=0 || status=$?
[ ! -d "$TOPO_VALIDATE_LOGS/$sha/20000101T000000Z-1" ] && ok "a mark whose pid is another process's by now keeps no logs" || fail "a stale mark under a live pid kept its logs"
release "$work/sameprune/first.hold"; wait "$first" 2>/dev/null
# One allowance for every wait: what a suite took of it is not there for a checkout.
scratch budget Apps/TopoHub/HubModel.swift
mkdir -p "$TOPO_VALIDATE_CACHE/slots/1"
lockf -k "$TOPO_VALIDATE_CACHE/suite-others.lock" sh -c "echo \$\$ > '$work/budget/suite-held'; exec sleep 600" &
slot_holder=$!
for _ in $(seq 100); do [ -s "$work/budget/suite-held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
lockf -k "$TOPO_VALIDATE_CACHE/slots/1/lock" sh -c "echo \$\$ > '$work/budget/held'; exec sleep 60" &
holder=$!
for _ in $(seq 100); do [ -s "$work/budget/held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
# The wait is counted in looks, LOCK_POLL apart, so the looks are what is counted here, by a
# `sleep` that notes each one: a busy Mac stretches the wall clock, not the count. Ten seconds
# at three a look is four looks in all; an allowance each would be four more after the suite.
# The suite's name is let go at the second look, by the same count, so the wait for it comes
# before the wait for the checkout however long the run takes to begin.
mkdir -p "$work/budget/bin"
printf '#!/bin/sh
echo "$1" >> "%s"
[ "$(grep -cx 3 "%s")" != 2 ] || kill "$(cat "%s")" 2>/dev/null
exec /bin/sleep "$1"
' "$work/budget/looks" "$work/budget/looks" "$work/budget/suite-held" > "$work/budget/bin/sleep"
chmod +x "$work/budget/bin/sleep"
: > "$work/budget/looks"
PATH="$work/budget/bin:$PATH" LOCK_POLL=3 LOCK_WAIT=10 TOPO_VALIDATE_SLOTS=1 validate
is "one allowance: exits 2" "$status" 2
case "$out" in *"Waiting for a suite"*"Waiting for a checkout"*"gave up after waiting"*) ok "one allowance: it waited for a suite, then a checkout, then gave up" ;; *) fail "one allowance: $out" ;; esac
is "one allowance: four looks in all, for the suite and the checkout together" "$(grep -cx 3 "$work/budget/looks")" 4
kill "$(cat "$work/budget/held")" "$(cat "$work/budget/suite-held")" "$holder" "$slot_holder" 2>/dev/null; wait "$holder" "$slot_holder" 2>/dev/null
# A commit whose logs a run is still writing keeps them, however many commits have run since.
for n in 1 2 3 4 5 6 7 8 9 a b c; do
  mkdir -p "$TOPO_VALIDATE_LOGS/${n}0000000/20200101T000000Z-1"
  touch -t 202001010000 "$TOPO_VALIDATE_LOGS/${n}0000000"
done
printf '%s\n%s\n' "$$" "$(env LC_ALL=C TZ=UTC ps -o lstart= -p $$)" > "$TOPO_VALIDATE_LOGS/10000000/20200101T000000Z-1/running"
touch -t 201901010000 "$TOPO_VALIDATE_LOGS/10000000"   # the oldest of them: the first the prune would take
echo x > "$repo/x"; g -C "$repo" add -A; g -C "$repo" commit -qm x; sha="$(git -C "$repo" rev-parse HEAD)"
validate
[ -d "$TOPO_VALIDATE_LOGS/10000000" ] && ok "old logs a run is still writing are kept" || fail "the logs of a run in flight were removed"
[ "$(ls -1 "$TOPO_VALIDATE_LOGS" | grep -c '0000000$')" -lt 12 ] && ok "old logs nobody is writing go" || fail "no old logs were removed"
rm -f "$TOPO_VALIDATE_CACHE/suite"
unset FAKE_HOLD

# A suite that cannot start is a red run like any other, and holds no later run off the Mac.
scratch unstartable Apps/Client/SettingsView.swift
chmod -x "$repo/scripts/mac-suite.sh"
g -C "$repo" commit -qam "the suite cannot be run"
sha="$(git -C "$repo" rev-parse HEAD)"
validate
is "a suite that cannot start: exits 1" "$status" 1
is "a suite that cannot start: nothing pushed" "$(origin_head)" ""
case "$out" in *"RED at"*) ok "a suite that cannot start: reported red" ;; *) fail "a suite that cannot start: not reported red: $out" ;; esac
chmod +x "$repo/scripts/mac-suite.sh"
g -C "$repo" commit -qam "the suite can be run"
sha="$(git -C "$repo" rev-parse HEAD)"
validate
is "the run after it: exits 0" "$status" 0
is "the run after it: pushed" "$(origin_head)" "$sha"
is "a finished run leaves no suite on record" "$(ls "$TOPO_VALIDATE_CACHE"/slots/*/suite 2>/dev/null)" ""

# Two words for one suite, a failure and then a success: red, and posted as red.
scratch twice Apps/TopoHub/HubModel.swift
git -C "$repo" push -q origin topic
FAKE_SUITES="twice" validate
is "two results for a suite: exits 1" "$status" 1
is "two results for a suite: posted as failure" "$(posted)" "local/others=failure "

# A description keeps the whole path of the logs inside GitHub's 140 characters.
scratch describe Apps/Client/Ear.swift
mkdir -p "$work/describe/home"
HOME="$work/describe/home" TOPO_VALIDATE_LOGS="$work/describe/home/Library/Logs/topo-validate" validate
long="$(sed -n 's/.* -f description=//p' "$GH_CALLS" | awk '{ if (length($0) > 140) n++ } END { print n + 0 }')"
is "descriptions: none over 140 characters" "$long" 0
is "descriptions: each says what ran" "$(grep -c "description=.* lane, 0 min on .*; logs \|description=Parakeet heard the fixture on .*; logs " "$GH_CALLS")" 4
is "descriptions: each names the Mac and the commit's logs" "$(grep -c "description=.*logs $this_mac:~/Library/Logs/topo-validate/$sha\$" "$GH_CALLS")" 5
# topo_ui without its microphone part says so.
scratch describe-quiet Apps/Client/Quiet.swift
mkdir -p "$work/describe-quiet/home"
HOME="$work/describe-quiet/home" TOPO_VALIDATE_LOGS="$work/describe-quiet/home/Library/Logs/topo-validate" validate
grep -q "context=local/topo_ui -f state=success -f description=topo_ui passed, fast lane, quiet part, 0 min on " "$GH_CALLS" \
  && ok "descriptions: topo_ui's quiet part alone says quiet part" || fail "descriptions: $(grep 'context=local/topo_ui' "$GH_CALLS")"
# A logs root too long for the 140 characters: the description says what ran and names the
# logs' Mac alone.
for long in "$work/describe/$(printf 'l%.0s' $(seq 40))" "$work/describe/$(printf 'l%.0s' $(seq 120))"; do
  scratch describe-long Apps/Client/Ear.swift
  TOPO_VALIDATE_LOGS="$long" validate
  is "a long logs root (${#long}): exits 0" "$status" 0
  is "a long logs root (${#long}): none over 140 characters" "$(sed -n 's/.* -f description=//p' "$GH_CALLS" | awk '{ if (length($0) > 140) n++ } END { print n + 0 }')" 0
  is "a long logs root (${#long}): each says what ran and names the Mac alone" "$(grep -c "description=.*; logs on $this_mac\$" "$GH_CALLS")" 5
  rm -rf "$work/describe-long"
done
# The Mac as the script names it: in lower case, whatever case the Mac answers in, and a name
# too long for the 140 characters cuts the description's end and keeps what ran.
for name in Thicc-Boi "$(printf 'L%.0s' $(seq 63))"; do
  scratch describe-name Apps/Client/Ear.swift
  mkdir -p "$work/describe-name/bin" "$work/describe-name/home"
  printf '#!/bin/sh\necho %s\n' "$name" > "$work/describe-name/bin/hostname"
  chmod +x "$work/describe-name/bin/hostname"
  lower="$(printf %s "$name" | tr '[:upper:]' '[:lower:]')"
  HOME="$work/describe-name/home" TOPO_VALIDATE_LOGS="$work/describe-name/home/Library/Logs/topo-validate" PATH="$work/describe-name/bin:$PATH" validate
  is "a Mac named ${name:0:12} (${#name}): exits 0" "$status" 0
  is "a Mac named ${name:0:12} (${#name}): none over 140 characters" "$(sed -n 's/.* -f description=//p' "$GH_CALLS" | awk '{ if (length($0) > 140) n++ } END { print n + 0 }')" 0
  is "a Mac named ${name:0:12} (${#name}): each says what ran" "$(grep -c "description=\(topo_unit\|topo_ui\|others\) passed, full lane, 0 min on $lower\|description=Parakeet heard the fixture on $lower\|description=the microphone part passed on $lower" "$GH_CALLS")" 5
  is "a Mac named ${name:0:12} (${#name}): never in the case it answered in" "$(grep -c "$name" "$GH_CALLS")" 0
  [ "$name" != Thicc-Boi ] || is "a Mac named Thicc-Boi: each names its logs on thicc-boi" "$(grep -c "description=.* logs \(thicc-boi:~/Library/Logs/topo-validate/$sha\|on thicc-boi\)\$" "$GH_CALLS")" 5
  rm -rf "$work/describe-name"
done

# Another Mac, named: `topo_unit`, `others` and the quiet part of `topo_ui` run there at the
# commit, the microphone's part here and last, and each status says where.
there() { (cd "$FAKE_HOSTS/$1/Library/Caches/topo-validate/checkout" 2>/dev/null && pwd -P); }
said_on() { sed -n "s|.*context=local/$1 .* min on \([^;]*\);.*|\1|p" "$GH_CALLS"; }
# The logs under the home's own root, so a description has room for more than their path.
scratch host Apps/Client/SettingsView.swift
mkdir -p "$work/host/home"
TOPO_VALIDATE_LOGS="$work/host/home/Library/Logs/topo-validate"
HOME="$work/host/home" TOPO_VALIDATE_HOSTS=laptop validate
is "a host named: exits 0" "$status" 0
is "a host named: what it may run, then the microphone's part of topo_ui" "$(recorded suites)" "topo_unit topo_ui:quiet others topo_ui:mic"
is "a host named: it was asked whether it can run each" "$(tr '\n' ' ' < "$FAKE_RECORD.checks")" "check topo_unit check topo_ui:quiet check others "
is "a host named: the microphone's part ran here" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
is "a host named: its checkout is at the commit" "$(git -C "$(there laptop)" rev-parse HEAD 2>/dev/null)" "$sha"
is "a host named: pushed" "$(origin_head)" "$sha"
is "a host named: one success per suite" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
is "a host named: topo_unit's status names it" "$(said_on topo_unit)" laptop
is "a host named: others' status names it" "$(said_on others)" laptop
is "a host named: topo_ui's one status names both Macs, the quiet part's first" "$(sed -n 's|.*context=local/topo_ui .*description=\(topo_ui [^;]*\);.*|\1|p' "$GH_CALLS")" "topo_ui passed, fast lane, 0 min on laptop + 0 on $this_mac"
is "a host named: a description too long for its path names the logs' Mac alone" "$(grep -c "context=local/topo_ui .*description=topo_ui passed, .*; logs on $this_mac\$" "$GH_CALLS")" 1
is "a host named: neither part is asked of the Mac as topo_ui, nor the microphone's at all" "$(grep -c '^laptop bash -s .* topo_ui\(:mic\)\{0,1\} ' "$SSH_CALLS")" 0
[ -f "$TOPO_VALIDATE_LOGS/$sha"/*/laptop/suites.txt ] && ok "a host named: its results are in the run's logs" || fail "a host named: no results from it in the logs"
# The same split under a Mac with a long name: too long even with that Mac alone, topo_ui's
# status is cut at its end and still says what ran on each Mac.
scratch host-long Apps/Client/SettingsView.swift
mkdir -p "$work/host-long/home" "$work/host-long/bin"
long_mac="$(printf 'l%.0s' $(seq 63))"
printf '#!/bin/sh\necho %s\n' "$long_mac" > "$work/host-long/bin/hostname"
chmod +x "$work/host-long/bin/hostname"
HOME="$work/host-long/home" TOPO_VALIDATE_LOGS="$work/host-long/home/Library/Logs/topo-validate" TOPO_VALIDATE_HOSTS=laptop PATH="$work/host-long/bin:$PATH" validate
is "a host named, this Mac's name long: exits 0" "$status" 0
is "a host named, this Mac's name long: none over 140 characters" "$(sed -n 's/.* -f description=//p' "$GH_CALLS" | awk '{ if (length($0) > 140) n++ } END { print n + 0 }')" 0
is "a host named, this Mac's name long: topo_ui's status still names both Macs and what ran, cut at its end" "$(grep -c "context=local/topo_ui .*description=topo_ui passed, fast lane, 0 min on laptop + 0 on $long_mac;.*\.\.\.\$" "$GH_CALLS")" 1
# The full lane: the real ear rides on the two parts' one success.
scratch host-ear Apps/Client/SettingsView.swift
TOPO_VALIDATE_HOSTS=laptop validate --suites topo_ui --lane full
is "a host named, the full lane: topo_ui and the real ear" "$status:$(posted)" "0:local/topo_ui=success local/real_ear=success local/mic=success "
is "a host named, the full lane: both parts on that lane" "$(recorded suites):$(recorded lane)" "topo_ui:quiet topo_ui:mic:full"
# A red part is a red topo_ui, whichever, and the other still runs; nothing is said of the real ear.
for part in quiet mic; do
  scratch host-part-red Apps/Client/SettingsView.swift
  git -C "$repo" push -q origin topic
  FAKE_SUITES="topo_ui:$part=failure" TOPO_VALIDATE_HOSTS=laptop validate --suites topo_ui --lane full
  is "the $part part red: exits 1" "$status" 1
  is "the $part part red: both parts ran" "$(recorded suites)" "topo_ui:quiet topo_ui:mic"
  is "the $part part red: one failure, for topo_ui, and no real ear" "$(posted)" "local/topo_ui=failure "
  case "$out" in *"RED at "*": topo_ui:$part."*) ok "the $part part red: named" ;; *) fail "the $part part red: $out" ;; esac
  rm -rf "$work/host-part-red"
done
# A part with no result is no pass.
scratch host-part-died Apps/Client/SettingsView.swift
git -C "$repo" push -q origin topic
FAKE_SUITES=died TOPO_VALIDATE_HOSTS=laptop validate --suites topo_ui
is "the parts with no result: a failure" "$status:$(posted)" "1:local/topo_ui=failure "
# The slot here is not taken while the quiet part is on the other Mac, and the microphone's
# part holds topo_ui's name here, as the suite whole does.
scratch host-order Apps/Client/SettingsView.swift
begin "$repo" "$work/host-order/record" "$work/host-order/hold" TOPO_VALIDATE_HOSTS=laptop FAKE_HOLD_SUITE=topo_ui:quiet
is "the quiet part on a host: it is what is running" "$(sed -n 's/^suites=//p' "$work/host-order/record")" "topo_unit topo_ui:quiet"
[ ! -e "$TOPO_VALIDATE_CACHE/slots/1/holder" ] && ok "the quiet part on a host: no slot is held here meanwhile" || fail "the quiet part on a host: a slot is held here: $(cat "$TOPO_VALIDATE_CACHE/slots/1/holder")"
release "$work/host-order/hold"; wait "$run"
is "the quiet part on a host: the run exits 0" "$?" 0
scratch host-mic Apps/Client/SettingsView.swift
begin "$repo" "$work/host-mic/record" "$work/host-mic/hold" TOPO_VALIDATE_HOSTS=laptop FAKE_HOLD_SUITE=topo_ui:mic
is "the microphone's part: last of the run" "$(sed -n 's/^suites=//p' "$work/host-mic/record")" "topo_unit topo_ui:quiet others topo_ui:mic"
is "the microphone's part: topo_ui's name is held here under it" "$(lockf -s -t 0 "$TOPO_VALIDATE_CACHE/suite-topo_ui.lock" echo free 2>/dev/null || echo held)" held
is "the microphone's part: no name of its own" "$(ls "$TOPO_VALIDATE_CACHE" | grep -c 'topo_ui:')" 0
release "$work/host-mic/hold"; wait "$run"
is "the microphone's part: the run exits 0" "$?" 0
# The Mac busy, or losing the quiet part: topo_ui runs here whole, in one call, as with none named.
scratch host-ui-busy Apps/Client/SettingsView.swift
mkdir -p "$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
mkdir -p "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1"
lockf -k "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1/lock" sh -c "echo \$\$ > '$work/host-ui-busy/held'; exec sleep 60" &
holder=$!
for _ in $(seq 100); do [ -s "$work/host-ui-busy/held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
TOPO_VALIDATE_HOSTS=laptop validate
is "a host busy, topo_ui: whole here, in its place" "$status:$(recorded suites)" "0:topo_unit topo_ui others"
is "a host busy, topo_ui: one success per suite" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
kill "$(cat "$work/host-ui-busy/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
scratch host-ui-lost Apps/Client/SettingsView.swift
FAKE_LOST_IN=/hosts/laptop/ TOPO_VALIDATE_HOSTS=laptop validate --suites topo_ui
is "a host that lost the quiet part: topo_ui whole here" "$status:$(recorded suites)" "0:topo_ui"
is "a host that lost the quiet part: one success" "$(posted)" "local/topo_ui=success local/mic=success "
is "a host that lost the quiet part: asked once" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 1
# With no Mac named, topo_ui is one call.
scratch host-none Apps/Client/SettingsView.swift
validate --suites topo_ui
is "no host named: topo_ui whole" "$status:$(recorded suites)" "0:topo_ui"
# A suite that needs nothing here takes no checkout here.
scratch host-alone Apps/TopoHub/HubModel.swift
TOPO_VALIDATE_HOSTS=laptop validate
is "others alone on a host: exits 0" "$status" 0
is "others alone on a host: ran there" "$(recorded checkout)" "$(there laptop)"
is "others alone on a host: with none of its person's git configuration" "$(recorded gitconfig)" /dev/null
[ ! -e "$TOPO_VALIDATE_CACHE/slots/1/checkout" ] && ok "others alone on a host: no checkout here" || fail "others alone on a host: a checkout was made here"
is "others alone on a host: no slot record or ref is left there" "$(cat "$FAKE_HOSTS"/laptop/Library/Caches/topo-validate/slots/*/run 2>/dev/null)$(git --git-dir="$FAKE_HOSTS/laptop/Library/Caches/topo-validate/repo.git" for-each-ref refs/validate)" ""
scratch host-harness scripts/janitor.py
TOPO_VALIDATE_HOSTS=laptop validate
is "scripts alone on a host: exits 0" "$status" 0
is "scripts alone on a host: ran there" "$(recorded checkout)" "$(there laptop)"
is "scripts alone on a host: its status" "$(posted)" "local/scripts=success "
# Named in the file, and not when the variable is set, to nothing included.
mkdir -p "$TOPO_VALIDATE_CACHE"; printf '# an afternoon\nlaptop\n' > "$TOPO_VALIDATE_CACHE/hosts"
echo y > "$repo/Apps/TopoHub/y"; g -C "$repo" add -A; g -C "$repo" commit -qm y; sha="$(git -C "$repo" rev-parse HEAD)"
validate
is "a host in the file: ran there" "$(recorded checkout)" "$(there laptop)"
is "a host in the file: its checkout moved to this commit" "$(recorded head)" "$sha"
echo z > "$repo/Apps/TopoHub/z"; g -C "$repo" add -A; g -C "$repo" commit -qm z; sha="$(git -C "$repo" rev-parse HEAD)"
TOPO_VALIDATE_HOSTS= validate
is "the variable set to nothing: ran here" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
TOPO_VALIDATE_HOSTS="lap;top" validate
is "a name that is not a host: exits 2" "$status" 2
TOPO_VALIDATE_HOSTS="*" validate
is "a pattern is not a host: exits 2" "$status" 2
is "a pattern is not a host: nothing here is asked as one" "$(grep -vc '^laptop ' "$SSH_CALLS")" 0
# A red suite there is red: nothing pushed.
scratch host-red Apps/TopoHub/HubModel.swift
FAKE_SUITES="others=failure" TOPO_VALIDATE_HOSTS=laptop validate
is "red on a host: exits 1" "$status" 1
is "red on a host: nothing pushed" "$(origin_head)" ""
# A Mac that cannot be used runs nothing, is asked once, and the suite runs here.
for case in "not reached|FAKE_UNREACHABLE=laptop" "cannot run it|FAKE_CHECK=no iPhone simulator" "no result|FAKE_LOST_IN=/hosts/laptop/"; do
  scratch host-unusable Apps/TopoHub/HubModel.swift Womble/x
  mkdir -p "$work/host-unusable/home"
  TOPO_VALIDATE_LOGS="$work/host-unusable/home/Library/Logs/topo-validate"
  out="$(cd "$repo" && env PATH="$work/bin:$PATH" HOME="$work/host-unusable/home" "${case#*|}" TOPO_VALIDATE_HOSTS=laptop scripts/validate-and-push.sh --suites "topo_unit others" 2>&1)" && status=0 || status=$?
  is "a host ${case%%|*}: exits 0" "$status" 0
  is "a host ${case%%|*}: both suites ran" "$(recorded suites)" "topo_unit others"
  is "a host ${case%%|*}: the suite ran here" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
  is "a host ${case%%|*}: the status names this Mac" "$(said_on others)" "$this_mac"
  case "$out" in *"laptop"*"${case%%|*}"*) ok "a host ${case%%|*}: it is said" ;; *) fail "a host ${case%%|*}: $out" ;; esac
  is "a host ${case%%|*}: asked to run a suite at most once" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" "$([ "${case%%|*}" = "not reached" ] && echo 0 || echo 1)"
  rm -rf "$work/host-unusable"
done
# Kept out (TOPO_VALIDATE_HERE=off, or here.off in the cache): every suite runs on a lent Mac and
# none here, a busy or refusing Mac is waited for and never fallen back from, and the wait is the
# line's allowance; a run that loses its last lent Mac, has none, or needs topo_ui, whose
# microphone part runs here alone, exits 2 with nothing run, pushed or posted; and a hold runs
# nothing here.
here_checkout() { [ -e "$TOPO_VALIDATE_CACHE/slots/1/checkout" ] && echo made || echo none; }
scratch away Apps/TopoHub/HubModel.swift
TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out: exits 0" "$status" 0
is "kept out: the suite ran on the lent Mac" "$(recorded checkout)" "$(there laptop)"
is "kept out: no checkout here" "$(here_checkout)" none
is "kept out: pushed and posted" "$(origin_head):$(posted)" "$sha:local/others=success "
case "$out" in *"on laptop alone, this Mac is kept out of validation (TOPO_VALIDATE_HERE=off)"*) ok "kept out: said" ;; *) fail "kept out: $out" ;; esac
# By the file, as validate-host.sh writes it.
scratch away-file Apps/TopoHub/HubModel.swift
mkdir -p "$TOPO_VALIDATE_CACHE"; : > "$TOPO_VALIDATE_CACHE/here.off"
TOPO_VALIDATE_HOSTS=laptop validate
is "kept out by the file: ran on the lent Mac, none here" "$status:$(recorded checkout):$(here_checkout)" "0:$(there laptop):none"
case "$out" in *"on laptop alone, this Mac is kept out of validation ($TOPO_VALIDATE_CACHE/here.off"*) ok "kept out by the file: said, naming the file" ;; *) fail "kept out by the file: $out" ;; esac
# The file, the Mac not reached: nothing more to run, and nothing here.
echo f > "$repo/Apps/TopoHub/f"; g -C "$repo" add -A; g -C "$repo" commit -qm f; sha="$(git -C "$repo" rev-parse HEAD)"
FAKE_UNREACHABLE=laptop TOPO_VALIDATE_HOSTS=laptop validate
is "kept out by the file, the Mac not reached: exits 2, nothing run" "$status:$(recorded suites)" "2:"
# The variable set to on wins over the file, as for one run.
FAKE_UNREACHABLE=laptop TOPO_VALIDATE_HERE=on TOPO_VALIDATE_HOSTS=laptop validate
is "the file, the variable on: ran here" "$status:$(here_checkout)" "0:made"
# The Mac not reached: nothing more to run anywhere, so it ends, nothing run here.
scratch away-lost Apps/TopoHub/HubModel.swift
FAKE_UNREACHABLE=laptop TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, the Mac not reached: exits 2, nothing run" "$status:$(recorded suites):$(here_checkout)" "2::none"
is "kept out, the Mac not reached: nothing pushed or posted" "$(origin_head):$(posted)" ":"
case "$out" in *"no lent Mac is left to run others (dropped for this run: laptop)"*) ok "kept out, the Mac not reached: said" ;; *) fail "kept out, not reached: $out" ;; esac
# The Mac refusing the suite: waited for, never run here, until the allowance runs out.
scratch away-refused Apps/TopoHub/HubModel.swift
FAKE_CHECK="no iPhone simulator" HOST_RETRY=0 HOST_REFUSED_RETRY=0 LOCK_WAIT=4 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, the Mac refusing: exits 2 when the wait runs out" "$status" 2
is "kept out, the Mac refusing: nothing ran here" "$(recorded suites):$(here_checkout)" ":none"
is "kept out, the Mac refusing: asked again while it waited" "$([ "$(grep -c '^laptop bash -s' "$SSH_CALLS")" -ge 2 ] && echo yes)" yes
is "kept out, the Mac refusing: nothing pushed or posted" "$(origin_head):$(posted)" ":"
case "$out" in *"Waiting for a lent Mac (each of laptop is busy or cannot run others now, and this Mac is kept out"*) ok "kept out, the Mac refusing: the wait says why" ;; *) fail "kept out, refusing: $out" ;; esac
is "kept out, the Mac refusing: no ticket is left" "$(ls "$TOPO_VALIDATE_CACHE/queue" 2>/dev/null | grep -cE '^[0-9]{16}-[0-9]{7}$')" 0
# The allowance is time on the clock, its asks of a slow Mac counted: a check of three seconds
# against an allowance of four is asked twice, where a count of pauses alone would ask it five
# times and wait past the allowance.
scratch away-slow Apps/TopoHub/HubModel.swift
began_at=$SECONDS
FAKE_CHECK_SLOW=1 FAKE_CHECK="no iPhone simulator" HOST_RETRY=0 HOST_REFUSED_RETRY=0 LOCK_WAIT=4 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, a slow Mac refusing: exits 2" "$status" 2
is "kept out, a slow Mac refusing: asked twice, its asks counted" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 2
is "kept out, a slow Mac refusing: over in a few seconds past the allowance" "$([ $((SECONDS - began_at)) -le 15 ] && echo yes || echo "no, $((SECONDS - began_at)) s")" yes
# The Mac busy with another validation: the same.
scratch away-busy Apps/TopoHub/HubModel.swift
mkdir -p "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1"
lockf -k "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1/lock" sh -c "echo \$\$ > '$work/away-busy/held'; exec sleep 60" &
holder=$!
for _ in $(seq 100); do [ -s "$work/away-busy/held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
HOST_RETRY=0 LOCK_WAIT=4 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, the Mac busy: exits 2, nothing run here" "$status:$(recorded suites):$(here_checkout)" "2::none"
case "$out" in *"busy with another validation"*"gave up after waiting"*"for a lent Mac"*) ok "kept out, the Mac busy: waited for it, and was not dropped" ;; *) fail "kept out, the Mac busy: $out" ;; esac
is "kept out, the Mac busy: asked again while it waited" "$([ "$(grep -c '^laptop bash -s' "$SSH_CALLS")" -ge 2 ] && echo yes)" yes
kill "$(cat "$work/away-busy/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
# No Mac lent: refused before anything.
scratch away-none Apps/TopoHub/HubModel.swift
TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS= validate
is "kept out, no Mac lent: exits 2, nothing run" "$status:$(recorded suites):$(here_checkout)" "2::none"
case "$out" in *"no Mac is lent"*"kept out of validation"*) ok "kept out, no Mac lent: said" ;; *) fail "kept out, no Mac lent: $out" ;; esac
# A commit that needs no suite needs no Mac: pushed as ever.
scratch away-docs docs/design.md
TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS= validate
is "kept out, no Mac lent, a commit that needs no suite: exits 0, pushed" "$status:$(origin_head)" "0:$sha"
# topo_ui with its microphone part, kept out and with no grant in this shell: the part goes to the
# lent Mac first, in a window of its topo-mic session, and the quiet part after; both pass there,
# and every status names the Mac they ran on.
scratch away-ui Apps/Client/SettingsView.swift
FAKE_MIC=0 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, topo_ui: exits 0, nothing here" "$status:$(here_checkout)" "0:none"
is "kept out, topo_ui: the microphone's part first, all on the laptop" "$(recorded suites)" "topo_ui:mic topo_unit topo_ui:quiet others"
is "kept out, topo_ui: the part in a window of topo-mic" "$(grep -c '^tmux new-window -d -t =topo-mic: -n validate-' "$SSH_CALLS.tmux")" 1
is "kept out, topo_ui: posted, the microphone part with it" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
grep -q "context=local/mic -f state=success -f description=the microphone part passed on laptop;" "$GH_CALLS" && ok "kept out, topo_ui: local/mic names the laptop" || fail "kept out, topo_ui: local/mic: $(grep local/mic "$GH_CALLS")"
grep -q "context=local/topo_ui -f state=success -f description=topo_ui passed, fast lane, [0-9]* min on laptop + [0-9]* on laptop;" "$GH_CALLS" && ok "kept out, topo_ui: both parts on the laptop" || fail "kept out, topo_ui: $(grep local/topo_ui "$GH_CALLS")"
grep -q "^topo_ui:mic=success$" "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/logs/"*-topo_ui-mic/suites.txt && ok "kept out, topo_ui: the window's suite wrote its result there" || fail "kept out, topo_ui: no result from the window"
# On the full lane, local/real_ear names the laptop too.
scratch away-ui-full Apps/Client/SettingsView.swift
TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate --lane full --suites topo_ui
is "kept out, topo_ui on the full lane: exits 0" "$status:$(recorded lane)" "0:full"
grep -q "context=local/real_ear -f state=success -f description=Parakeet heard the fixture on laptop;" "$GH_CALLS" && ok "kept out, the full lane: local/real_ear names the laptop" || fail "kept out, the full lane: $(grep real_ear "$GH_CALLS")"
# A lent Mac not prepared for the part says so at the first ask, before anything else runs there,
# and is not asked again: with no other, the run ends, nothing pushed or posted.
scratch away-unprepared Apps/Client/SettingsView.swift
FAKE_UNPREPARED=laptop TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, an unprepared Mac: exits 2, nothing run, nothing posted" "$status:$(recorded suites):$(posted)" "2::"
is "kept out, an unprepared Mac: asked once" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 1
case "$out" in *"laptop is not prepared for it"*"no tmux session topo-mic"*"prepared for it, which none of laptop is"*"kept out of validation"*) ok "kept out, an unprepared Mac: the Mac and its lack said" ;; *) fail "kept out, an unprepared Mac: $out" ;; esac
# Two lent, one not prepared: the part goes to the other.
scratch away-one-prepared Apps/Client/SettingsView.swift
FAKE_UNPREPARED=laptop TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS="laptop studio" validate
is "kept out, one Mac unprepared: exits 0" "$status" 0
is "kept out, one Mac unprepared: the part ran on the other" "$(cat "$FAKE_HOSTS/studio/Library/Caches/topo-validate/logs/"*-topo_ui-mic/suites.txt 2>/dev/null | grep -c '^topo_ui:mic='):$(cat "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/logs/"*-topo_ui-mic/suites.txt 2>/dev/null | grep -c '^topo_ui:mic=')" "1:0"
grep -q "context=local/mic -f state=success -f description=the microphone part passed on studio;" "$GH_CALLS" && ok "kept out, one Mac unprepared: local/mic names the other" || fail "kept out, one Mac unprepared: $(grep local/mic "$GH_CALLS")"
# The prepared one busy: the other takes the suites after the part meanwhile, and the part, which
# nothing prepared ever took, ends the run on time with nothing posted.
scratch away-prepared-busy Apps/Client/SettingsView.swift
mkdir -p "$FAKE_HOSTS/studio/Library/Caches/topo-validate/slots/1"
lockf -k "$FAKE_HOSTS/studio/Library/Caches/topo-validate/slots/1/lock" sh -c "echo \$\$ > '$work/away-prepared-busy/held'; exec sleep 60" &
holder=$!
for _ in $(seq 100); do [ -s "$work/away-prepared-busy/held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
FAKE_UNPREPARED=laptop HOST_RETRY=0 LOCK_WAIT=4 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS="laptop studio" validate
is "kept out, the prepared Mac busy: the other ran the rest, nothing posted" "$status:$(recorded suites):$(posted)" "2:topo_unit topo_ui:quiet others:"
kill "$(cat "$work/away-prepared-busy/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
# A session that takes no window: the Mac cannot run it now, and is asked again.
scratch away-no-window Apps/Client/SettingsView.swift
FAKE_NO_WINDOW=1 HOST_RETRY=0 HOST_REFUSED_RETRY=0 LOCK_WAIT=3 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, no window in topo-mic: exits 2, nothing posted" "$status:$(posted)" "2:"
case "$out" in *"could not open a window in the tmux session topo-mic"*) ok "kept out, no window in topo-mic: said" ;; *) fail "kept out, no window in topo-mic: $out" ;; esac
# A signal while the part runs in the window ends it there.
scratch away-mic-signal Apps/Client/SettingsView.swift
begin "$repo" "$work/away-mic-signal/record" "$work/away-mic-signal/hold" FAKE_MIC=0 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop FAKE_HOLD_SUITE=topo_ui:mic
held="$(cat "$work/away-mic-signal/hold")"
kill -TERM "$run"; wait "$run"
is "a signal with the microphone part in topo-mic: exits 143" "$?" 143
for _ in $(seq 50); do kill -0 "$held" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
kill -0 "$held" 2>/dev/null && fail "a signal with the microphone part in topo-mic: the suite still runs" || ok "a signal with the microphone part in topo-mic: the suite is ended"
is "a signal with the microphone part in topo-mic: nothing follows its output" "$(ps -axww -o args= | grep -v grep | grep -c "tail -n +1 -f $FAKE_HOSTS/")" 0
release "$work/away-mic-signal/hold"
# Begun kept out with no grant, and the switch undone mid-run: the quiet part runs here, and the
# microphone's part, a lent Mac's still, waits out of the line, holding up nobody here.
scratch away-back Apps/Client/SettingsView.swift
mkdir -p "$TOPO_VALIDATE_CACHE" "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1"
: > "$TOPO_VALIDATE_CACHE/here.off"
lockf -k "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1/lock" sh -c "echo \$\$ > '$work/away-back/held'; exec sleep 60" &
holder=$!
for _ in $(seq 100); do [ -s "$work/away-back/held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_MIC=0 HOST_RETRY=0 LOCK_WAIT=30 TOPO_VALIDATE_HOSTS=laptop scripts/validate-and-push.sh --suites topo_ui > "$work/away-back/out" 2>&1) &
back=$!
for _ in $(seq 100); do grep -q "busy with another validation" "$work/away-back/out" && break; perl -e 'select(undef,undef,undef,0.1)'; done
rm -f "$TOPO_VALIDATE_CACHE/here.off"
for _ in $(seq 100); do grep -q "^topo_ui:quiet=success" "$FAKE_RECORD" 2>/dev/null || [ "$(recorded suites)" = topo_ui:quiet ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
perl -e 'select(undef,undef,undef,3)'
is "kept out undone, no grant: the quiet part ran here" "$(recorded suites)" "topo_ui:quiet"
is "kept out undone, no grant: no ticket in the line, a mark in waiting/" "$(ls "$TOPO_VALIDATE_CACHE/queue" 2>/dev/null | grep -c .):$(ls "$TOPO_VALIDATE_CACHE/waiting" 2>/dev/null | grep -c .)" "0:1"
kill "$(cat "$work/away-back/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
wait "$back"; status=$?
is "kept out undone, no grant: the part ran on the laptop once it was free" "$status:$(cat "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/logs/"*-topo_ui-mic/suites.txt 2>/dev/null | grep -c '^topo_ui:mic=success$')" "0:1"
# A connection lost while the part runs in the window: a write up it fails, the suite's next
# output or, from one that hangs saying nothing, this script's own beat, and the suite there is
# ended and waited for, its follower too. Ended by that and not by the end of the fake's own
# hold, which is two minutes: the run is over well inside it, its hold not released.
for cut in speaking silent; do
  scratch "away-mic-cut-$cut" Apps/Client/SettingsView.swift
  at="$work/away-mic-cut-$cut"
  : > "$at/hold"
  quietly=""; [ "$cut" = speaking ] || quietly=1
  # The beat is out of the speaking case's reach, so its own output is what fails there.
  beat=2; [ "$cut" = silent ] || beat=600
  (cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_CUT=1 FAKE_MIC=0 FAKE_SUITES=held FAKE_HOLD_SILENT="$quietly" MIC_BEAT="$beat" FAKE_HOLD_SUITE=topo_ui:mic FAKE_HOLD="$at/hold" LOCK_WAIT=5 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop scripts/validate-and-push.sh > "$at/out" 2>&1) &
  cut_run=$!
  for _ in $(seq 300); do [ -s "$at/hold" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
  held="$(cat "$at/hold")" cut_at=$SECONDS
  wait "$cut_run"; status=$?
  took=$((SECONDS - cut_at))
  is "a connection lost under the part, $cut: exits 2, nothing posted" "$status:$(posted)" "2:"
  is "a connection lost under the part, $cut: ended by the loss, its hold unreleased" "$([ -s "$at/hold" ] && [ "$took" -lt 60 ] && echo yes || echo "no, $took s")" yes
  kill -0 "$held" 2>/dev/null && fail "a connection lost under the part, $cut: the suite still runs there" || ok "a connection lost under the part, $cut: the suite is ended there"
  is "a connection lost under the part, $cut: its exit was waited for, and nothing follows its output" "$(cat "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/logs/"*-topo_ui-mic/mic.status 2>/dev/null | grep -c .):$(ps -axww -o args= | grep -v grep | grep -c "tail -n +1 -f $FAKE_HOSTS/")" "1:0"
  release "$at/hold"
done
# Here on with a Mac lent, the part stays here, last, and no window is opened.
scratch here-mic Apps/Client/SettingsView.swift
TOPO_VALIDATE_HOSTS=laptop validate
is "here, a Mac lent: the microphone's part here, last, no window" "$status:$(recorded suites):$(grep -c . "$SSH_CALLS.tmux" 2>/dev/null || echo 0)" "0:topo_unit topo_ui:quiet others topo_ui:mic:0"
# Off the press path on the fast lane, topo_ui is its quiet part alone: kept out, it goes to the
# lent Mac like any suite, nothing is refused, and local/topo_ui is posted with no local/mic.
scratch away-quiet Apps/Client/Quiet.swift
FAKE_MIC=0 TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop validate
is "kept out, quiet part alone: exits 0" "$status" 0
is "kept out, quiet part alone: every suite asked of the laptop" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 3
is "kept out, quiet part alone: posted, with no microphone part" "$(posted)" "local/topo_unit=success local/topo_ui=success local/others=success "
# A value that is neither.
TOPO_VALIDATE_HERE=no TOPO_VALIDATE_HOSTS=laptop validate
is "TOPO_VALIDATE_HERE=no: exits 2" "$status" 2
# A hold runs nothing here.
scratch away-hold Apps/TopoHub/HubModel.swift
out="$(cd "$repo" && PATH="$work/bin:$PATH" TOPO_VALIDATE_HERE=off scripts/validate-and-push.sh --hold -- sh -c "echo ran > '$work/away-hold/ran'" 2>&1)" && status=0 || status=$?
is "kept out, a hold: exits 2, its command not run" "$status:$([ -e "$work/away-hold/ran" ] && echo ran)" "2:"
# Kept out and waiting, a run is out of the line (no ticket, its mark in waiting/ instead), so a
# run here is not held up by it, whatever copy of the script that run is; the mark goes as it ends.
scratch away-mark Apps/TopoHub/HubModel.swift
sibling away-mark other Apps/TopoHub/Other.swift
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_CHECK="no iPhone simulator" HOST_RETRY=0 HOST_REFUSED_RETRY=0 LOCK_WAIT=60 \
  TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=laptop scripts/validate-and-push.sh > "$work/away-mark/out" 2>&1) &
waiter_run=$!
for _ in $(seq 200); do [ -n "$(ls "$TOPO_VALIDATE_CACHE/waiting" 2>/dev/null)" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
is "kept out and waiting: its mark is in waiting/" "$(ls "$TOPO_VALIDATE_CACHE/waiting" 2>/dev/null | grep -cE '^[0-9]{16}-[0-9]{7}$')" 1
is "kept out and waiting: the mark names the run" "$(sed -n 1p "$TOPO_VALIDATE_CACHE"/waiting/[0-9]* 2>/dev/null)" "$waiter_run"
is "kept out and waiting: no ticket in the line" "$(ls "$TOPO_VALIDATE_CACHE/queue" 2>/dev/null | grep -cE '^[0-9]{16}-[0-9]{7}$')" 0
other_out="$(cd "$other" && PATH="$work/bin:$PATH" LOCK_WAIT=3 TOPO_VALIDATE_HOSTS= scripts/validate-and-push.sh 2>&1)" && other_status=0 || other_status=$?
is "a run here beside a kept-out one waiting: not held up" "$other_status:$(here_checkout)" "0:made"
kill "$waiter_run" 2>/dev/null; wait "$waiter_run" 2>/dev/null
is "kept out, ended: its mark is gone" "$(ls "$TOPO_VALIDATE_CACHE/waiting" 2>/dev/null | grep -cE '^[0-9]{16}-[0-9]{7}$')" 0
# The switch made once the run has asked the lent Mac (its call logged as it starts), so after the
# run's own start, while the ask or the suite there is under way.
switch_on_ask() {
  (for _ in $(seq 300); do grep -q '^laptop bash -s' "$SSH_CALLS" 2>/dev/null && break; perl -e 'select(undef,undef,undef,0.1)'; done
   : > "$TOPO_VALIDATE_CACHE/here.off") &
  switcher=$!
}
# Kept out after the run began, while it asks a Mac (its slow check refusing): nothing runs here.
scratch away-flip Apps/TopoHub/HubModel.swift
mkdir -p "$TOPO_VALIDATE_CACHE"
switch_on_ask
FAKE_CHECK_SLOW=1 FAKE_CHECK="no iPhone simulator" HOST_RETRY=0 HOST_REFUSED_RETRY=0 LOCK_WAIT=4 TOPO_VALIDATE_HOSTS=laptop validate
wait "$switcher"
is "kept out while asking a Mac: exits 2, nothing run here" "$status:$(recorded suites):$(here_checkout)" "2::none"
# And while a suite runs there that then loses its connection.
scratch away-flip-drop Apps/TopoHub/HubModel.swift
mkdir -p "$TOPO_VALIDATE_CACHE"
switch_on_ask
FAKE_SUITE_SLOW=3 FAKE_DROP=1 TOPO_VALIDATE_HOSTS=laptop validate
wait "$switcher"
is "kept out while a suite there is lost: exits 2, not run here" "$status:$(here_checkout)" "2:none"
# Kept out mid-run with topo_ui's microphone part still to run: the part goes to the lent Mac,
# and nothing more runs here.
scratch away-flip-ui Apps/Client/SettingsView.swift
mkdir -p "$TOPO_VALIDATE_CACHE"
switch_on_ask
FAKE_SUITE_SLOW=3 LOCK_WAIT=600 TOPO_VALIDATE_HOSTS=laptop validate
wait "$switcher"
is "kept out with the microphone's part to run: exits 0, the part on the laptop" "$status:$(grep -c "^topo_ui:mic=success$" "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/logs/"*-topo_ui-mic/suites.txt 2>/dev/null)" "0:1"
grep -q "context=local/mic -f state=success -f description=the microphone part passed on laptop;" "$GH_CALLS" && ok "kept out with the microphone's part to run: local/mic names the laptop" || fail "kept out, microphone part: $(grep local/mic "$GH_CALLS")"
# A hold waiting in the line when the Mac is kept out runs nothing.
scratch away-hold-wait Apps/TopoHub/HubModel.swift
mkdir -p "$TOPO_VALIDATE_CACHE/slots/1"
lockf -k "$TOPO_VALIDATE_CACHE/slots/1/lock" sh -c "echo \$\$ > '$work/away-hold-wait/held'; exec sleep 60" &
holder=$!
for _ in $(seq 100); do [ -s "$work/away-hold-wait/held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
(cd "$repo" && exec env PATH="$work/bin:$PATH" TOPO_VALIDATE_SLOTS=1 scripts/validate-and-push.sh --hold -- sh -c "echo ran > '$work/away-hold-wait/ran'" > "$work/away-hold-wait/out" 2>&1) &
hold_run=$!
sleep 2; : > "$TOPO_VALIDATE_CACHE/here.off"; sleep 1
kill "$(cat "$work/away-hold-wait/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
wait "$hold_run"; hold_status=$?
out="$(cat "$work/away-hold-wait/out")"
is "a hold waiting when the Mac is kept out: exits 2, its command not run" "$hold_status:$([ -e "$work/away-hold-wait/ran" ] && echo ran)" "2:"
rm -rf "$work"/away*
# The check runs in a login shell, as the suite does: a python3 only the host's profile puts first
# is the one judged, though the caller's PATH finds a good one.
scratch host-profile Apps/TopoHub/HubModel.swift
mkdir -p "$FAKE_HOSTS/laptop/badbin"
printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v python3)" > "$FAKE_HOSTS/laptop/badbin/python3"; chmod +x "$FAKE_HOSTS/laptop/badbin/python3"
echo 'PATH="$HOME/badbin:$PATH"' > "$FAKE_HOSTS/laptop/.bash_profile"
HOST_RETRY=0 TOPO_VALIDATE_HOSTS=laptop validate
is "a host whose profile finds a python3 that does not run: exits 0" "$status" 0
is "a host whose profile finds a python3 that does not run: the suite ran here" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
case "$out" in *"laptop"*"cannot run it"*"badbin/python3"*) ok "a host whose profile finds a python3 that does not run: it is said, with the python3" ;; *) fail "a host whose profile finds a python3 that does not run: $out" ;; esac
rm -rf "$FAKE_HOSTS/laptop/badbin" "$FAKE_HOSTS/laptop/.bash_profile"
# Through a way into the login session, the check is the session's user's: here the wrapper
# runs it in another home, whose profile finds a python3 that does not run, and the ssh user's finds none.
scratch host-session Apps/TopoHub/HubModel.swift
mkdir -p "$work/host-session/bin" "$work/host-session/gui/badbin"
printf '#!/bin/sh\n[ "$1" != -n ] || shift\nexec "$@"\n' > "$work/host-session/bin/sudo"
printf '#!/bin/sh\necho "session $*" >> "%s"\nHOME="%s" exec "$@"\n' "$work/host-session/calls" "$work/host-session/gui" > "$work/host-session/session-run"
printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v python3)" > "$work/host-session/gui/badbin/python3"
echo "PATH=\"$work/host-session/gui/badbin:\$PATH\"" > "$work/host-session/gui/.bash_profile"
chmod +x "$work/host-session/bin/sudo" "$work/host-session/session-run" "$work/host-session/gui/badbin/python3"
PATH="$work/host-session/bin:$PATH" TOPO_VALIDATE_SESSION_RUN="$work/host-session/session-run" HOST_RETRY=0 TOPO_VALIDATE_HOSTS=laptop validate
is "a host whose session's user finds a python3 that does not run: exits 0" "$status" 0
grep -q '^session /bin/bash -lc .*mac-suite.sh --check' "$work/host-session/calls" 2>/dev/null \
  && ok "a host whose session's user finds a python3 that does not run: the check ran through the way in" || fail "the check did not run through the way in: $(cat "$work/host-session/calls" 2>&1)"
case "$out" in *"laptop"*"cannot run it"*"gui/badbin/python3"*) ok "a host whose session's user finds a python3 that does not run: refused, naming that user's python3" ;; *) fail "a host whose session's user finds a python3 that does not run: $out" ;; esac
is "a host whose session's user finds a python3 that does not run: the suite ran here" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
# A Mac whose --check refuses once and then passes: asked again after HOST_RETRY, and the suite
# it then takes runs there; the one asked of it the first time ran here.
scratch host-once Apps/TopoHub/HubModel.swift Womble/x
mkdir -p "$work/host-once/home"
TOPO_VALIDATE_LOGS="$work/host-once/home/Library/Logs/topo-validate"
HOME="$work/host-once/home" HOST_RETRY=0 FAKE_CHECK_ONCE="$work/host-once/refused" TOPO_VALIDATE_HOSTS=laptop validate --suites "topo_unit others"
is "a host refused once: exits 0" "$status" 0
is "a host refused once: asked twice" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 2
is "a host refused once: the first suite ran here" "$(said_on topo_unit)" "$this_mac"
is "a host refused once: the next ran there" "$(said_on others)" laptop
case "$out" in *"laptop cannot run it now, and is asked once more"*"lid is closed"*) ok "a host refused once: it is said, with why" ;; *) fail "a host refused once: $out" ;; esac
# The same with a cooldown of 5 s and suites of 3 s: no second ask before it ends, and the
# suites go on here meanwhile; the first one asked for after it goes there. SECONDS counts whole
# seconds, so a cooldown of N can end anywhere past N-1: the gap asserted is 4.
scratch host-cooldown Apps/TopoHub/HubModel.swift Womble/x
mkdir -p "$work/host-cooldown/home"
TOPO_VALIDATE_LOGS="$work/host-cooldown/home/Library/Logs/topo-validate"
: > "$work/host-cooldown/times"
HOME="$work/host-cooldown/home" HOST_RETRY=5 FAKE_SUITE_SLOW=3 FAKE_CHECK_TIMES="$work/host-cooldown/times" FAKE_CHECK_ONCE="$work/host-cooldown/refused" \
  TOPO_VALIDATE_HOSTS=laptop validate --suites "topo_unit others scripts"
is "a host in its cooldown: exits 0" "$status" 0
is "a host in its cooldown: asked twice" "$(wc -l < "$work/host-cooldown/times" | tr -d ' ')" 2
gap="$(awk 'NR == 1 { a = $1 } NR == 2 { print ($1 - a >= 4) ? "after" : "before" }' "$work/host-cooldown/times")"
is "a host in its cooldown: asked again only once the cooldown was up" "$gap" after
is "a host in its cooldown: the suites went on here meanwhile" "$(said_on topo_unit) $(said_on others)" "$this_mac $this_mac"
is "a host in its cooldown: the next went there" "$(said_on scripts)" laptop
# Refused at both asks: not asked again until HOST_REFUSED_RETRY is up, and every suite runs here.
scratch host-twice Apps/TopoHub/HubModel.swift Womble/x
mkdir -p "$work/host-twice/home"
TOPO_VALIDATE_LOGS="$work/host-twice/home/Library/Logs/topo-validate"
HOME="$work/host-twice/home" HOST_RETRY=0 FAKE_CHECK="the lid is closed" TOPO_VALIDATE_HOSTS=laptop validate --suites "topo_unit others scripts"
is "a host refused twice: exits 0" "$status" 0
is "a host refused twice: asked twice and no more" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 2
is "a host refused twice: every suite ran here" "$(said_on others) $(said_on scripts)" "$this_mac $this_mac"
case "$out" in *"laptop cannot run it again, for the same reasons, and is asked again every 600 s."*) ok "a host refused twice for the same reasons: it is said" ;; *) fail "a host refused twice: $out" ;; esac
is "a host refused twice for the same reasons: the reasons said once" "$(grep -c 'the lid is closed' <<<"$out")" 1
is "a host refused twice: the reasons kept for the next ask" "$(cat "$TOPO_VALIDATE_LOGS/$sha"/*/refusal-laptop 2>/dev/null | tail -n 1)" "error: the lid is closed"
# Refused at every ask with no wait between: still asked for each suite, never dropped, and the
# same reasons said once more after the first, not at every ask.
scratch host-again Apps/TopoHub/HubModel.swift Womble/x
mkdir -p "$work/host-again/home"
TOPO_VALIDATE_LOGS="$work/host-again/home/Library/Logs/topo-validate"
HOME="$work/host-again/home" HOST_RETRY=0 HOST_REFUSED_RETRY=0 FAKE_CHECK="the lid is closed" TOPO_VALIDATE_HOSTS=laptop validate --suites "topo_unit others scripts"
is "a host refused at every ask: exits 0" "$status" 0
is "a host refused at every ask: asked for each suite" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 3
is "a host refused at every ask: every suite ran here" "$(said_on topo_unit) $(said_on others) $(said_on scripts)" "$this_mac $this_mac $this_mac"
is "a host refused at every ask: the same reasons said again once" "$(grep -c 'cannot run it again' <<<"$out")" 1
# Reasons that change between the refusals are said with the new reasons, and kept.
scratch host-changed Apps/TopoHub/HubModel.swift Womble/x
mkdir -p "$work/host-changed/home"
TOPO_VALIDATE_LOGS="$work/host-changed/home/Library/Logs/topo-validate"
printf '%s\n' "the lid is closed" "the lid is closed" "6 GB available, and a suite wants 10" > "$work/host-changed/seq"
HOME="$work/host-changed/home" HOST_RETRY=0 HOST_REFUSED_RETRY=0 FAKE_CHECK_SEQ="$work/host-changed/seq" TOPO_VALIDATE_HOSTS=laptop validate --suites "topo_unit others scripts"
is "a host refused for new reasons: exits 0" "$status" 0
case "$out" in *"laptop cannot run it again, and is asked again every 0 s:"*"6 GB available"*) ok "a host refused for new reasons: the new reasons are said" ;; *) fail "a host refused for new reasons: $out" ;; esac
is "a host refused for new reasons: the same reasons said once, then the new" "$(grep -c 'cannot run it again' <<<"$out")" 2
is "a host refused for new reasons: the new reasons kept" "$(cat "$TOPO_VALIDATE_LOGS/$sha"/*/refusal-laptop | tail -n 1)" "error: 6 GB available, and a suite wants 10"
# A Mac refused twice and mended is asked again once HOST_REFUSED_RETRY is up, and takes the
# next suite: suites of 3 s against a wait of 1 s, so the third suite finds it asked again.
scratch host-mended Apps/TopoHub/HubModel.swift Womble/x
mkdir -p "$work/host-mended/home"
TOPO_VALIDATE_LOGS="$work/host-mended/home/Library/Logs/topo-validate"
printf '%s\n' "the lid is closed" "the lid is closed" ok > "$work/host-mended/seq"
HOME="$work/host-mended/home" HOST_RETRY=0 HOST_REFUSED_RETRY=1 FAKE_SUITE_SLOW=3 FAKE_CHECK_SEQ="$work/host-mended/seq" \
  TOPO_VALIDATE_HOSTS=laptop validate --suites "topo_unit others scripts"
is "a host mended after two refusals: exits 0" "$status" 0
is "a host mended after two refusals: asked three times" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" 3
is "a host mended after two refusals: the first two ran here, the third there" "$(said_on topo_unit) $(said_on others) $(said_on scripts)" "$this_mac $this_mac laptop"
# A pass the connection did not outlive is no result: the suite runs here, and is not red.
scratch host-drop Apps/TopoHub/HubModel.swift
FAKE_DROP=1 TOPO_VALIDATE_HOSTS=laptop validate
is "a host that passed as the connection dropped: exits 0" "$status" 0
is "a host that passed as the connection dropped: the suite ran here" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
is "a host that passed as the connection dropped: one success" "$(posted)" "local/others=success "
case "$out" in *"laptop ended it with no result"*) ok "a host that passed as the connection dropped: it is said" ;; *) fail "a dropped connection: $out" ;; esac
# A Mac busy with another validation: the suite runs here and not beside it.
scratch host-busy Apps/TopoHub/HubModel.swift
mkdir -p "$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
mkdir -p "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1"
lockf -k "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1/lock" sh -c "echo \$\$ > '$work/host-busy/held'; exec sleep 60" &
holder=$!
for _ in $(seq 100); do [ -s "$work/host-busy/held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
HOST_RETRY=0 TOPO_VALIDATE_HOSTS=laptop FAKE_SUITES="others=failure" validate
is "a host busy, red here: exits 1" "$status" 1
grep -q '^busy: every checkout (1) is held by another validation' "$(ls -d "$TOPO_VALIDATE_LOGS/$sha"/*/ | tail -n 1)mac-suite.log" \
  && ok "a host busy: it says busy in the log" || fail "a host busy: no busy line in the log"
case "$out" in *"busy: "*) fail "a host busy, red here: the busy lines are in the summary: $out" ;; *"error: others does not compile"*) ok "a host busy, red here: the summary is the suite's error" ;; *) fail "a host busy, red here: $out" ;; esac
is "a host busy: no ref is left for the commit there" "$(git --git-dir="$FAKE_HOSTS/laptop/Library/Caches/topo-validate/repo.git" for-each-ref refs/validate)" ""
git -C "$repo" commit -q --allow-empty -m again; sha="$(git -C "$repo" rev-parse HEAD)"
TOPO_VALIDATE_HOSTS=laptop validate
is "a host busy: exits 0" "$status" 0
[ -n "$(recorded checkout)" ] && ok "a host busy: the suite ran" || fail "a host busy: the suite ran nowhere"
is "a host busy: the suite ran here" "$(recorded checkout)" "$(cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" && pwd -P)"
[ ! -e "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/checkout" ] && ok "a host busy: its checkout was not touched" || fail "a host busy: its checkout was made under the other run"
kill "$(cat "$work/host-busy/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
# A signal ends the suite there.
scratch host-signal Apps/TopoHub/HubModel.swift
begin "$repo" "$work/host-signal/record" "$work/host-signal/hold" TOPO_VALIDATE_HOSTS=laptop
held="$(cat "$work/host-signal/hold")"
kill -TERM "$run"; wait "$run"
is "a signal with a suite on a host: exits 143" "$?" 143
for _ in $(seq 50); do kill -0 "$held" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
kill -0 "$held" 2>/dev/null && fail "a signal with a suite on a host: the suite is still running there" || ok "a signal with a suite on a host: the suite is ended there"
is "a signal with a suite on a host: nothing pushed" "$(origin_head)" ""
release "$work/host-signal/hold"
is "a signal with a suite on a host: its lock is free" "$(lockf -s -t 0 "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1/lock" echo free 2>&1)" free
# And one that comes before the suite there has begun starts none.
scratch host-early Apps/TopoHub/HubModel.swift
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_CHECK_SLOW=1 FAKE_SUITES=held FAKE_HOLD="$work/host-early/hold" TOPO_VALIDATE_HOSTS=laptop scripts/validate-and-push.sh > "$work/host-early/out" 2>&1) &
run=$!
for _ in $(seq 100); do [ -s "$FAKE_RECORD.checks" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
[ -s "$FAKE_RECORD.checks" ] || fail "a signal before the suite on a host: the host was never asked"
kill -TERM "$run"; wait "$run"
is "a signal before the suite on a host: exits 143" "$?" 143
perl -e 'select(undef,undef,undef,1)'
is "a signal before the suite on a host: no suite began there" "$(recorded suites)$(cat "$work/host-early/hold" 2>/dev/null)" ""
is "a signal before the suite on a host: its lock is free" "$(lockf -s -t 0 "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1/lock" echo free 2>&1)" free

# A Mac lent for two validations at once (slots.count there): two runs in two suites are
# there together, each in a checkout of its own, the first in $cache/checkout; a second suite
# of a name going there is not started beside it and runs here; a run's logs there
# are not pruned under it; and lent for one, a second run runs here.
scratch host-two Apps/TopoHub/HubModel.swift
sibling host-two theirs scripts/janitor.py; theirs="$other"
sibling host-two same Apps/TopoHub/x; same="$other"
there="$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
mkdir -p "$there"; echo 2 > "$there/slots.count"
ran_in() { sed -n 's/^checkout=//p' "$1" 2>/dev/null; }
here_slot() { (cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" 2>/dev/null && pwd -P); }
begin "$repo" "$work/host-two/first" "$work/host-two/first.hold" TOPO_VALIDATE_HOSTS=laptop; first=$run
is "two on a host: the first is in slot 1's checkout" "$(ran_in "$work/host-two/first")" "$(cd "$there/checkout" && pwd -P)"
out="$(cd "$same" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/same.record" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a second suite of one name: its run exits 0" "$status" 0
is "a second suite of one name: it ran here, not beside the first" "$(ran_in "$work/host-two/same.record")" "$(here_slot)"
case "$out" in *"others: laptop is busy with another validation."*) ok "a second suite of one name: the Mac is said busy" ;; *) fail "a second suite of one name: $out" ;; esac
[ ! -e "$there/slots/2/checkout" ] && ok "a second suite of one name: the second checkout there was not made" || fail "a second suite of one name: it took the second checkout there"
# The name's lock alone, held as a validation holds it that has chosen the suite and not yet
# written its slot's record: one of that name is not started there, and no slot is touched.
release "$work/host-two/first.hold"; wait "$first"; is "a second suite of one name: the first exits 0" "$?" 0
rm -rf "$there"/logs/*-others
git -C "$same" commit -q --allow-empty -m "the name alone"
lockf -s -t 0 "$there/suite-others.lock" sh -c "while [ ! -e '$work/host-two/name.done' ]; do perl -e 'select(undef,undef,undef,0.1)'; done" & named=$!
for _ in $(seq 100); do lockf -s -t 0 "$there/suite-others.lock" true 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
slots_before="$(cat "$there"/slots/*/run 2>/dev/null)"
out="$(cd "$same" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/same.record" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a suite's name held with no slot's record: one of that name runs here" "$status:$(ran_in "$work/host-two/same.record")" "0:$(here_slot)"
case "$out" in *"others: laptop is busy with another validation."*) ok "a suite's name held with no slot's record: the Mac is said busy" ;; *) fail "a suite's name held with no slot's record: $out" ;; esac
is "a suite's name held with no slot's record: no slot is touched" "$(cat "$there"/slots/*/run 2>/dev/null)" "$slots_before"
touch "$work/host-two/name.done"; wait "$named" 2>/dev/null
git -C "$repo" commit -q --allow-empty -m "the first again"
begin "$repo" "$work/host-two/first" "$work/host-two/first.hold" TOPO_VALIDATE_HOSTS=laptop; first=$run
# The first run's logs there made the oldest of seven: a run that prunes leaves them.
first_logs="$(ls -d "$there"/logs/*-others)"
for n in 1 2 3 4 5 6; do mkdir -p "$there/logs/old-$n"; done
touch -t 200001010000 "$first_logs"
begin "$theirs" "$work/host-two/second" "$work/host-two/second.hold" TOPO_VALIDATE_HOSTS=laptop; second=$run
is "two on a host: the second is in a checkout of its own there" "$(ran_in "$work/host-two/second")" "$(cd "$there/slots/2/checkout" && pwd -P)"
kill -0 "$(cat "$work/host-two/first.hold")" 2>/dev/null && kill -0 "$(cat "$work/host-two/second.hold")" 2>/dev/null && ok "two on a host: both suites are going at once" || fail "two on a host: one had ended"
[ -d "$first_logs" ] && ok "two on a host: the first run's logs are not pruned under it" || fail "two on a host: the first run's logs were pruned while it ran"
is "two on a host: the logs of runs that are over are pruned to the five newest" "$(ls "$there/logs" | grep -c '^old-')" 4
release "$work/host-two/first.hold"; wait "$first"; is "two on a host: the first exits 0" "$?" 0
release "$work/host-two/second.hold"; wait "$second"; is "two on a host: the second exits 0" "$?" 0
# A suite a killed run left going there keeps its checkout and its name: the record of its
# run, and a process with that run's results in its arguments.
printf 'ghost\nothers\n' > "$there/slots/1/run"
perl -e 'sleep 600' "$there/logs/ghost" left & ghost=$!
until_true listed "$there/logs/ghost " || fail "a suite left going on a host: it was never listed"
# Its results, the oldest there of more than are kept: the runs below prune, and leave them.
mkdir -p "$there/logs/ghost"; for n in 1 2 3 4 5 6; do mkdir -p "$there/logs/newer-$n"; done
touch -t 199901010000 "$there/logs/ghost"
git -C "$same" commit -q --allow-empty -m again
out="$(cd "$same" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/same.record" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a suite left going on a host: one of its name runs here" "$status:$(ran_in "$work/host-two/same.record")" "0:$(here_slot)"
git -C "$theirs" commit -q --allow-empty -m again
out="$(cd "$theirs" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/second" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a suite left going on a host: another suite is not put in its checkout" "$status:$(ran_in "$work/host-two/second")" "0:$(cd "$there/slots/2/checkout" && pwd -P)"
[ -d "$there/logs/ghost" ] && ok "a suite left going on a host: its results are not pruned under it" || fail "a suite left going on a host: its results were pruned while it ran"
kill "$ghost" 2>/dev/null; wait "$ghost" 2>/dev/null
git -C "$same" commit -q --allow-empty -m "once more"
out="$(cd "$same" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/same.record" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "the suite left going ended: its checkout and name are free there" "$status:$(ran_in "$work/host-two/same.record")" "0:$(cd "$there/checkout" && pwd -P)"
[ ! -e "$there/logs/ghost" ] && ok "the suite left going ended: its results are pruned as any" || fail "the suite left going ended: its results are still kept"
# A script killed as it starts its suite: the child it forked for that still has the script's
# own arguments, the run's name last, and is the run still going. The name is this test's own,
# as a real run's is: the host looks for it among every process on the Mac, and a Mac lent for
# two can be running another copy of this test, whose fork would otherwise be this one's.
fork_run="forked-$$"
printf '%s\nothers\n' "$fork_run" > "$there/slots/1/run"
bash -s -- "$sha" fast others "$fork_run" <<<"perl -e 'sleep 600' & echo \$! > '$work/host-two/forked.child'; wait" & forked=$!
until_true listed "-s -- $sha fast others $fork_run\$" || fail "a script killed as its suite starts: its fork was never listed"
git -C "$same" commit -q --allow-empty -m "beside a fork"
out="$(cd "$same" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/same.record" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a script killed as its suite starts: one of its name runs here" "$status:$(ran_in "$work/host-two/same.record")" "0:$(here_slot)"
git -C "$theirs" commit -q --allow-empty -m "beside a fork"
out="$(cd "$theirs" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/second" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a script killed as its suite starts: another suite is not put in its checkout" "$status:$(ran_in "$work/host-two/second")" "0:$(cd "$there/slots/2/checkout" && pwd -P)"
kill "$(cat "$work/host-two/forked.child")" "$forked" 2>/dev/null; wait "$forked" 2>/dev/null
# Lent for one, which is what a Mac with no number is: a second run runs here.
rm -f "$there/slots.count"
git -C "$repo" commit -q --allow-empty -m again
begin "$repo" "$work/host-two/first" "$work/host-two/first.hold" TOPO_VALIDATE_HOSTS=laptop; first=$run
git -C "$theirs" commit -q --allow-empty -m "once more"
out="$(cd "$theirs" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-two/second" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "a host lent for one: a second run's suite runs here" "$status:$(ran_in "$work/host-two/second")" "0:$(here_slot)"
release "$work/host-two/first.hold"; wait "$first" 2>/dev/null

# A hold run on the lent Mac, from a worktree there: it takes that Mac's slot, and a
# validation sent there finds the Mac busy and runs its suite here, by the slot's lock while
# the hold's script lives, and by the slot's record (slots/<n>/suite) once a SIGKILL has ended
# the script with its command still going, the moment between the lock and the command
# included: the script, holding the slot's lock, writes the record naming the keeper before
# the keeper starts anything, so a script gone before that starts nothing and one gone after
# leaves the record standing for the keeper, which starts the command. With the command ended
# the record is
# gone, by its end, a signal or its limit, and the suite runs there again. Lent for two
# (slots.count there, TOPO_VALIDATE_SLOTS not set), the hold has a slot of the two.
unset TOPO_VALIDATE_SLOTS
scratch host-hold Apps/TopoHub/HubModel.swift
sibling host-hold theirs Apps/TopoHub/x; theirs="$other"
there="$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
mkdir -p "$there"
here_slot() { (cd "$TOPO_VALIDATE_CACHE/slots/1/checkout" 2>/dev/null && pwd -P); }
on_laptop() { (cd "$there/checkout" && pwd -P); }
# hold_there <marker> [VAR=value...] — a hold on the lent Mac, its command held until the
# marker is empty; its pid in $holding.
hold_there() {
  local marker="$1"; shift
  : > "$marker"
  (cd "$work" && exec env HOME="$FAKE_HOSTS/laptop" PATH="$work/bin:$PATH" TOPO_VALIDATE_CACHE="$there" "$@" "$repo/scripts/validate-and-push.sh" --hold --limit "${HOLD_THERE_LIMIT:-30m}" -- sh -c "echo \$\$ > '$marker'; while [ -s '$marker' ]; do sleep 0.1; done") > "$marker.out" 2>&1 &
  holding=$!
}
started_there() { until_true test -s "$1" || fail "a hold on the lent Mac: its command never started: $(cat "$1.out")"; }
# sent_there <case> <here|there> — a validation of a new commit of $theirs sent to the lent Mac.
sent_there() {
  git -C "$theirs" commit -q --allow-empty -m "$1"
  out="$(cd "$theirs" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-hold/record" TOPO_VALIDATE_HOSTS=laptop LOCK_WAIT=5 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
  if [ "$2" = here ]; then
    is "$1: a validation's suite runs here" "$status:$(ran_in "$work/host-hold/record")" "0:$(here_slot)"
    case "$out" in *"others: laptop is busy with another validation."*) ok "$1: the Mac is said busy" ;; *) fail "$1: $out" ;; esac
  else
    is "$1: the suite runs on the lent Mac" "$status:$(ran_in "$work/host-hold/record")" "0:$(on_laptop 2>/dev/null || echo none)"
  fi
}
no_record() { until_true eval "[ ! -e '$there/slots/1/suite' ]" && ok "$1: no record is left there" || fail "$1: a record is left: $(cat "$there/slots/1/suite")"; }
sent_there "nothing held there" there
hold_there "$work/host-hold/marker"; started_there "$work/host-hold/marker"
held_pid="$(cat "$work/host-hold/marker")"
until_true eval "[ \"\$(sed -n 1p '$there/slots/1/suite')\" = '$held_pid' ]" && ok "a hold on the lent Mac: its command is on the slot's record there" || fail "a hold on the lent Mac: the record is $(cat "$there/slots/1/suite" 2>/dev/null)"
sent_there "a hold on the lent Mac" here
kill -KILL "$holding"; wait "$holding" 2>/dev/null
kill -0 "$held_pid" 2>/dev/null && ok "a hold killed outright: its command is still running" || fail "a hold killed outright: its command ended"
is "a hold killed outright: the slot's lock is free" "$(lockf -k -s -t 0 "$there/slots/1/lock" echo free 2>&1)" free
sent_there "a hold left going on the lent Mac" here
: > "$work/host-hold/marker"
until_true eval "! kill -0 $held_pid 2>/dev/null" || fail "a hold left going: its command never ended"
no_record "a hold left going, its command ended"
sent_there "the hold over" there
# The moment between the lock and the command. The script writes the record naming its keeper
# while it holds the slot's lock, and the keeper starts nothing until the record names it:
# - the script killed after the record and before the keeper starts the command: the record
#   stands for the keeper, the Mac is busy, and the command starts under it;
# - the script killed before the record, its keeper paused: another hold takes the slot and
#   starts; the keeper, let go, finds the record not its own and starts nothing, writes and
#   removes nothing, so the other hold's record stands, also once its own script is killed.
: > "$work/host-hold/pause"
hold_there "$work/host-hold/marker" FAKE_KEEP_PAUSE="$work/host-hold/pause"
until_true test -e "$work/host-hold/pause.reached" || fail "the keeper's moment: never reached: $(cat "$work/host-hold/marker.out")"
keeper="$(sed -n 1p "$there/slots/1/suite" 2>/dev/null)"
until_true eval "keeper=\$(sed -n 1p '$there/slots/1/suite' 2>/dev/null); [ -n \"\$keeper\" ]"
kill -KILL "$holding"; wait "$holding" 2>/dev/null
is "the keeper's moment, its script killed: the slot's lock is free" "$(lockf -k -s -t 0 "$there/slots/1/lock" echo free 2>&1)" free
kill -0 "$keeper" 2>/dev/null && ok "the keeper's moment: the record names the keeper, which runs" || fail "the keeper's moment: the record is '$keeper'"
sent_there "the keeper's moment, its script killed" here
rm -f "$work/host-hold/pause" "$work/host-hold/pause.reached"
started_there "$work/host-hold/marker"
held_pid="$(cat "$work/host-hold/marker")"
until_true eval "[ \"\$(sed -n 1p '$there/slots/1/suite')\" = '$held_pid' ]" && ok "the keeper's moment, its script gone: the command starts under the record" || fail "the keeper's moment: the record is $(cat "$there/slots/1/suite" 2>/dev/null)"
: > "$work/host-hold/marker"
until_true eval "! kill -0 $held_pid 2>/dev/null"
no_record "the keeper's moment, its command ended"
: > "$work/host-hold/pause"; : > "$work/host-hold/record-pause"
hold_there "$work/host-hold/stale" FAKE_KEEP_PAUSE="$work/host-hold/pause" FAKE_RECORD_PAUSE="$work/host-hold/record-pause"
until_true test -e "$work/host-hold/pause.reached" || fail "a keeper before the record: never reached: $(cat "$work/host-hold/stale.out")"
until_true test -e "$work/host-hold/record-pause.reached" || fail "a script before the record: never reached: $(cat "$work/host-hold/stale.out")"
stale_hold=$holding
stale_keeper="$(pgrep -P "$stale_hold" -f validate-and-push.sh | head -n 1)"
[ -n "$stale_keeper" ] || fail "a keeper before the record: no keeper found"
kill -KILL "$stale_hold"; wait "$stale_hold" 2>/dev/null
rm -f "$work/host-hold/record-pause"
is "a script killed before the record: no record" "$(cat "$there/slots/1/suite" 2>/dev/null)" ""
hold_there "$work/host-hold/marker"; started_there "$work/host-hold/marker"
held_pid="$(cat "$work/host-hold/marker")"
until_true eval "[ \"\$(sed -n 1p '$there/slots/1/suite')\" = '$held_pid' ]" || fail "another hold: its record is $(cat "$there/slots/1/suite" 2>/dev/null)"
rm -f "$work/host-hold/pause"
until_true eval "! kill -0 $stale_keeper 2>/dev/null" && ok "the stale keeper, let go: it ends" || fail "the stale keeper, let go: it still runs"
is "the stale keeper: it started nothing" "$(cat "$work/host-hold/stale")" ""
is "the stale keeper: the other hold's record stands" "$(sed -n 1p "$there/slots/1/suite" 2>/dev/null)" "$held_pid"
kill -KILL "$holding"; wait "$holding" 2>/dev/null
sent_there "the other hold's script killed after a stale keeper" here
: > "$work/host-hold/marker"
until_true eval "! kill -0 $held_pid 2>/dev/null"
no_record "the other hold's command ended"
sent_there "after the keeper's moment" there
# Ended by its end, by a signal, by its limit: no record is left there.
hold_there "$work/host-hold/marker"; started_there "$work/host-hold/marker"
: > "$work/host-hold/marker"; wait "$holding"; is "a hold there that ended: exits 0" "$?" 0
no_record "a hold there that ended"
# (SIGINT is ignored by a job started in the background of a script, so it is not sent here.)
for sig in TERM HUP; do
  hold_there "$work/host-hold/marker"; started_there "$work/host-hold/marker"
  until_true eval "[ \"\$(sed -n 1p '$there/slots/1/suite')\" = \"\$(cat '$work/host-hold/marker')\" ]"
  kill -"$sig" "$holding"; wait "$holding"; is "a hold there sent SIG$sig: exits 143" "$?" 143
  no_record "a hold there sent SIG$sig"
  : > "$work/host-hold/marker"
done
HOLD_THERE_LIMIT=2s hold_there "$work/host-hold/marker"; started_there "$work/host-hold/marker"
wait "$holding"; is "a hold there past its limit: exits 124" "$?" 124
no_record "a hold there past its limit"
: > "$work/host-hold/marker"
# A record whose pid is now another process's: no hold.
printf '%s\nThu Jan  1 00:00:00 1970\nhold\n1800\n' "$$" > "$there/slots/1/suite"
sent_there "a hold's record whose pid began at another time" there
rm -f "$there/slots/1/suite"
# Lent for one, a second hold there waits for the one slot; lent for two, it has the other.
hold_there "$work/host-hold/first"; started_there "$work/host-hold/first"; first_hold=$holding
second_out="$(cd "$work" && HOME="$FAKE_HOSTS/laptop" PATH="$work/bin:$PATH" TOPO_VALIDATE_CACHE="$there" LOCK_WAIT=0 "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo held' 2>&1)" && status=0 || status=$?
is "lent for one: a second hold there waits for the one slot" "$status" 2
echo 2 > "$there/slots.count"
second_out="$(cd "$work" && HOME="$FAKE_HOSTS/laptop" PATH="$work/bin:$PATH" TOPO_VALIDATE_CACHE="$there" LOCK_WAIT=0 "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo held' 2>&1)" && status=0 || status=$?
is "lent for two: a second hold there has the other slot at once" "$status" 0
case "$second_out" in *"Slot 2 is held for"*) ok "lent for two: the second hold is in slot 2" ;; *) fail "lent for two: $second_out" ;; esac
# Lent for two, slot 2 holding a suite another Mac sent, left going without its script: a
# second hold does not take that slot.
mkdir -p "$there/slots/2"; printf 'ghost-%s\nothers\n' "$$" > "$there/slots/2/run"
perl -e 'sleep 600' "$there/logs/ghost-$$" left & ghost=$!
until_true listed "logs/ghost-$$ " || fail "a sent suite left going in slot 2: it was never listed"
second_out="$(cd "$work" && HOME="$FAKE_HOSTS/laptop" PATH="$work/bin:$PATH" TOPO_VALIDATE_CACHE="$there" LOCK_WAIT=0 "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo held' 2>&1)" && status=0 || status=$?
is "a sent suite left going in slot 2: a second hold does not take it" "$status" 2
case "$second_out" in *"slot 2: a suite another Mac sent here (run ghost-$$) is still running without its script"*) ok "a sent suite left going in slot 2: it is named" ;; *) fail "a sent suite left going in slot 2: $second_out" ;; esac
kill "$ghost" 2>/dev/null; wait "$ghost" 2>/dev/null
# The listing read whole: the sent run first in a listing far longer than a pipe holds, which a
# grep that stopped at the first match would end its writer partway through.
second_out="$(cd "$work" && HOME="$FAKE_HOSTS/laptop" PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_LISTING_FIRST="perl -e sleep $there/logs/ghost-$$ left" TOPO_VALIDATE_CACHE="$there" LOCK_WAIT=0 "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo held' 2>&1)" && status=0 || status=$?
is "a sent suite left going, a long listing: a second hold does not take its slot" "$status" 2
rm -f "$there/slots/2/run"
: > "$work/host-hold/first"; wait "$first_hold"; is "lent for two: the first hold exits as its command did" "$?" 0
rm -f "$there/slots.count"

# Under macOS's own bash 3.2, which the script is run by wherever `bash` finds it first: a
# hold there runs its command, and a validation's suite runs here. Bounded, so a keeper that
# never starts what it keeps fails the case rather than the whole test.
mkdir -p "$work/bash32"; ln -sf /bin/bash "$work/bash32/bash"
out32="$(cd "$work" && HOME="$FAKE_HOSTS/laptop" PATH="$work/bash32:$work/bin:$PATH" TOPO_VALIDATE_CACHE="$there" LOCK_WAIT=5 bounded 60 "$repo/scripts/validate-and-push.sh" --hold --limit 30s -- sh -c 'echo "held under bash 3.2"' 2>&1)" && status=0 || status=$?
is "under bash 3.2: a hold there runs its command" "$status:$(grep -c '^held under bash 3.2$' <<< "$out32")" "0:1"
is "under bash 3.2: no record is left there" "$(cat "$there/slots/1/suite" 2>/dev/null)" ""
git -C "$theirs" commit -q --allow-empty -m "bash 3.2"
out32="$(cd "$theirs" && PATH="$work/bash32:$work/bin:$PATH" FAKE_RECORD="$work/host-hold/record32" TOPO_VALIDATE_HOSTS= LOCK_WAIT=5 bounded 120 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "under bash 3.2: a validation's suite runs here" "$status:$(ran_in "$work/host-hold/record32")" "0:$(here_slot)"
# ps answering nothing, once for each pid, when asked when it began: a hold still runs its
# command, under a record naming it, and leaves none.
mkdir -p "$work/nostart"
out_ns="$(cd "$work" && HOME="$FAKE_HOSTS/laptop" PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_START_ONCE="$work/nostart" TOPO_VALIDATE_CACHE="$there" LOCK_WAIT=5 bounded 60 "$repo/scripts/validate-and-push.sh" --hold --limit 30s -- sh -c 'echo "held, its start asked twice"' 2>&1)" && status=0 || status=$?
is "ps answering nothing once: a hold there runs its command" "$status:$(grep -c '^held, its start asked twice$' <<< "$out_ns")" "0:1"
is "ps answering nothing once: no record is left there" "$(cat "$there/slots/1/suite" 2>/dev/null)" ""
# A keeper whose script was killed outright, its command ended while another holds the slot's
# lock: the record is the other's to write over, and the keeper leaves it.
hold_there "$work/host-hold/marker"; started_there "$work/host-hold/marker"
held_pid="$(cat "$work/host-hold/marker")"
until_true eval "[ \"\$(sed -n 1p '$there/slots/1/suite')\" = '$held_pid' ]" || fail "a stale keeper: the record is $(cat "$there/slots/1/suite" 2>/dev/null)"
stale_keeper="$(ps -o ppid= -p "$held_pid" | tr -d ' ')"
kill -KILL "$holding"; wait "$holding" 2>/dev/null
: > "$work/host-hold/other"
lockf -k -s -t 5 "$there/slots/1/lock" sh -c "echo taken > '$work/host-hold/other'; while [ -s '$work/host-hold/other' ]; do perl -e 'select(undef,undef,undef,0.1)'; done" & other_lock=$!
until_true test -s "$work/host-hold/other" || fail "a stale keeper: the other never took the lock"
: > "$work/host-hold/marker"
until_true eval "! kill -0 $held_pid 2>/dev/null" || fail "a stale keeper: its command never ended"
until_true eval "! kill -0 $stale_keeper 2>/dev/null" || fail "a stale keeper: it never ended"
is "a stale keeper, the lock another's: the record stands for the other to write over" "$(sed -n 1p "$there/slots/1/suite" 2>/dev/null)" "$held_pid"
: > "$work/host-hold/other"; wait "$other_lock" 2>/dev/null
sent_there "a record naming a command that has ended" there
rm -f "$there/slots/1/suite"
# The readers on a Mac where ps cannot answer: a hold's command left going by a SIGKILL of its
# script is still read as holding the slot, and a sent suite left going as going.
mkdir -p "$work/blindps"
hold_there "$work/host-hold/marker"; started_there "$work/host-hold/marker"
held_pid="$(cat "$work/host-hold/marker")"
until_true eval "[ \"\$(sed -n 1p '$there/slots/1/suite')\" = '$held_pid' ]" || fail "ps blind: the record is $(cat "$there/slots/1/suite" 2>/dev/null)"
kill -KILL "$holding"; wait "$holding" 2>/dev/null
: > "$work/blindps/lstart"
PATH="$work/psbin:$PATH" FAKE_PS_HOME="$FAKE_HOSTS/laptop" FAKE_PS_NO_START="$work/blindps/lstart" FAKE_PS_NO_LISTING="$work/blindps/args" sent_there "ps blind, a hold left going there" here
rm -f "$work/blindps/lstart"
: > "$work/host-hold/marker"
until_true eval "! kill -0 $held_pid 2>/dev/null" || fail "ps blind: the command never ended"
no_record "ps blind, the command ended"
echo 2 > "$there/slots.count"
hold_there "$work/host-hold/first"; started_there "$work/host-hold/first"; first_hold=$holding
mkdir -p "$there/slots/2"; printf 'ghost-%s\nothers\n' "$$" > "$there/slots/2/run"
: > "$work/blindps/args"
second_out="$(cd "$work" && HOME="$FAKE_HOSTS/laptop" PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_HOME="$FAKE_HOSTS/laptop" FAKE_PS_NO_LISTING="$work/blindps/args" TOPO_VALIDATE_CACHE="$there" LOCK_WAIT=0 bounded 60 "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo held' 2>&1)" && status=0 || status=$?
rm -f "$work/blindps/args"
is "ps blind, a sent suite's record in slot 2: a second hold does not take it" "$status" 2
rm -f "$there/slots/2/run"
: > "$work/host-hold/first"; wait "$first_hold"
rm -f "$there/slots.count"

# And where ps cannot list the lent Mac's processes: a sent suite on its slot's record reads as
# still going, so the suite runs here; and none of the logs past the five newest is removed,
# since any of them may be a run's that is still going.
: > "$work/blindps/args"
mkdir -p "$there/slots/1"; printf 'ghost-%s\nothers\n' "$$" > "$there/slots/1/run"
PATH="$work/psbin:$PATH" FAKE_PS_HOME="$FAKE_HOSTS/laptop" FAKE_PS_NO_LISTING="$work/blindps/args" sent_there "ps blind, a sent suite on record there" here
rm -f "$there/slots/1/run"
mkdir -p "$there/logs"; for n in 1 2 3 4 5 6 7; do mkdir -p "$there/logs/old-$n"; done
PATH="$work/psbin:$PATH" FAKE_PS_HOME="$FAKE_HOSTS/laptop" FAKE_PS_NO_LISTING="$work/blindps/args" sent_there "ps blind, old logs there" there
is "ps blind, old logs there: none is removed" "$(ls "$there/logs" | grep -c '^old-')" 7
rm -f "$work/blindps/args"; rm -rf "$there/logs"/old-*

# A Mac lent while a run waits here: its next look reads the hosts file again, and the suite
# it waited for runs there, with the run here ahead of it still in its suite.
scratch host-lent-mid Apps/TopoHub/HubModel.swift
sibling host-lent-mid theirs Apps/TopoHub/x; theirs="$other"
there="$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
begin "$repo" "$work/host-lent-mid/first" "$work/host-lent-mid/first.hold"; first=$run
(cd "$theirs" && exec env PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-lent-mid/second" scripts/validate-and-push.sh > "$work/host-lent-mid/second.out" 2>&1) &
second=$!
until_true grep -q 'Waiting for' "$work/host-lent-mid/second.out" || fail "a Mac lent mid-wait: the second run never waited: $(cat "$work/host-lent-mid/second.out")"
is "a Mac lent mid-wait: nothing was asked of it before the lend" "$(grep -c . "$SSH_CALLS")" 0
printf 'laptop\n' > "$TOPO_VALIDATE_CACHE/hosts"
wait "$second"; is "a Mac lent mid-wait: the waiting run exits 0" "$?" 0
is "a Mac lent mid-wait: its suite ran there" "$(ran_in "$work/host-lent-mid/second")" "$(cd "$there/checkout" && pwd -P)"
case "$(cat "$work/host-lent-mid/second.out")" in *"Lent now: laptop"*) ok "a Mac lent mid-wait: the run says so" ;; *) fail "a Mac lent mid-wait: $(cat "$work/host-lent-mid/second.out")" ;; esac
kill -0 "$(cat "$work/host-lent-mid/first.hold")" 2>/dev/null && ok "a Mac lent mid-wait: the run ahead was still in its suite here" || fail "a Mac lent mid-wait: the run ahead had ended"
release "$work/host-lent-mid/first.hold"; wait "$first"; is "a Mac lent mid-wait: the run ahead exits 0" "$?" 0
rm -f "$TOPO_VALIDATE_CACHE/hosts"
# topo_ui waiting here when a Mac is lent: it goes as its two parts, the quiet one there at
# once and the microphone's here once topo_ui's name is free, one status.
scratch host-lent-ui Apps/Client/SettingsView.swift
sibling host-lent-ui theirs Apps/Client/SettingsView.swift Apps/Client/Other.swift; theirs="$other"
there="$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
begin "$repo" "$work/host-lent-ui/first" "$work/host-lent-ui/first.hold" FAKE_HOLD_SUITE=topo_ui; first=$run
(cd "$theirs" && exec env PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-lent-ui/second" scripts/validate-and-push.sh > "$work/host-lent-ui/second.out" 2>&1) &
second=$!
until_true grep -q 'Waiting for' "$work/host-lent-ui/second.out" || fail "topo_ui waiting, a Mac lent: never waited: $(cat "$work/host-lent-ui/second.out")"
printf 'laptop\n' > "$TOPO_VALIDATE_CACHE/hosts"
until_true grep -q 'topo_ui:quiet: success' "$work/host-lent-ui/second.out" && ok "topo_ui waiting, a Mac lent: its quiet part ran there" || fail "topo_ui waiting, a Mac lent: $(cat "$work/host-lent-ui/second.out")"
kill -0 "$second" 2>/dev/null && ok "topo_ui waiting, a Mac lent: the microphone's part still waits for the name here" || fail "topo_ui waiting, a Mac lent: the run ended with the name held"
release "$work/host-lent-ui/first.hold"; wait "$first"
wait "$second"; is "topo_ui waiting, a Mac lent: exits 0" "$?" 0
is "topo_ui waiting, a Mac lent: the microphone's part ran here, last" "$(sed -n 's/^suites=//p' "$work/host-lent-ui/second")" "topo_unit topo_ui:quiet others topo_ui:mic"
theirs_sha="$(git -C "$theirs" rev-parse HEAD)"
is "topo_ui waiting, a Mac lent: one status, a success" "$(grep -c "^api --silent -X POST repos/samdu/topo/statuses/$theirs_sha -f context=local/topo_ui " "$GH_CALLS"):$(sed -n "s|^api --silent -X POST repos/samdu/topo/statuses/$theirs_sha -f context=local/topo_ui -f state=\([a-z]*\) .*|\1|p" "$GH_CALLS")" "1:success"
rm -f "$TOPO_VALIDATE_CACHE/hosts"
# A Mac taken back between looks: asked nothing more, and the suite runs here.
scratch host-taken-back Apps/TopoHub/HubModel.swift
there="$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
mkdir -p "$there/slots/1"
lockf -k "$there/slots/1/lock" sh -c "echo \$\$ > '$work/host-taken-back/held'; exec sleep 120" & mac_holder=$!
begin "$repo" "$work/host-taken-back/first" "$work/host-taken-back/first.hold" TOPO_VALIDATE_HOSTS=; first=$run
printf 'laptop\n' > "$TOPO_VALIDATE_CACHE/hosts"
sibling host-taken-back theirs Apps/TopoHub/x; theirs="$other"
(cd "$theirs" && exec env PATH="$work/bin:$PATH" FAKE_RECORD="$work/host-taken-back/second" HOST_RETRY=1 scripts/validate-and-push.sh > "$work/host-taken-back/second.out" 2>&1) &
second=$!
until_true grep -q 'laptop is busy' "$work/host-taken-back/second.out" || fail "a Mac taken back: it was never asked: $(cat "$work/host-taken-back/second.out")"
rm -f "$TOPO_VALIDATE_CACHE/hosts"
until_true grep -q 'Lent now: none' "$work/host-taken-back/second.out" || fail "a Mac taken back: the run never read it gone: $(cat "$work/host-taken-back/second.out")"
asked="$(grep -c '^laptop bash -s' "$SSH_CALLS")"
perl -e 'select(undef,undef,undef,3)'
is "a Mac taken back: asked nothing more" "$(grep -c '^laptop bash -s' "$SSH_CALLS")" "$asked"
release "$work/host-taken-back/first.hold"; wait "$first"
wait "$second"; is "a Mac taken back: the run exits 0" "$?" 0
is "a Mac taken back: its suite ran here" "$(ran_in "$work/host-taken-back/second")" "$(here_slot)"
kill "$(cat "$work/host-taken-back/held")" "$mac_holder" 2>/dev/null; wait "$mac_holder" 2>/dev/null
export TOPO_VALIDATE_SLOTS=2

# main is never pushed from here, and a detached HEAD has no branch to push to.
scratch main docs/design.md
git -C "$repo" checkout -q main
validate
is "on main: exits 2" "$status" 2
git -C "$repo" checkout -q --detach topic
validate
is "detached: exits 2" "$status" 2


# The line for the one checkout. A run that waits is in it, and the checkout goes to whoever
# has waited longest: the second run here looks five times as often as the first, and would
# have the checkout nearly every time were it only a matter of who asks first.
export TOPO_VALIDATE_SLOTS=1
tickets() { ls -1 "$TOPO_VALIDATE_CACHE/queue" 2>/dev/null | grep -E '^[0-9]{16}-[0-9]{7}$' | env LC_ALL=C sort | tr '\n' ' '; }
ticket_of() { tickets | tr ' ' '\n' | grep -- "-0*$1\$" || true; }
has_ticket() { [ -n "$(ticket_of "$1")" ]; }
no_ticket() { [ -z "$(ticket_of "$1")" ]; }
reached() { [ -s "$1" ]; }
# said <file> <words>: a waiting run takes its ticket before it says it waits, so what it says
# is read once it has said it.
said() { grep -q -- "$2" "$1"; }
# waiter <directory> <name> [VAR=value...] — a run there in the background that will be held
# in its suite once it has one; its pid in $run, its marker $work/line/<name>.hold.
waiter() {
  local at="$1" name="$2"; shift 2
  : > "$work/line/$name.hold"
  (cd "$at" && exec env PATH="$work/bin:$PATH" FAKE_SUITES=held FAKE_RECORD="$work/line/$name" FAKE_HOLD="$work/line/$name.hold" "$@" scripts/validate-and-push.sh > "$work/line/$name.out" 2>&1) &
  run=$!
}
scratch line Apps/Client/SettingsView.swift
sibling line theirs Apps/TopoHub/HubModel.swift
theirs="$other"
sibling line later scripts/janitor.py
later="$other"
begin "$repo" "$work/line/first" "$work/line/first.hold" FAKE_HOLD_SUITE=topo_unit
first=$run
is "the first run, nobody waiting: it took no place in the line" "$(tickets)" ""
clock() { perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e 'printf "%.0f", clock_gettime(CLOCK_MONOTONIC) * 1e6'; }
clock_before="$(clock)"
waiter "$theirs" a LOCK_POLL=5; a=$run
until_true has_ticket "$a" || fail "the line: a run that waits has no ticket: $(cat "$work/line/a.out")"
a_ticket="$(ticket_of "$a")"
# Its place is by the clock that is never set, not the time of day, which can be put back.
a_at="$((10#${a_ticket%%-*}))"
[ "$a_at" -ge "$clock_before" ] && [ "$a_at" -le "$(clock)" ] && ok "the line: a ticket is named by the clock that counts from this Mac's start" || fail "the line: the ticket $a_ticket is not between $clock_before and $(clock)"
waiter "$later" b LOCK_POLL=1; b=$run
until_true has_ticket "$b" || fail "the line: a second run that waits has no ticket: $(cat "$work/line/b.out")"
is "the line: in the order they came" "$(tickets)" "$a_ticket $(ticket_of "$b") "
until_true said "$work/line/b.out" 'Waiting for a checkout' || true
case "$(cat "$work/line/b.out")" in *"Waiting for a checkout (1 ahead in the line, the first theirs "*) ok "the line: the second says who is ahead" ;; *) fail "the line: $(cat "$work/line/b.out")" ;; esac
# A run whose ticket was taken for dead puts it back, under its own name.
rm -f "$TOPO_VALIDATE_CACHE/queue/$a_ticket"
until_true has_ticket "$a" || fail "a ticket removed under a live run: not put back"
is "a ticket removed under a live run: back under its own name" "$(ticket_of "$a")" "$a_ticket"
release "$work/line/first.hold"; wait "$first" 2>/dev/null
until_true reached "$work/line/a.hold" || fail "the line: the run that came first never had the checkout: $(cat "$work/line/a.out")"
[ ! -s "$work/line/b.hold" ] && ok "the line: the run that came first has the checkout, the later one waits" || fail "the line: the later run took the checkout first"
is "the line: a run that let the slot go between its suites ran the rest before those behind it" "$(sed -n 's/^suites=//p' "$work/line/first")" "topo_unit topo_ui others"
is "the line: the one with the checkout is out of it" "$(tickets)" "$(ticket_of "$b") "
release "$work/line/a.hold"; wait "$a"; is "the line: the first to come exits 0" "$?" 0
until_true reached "$work/line/b.hold" || fail "the line: the later run never had the checkout: $(cat "$work/line/b.out")"
release "$work/line/b.hold"; wait "$b"; is "the line: the later run exits 0" "$?" 0
is "the line: empty when all are done" "$(tickets)" ""

# A run of launch goes ahead of one that came before it, and stops no suite.
begin "$repo" "$work/line/first" "$work/line/first.hold" FAKE_HOLD_SUITE=topo_unit
first=$run
waiter "$theirs" a LOCK_POLL=1; a=$run
until_true has_ticket "$a" || fail "launch in the line: the run before it has no ticket: $(cat "$work/line/a.out")"
: > "$work/line/l.hold"
(cd "$later" && exec env PATH="$work/bin:$PATH" FAKE_SUITES=held FAKE_RECORD="$work/line/l" FAKE_HOLD="$work/line/l.hold" LOCK_POLL=1 scripts/validate-and-push.sh --suites launch > "$work/line/l.out" 2>&1) &
l=$!
until_true has_ticket "$l" || fail "launch in the line: it has no ticket: $(cat "$work/line/l.out")"
is "launch in the line: before the run that came first" "$(tickets)" "$(ticket_of "$l") $(ticket_of "$a") "
# With a suite beside it that is not topo_unit, it is a run like the rest.
: > "$work/line/m.hold"
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_SUITES=held FAKE_RECORD="$work/line/m" FAKE_HOLD="$work/line/m.hold" LOCK_POLL=1 scripts/validate-and-push.sh --suites "launch others" > "$work/line/m.out" 2>&1) &
m=$!
until_true has_ticket "$m" || fail "launch with others: it has no ticket: $(cat "$work/line/m.out")"
is "launch with others in the line: behind the run that came first" "$(tickets)" "$(ticket_of "$l") $(ticket_of "$a") $(ticket_of "$m") "
kill -TERM "$m"; wait "$m" 2>/dev/null
[ ! -s "$work/line/l.hold" ] && ok "launch in the line: the suite running goes on" || fail "launch in the line: it ran beside the suite that had the checkout"
release "$work/line/first.hold"
until_true reached "$work/line/l.hold" || fail "launch in the line: it never had the checkout: $(cat "$work/line/l.out")"
[ ! -s "$work/line/a.hold" ] && ok "launch in the line: it has the checkout next" || fail "launch in the line: the run before it went first"
release "$work/line/l.hold"; wait "$l"; is "launch in the line: exits 0" "$?" 0
until_true reached "$work/line/a.hold" || fail "launch in the line: the run behind it never had the checkout: $(cat "$work/line/a.out")"
release "$work/line/a.hold"; wait "$a"; wait "$first" 2>/dev/null
is "launch in the line: empty when all are done" "$(tickets)" ""
# With topo_unit it goes ahead too, and keeps its place between the two.
begin "$repo" "$work/line/first" "$work/line/first.hold" FAKE_HOLD_SUITE=topo_unit
first=$run
waiter "$theirs" a LOCK_POLL=1; a=$run
until_true has_ticket "$a" || fail "launch and topo_unit: the run before it has no ticket: $(cat "$work/line/a.out")"
(cd "$later" && exec env PATH="$work/bin:$PATH" FAKE_RECORD="$work/line/u" LOCK_POLL=1 scripts/validate-and-push.sh --suites "launch topo_unit" > "$work/line/u.out" 2>&1) &
u=$!
until_true has_ticket "$u" || fail "launch and topo_unit: it has no ticket: $(cat "$work/line/u.out")"
is "launch and topo_unit in the line: before the run that came first" "$(tickets)" "$(ticket_of "$u") $(ticket_of "$a") "
release "$work/line/first.hold"
until_true reached "$work/line/a.hold" || fail "launch and topo_unit: the run behind never had the checkout: $(cat "$work/line/a.out")"
is "launch and topo_unit in the line: both ran before the run behind began" "$(sed -n 's/^suites=//p' "$work/line/u")" "launch topo_unit"
wait "$u"; is "launch and topo_unit in the line: exits 0" "$?" 0
release "$work/line/a.hold"; wait "$a"; wait "$first" 2>/dev/null
is "launch and topo_unit in the line: empty when all are done" "$(tickets)" ""

# What is in the line and is not a run that waits holds nobody: a ticket of a pid that is
# gone, one of a pid that began at another time, one of no length and one of one line are
# each removed; a file of another name is left; and a ticket of a live process ahead is
# waited behind, by name, until that process ends.
q="$TOPO_VALIDATE_CACHE/queue"
began() { env LC_ALL=C TZ=UTC ps -o lstart= -p "$1"; }
sleep 30 & gone=$!; gone_began="$(began "$gone")"; kill "$gone"; wait "$gone" 2>/dev/null
sleep 600 & alive=$!
printf '%s\n%s\n%s\n' "$gone" "$gone_began" "ended 0000001" > "$q/0000000000000001-0000001"
printf '%s\n%s\n%s\n' "$alive" "Thu Jan  1 00:00:00 1970" "another 0000002" > "$q/0000000000000002-0000002"
: > "$q/0000000000000003-0000003"
echo "$alive" > "$q/0000000000000004-0000004"
echo keep > "$q/notes"; echo keep > "$q/.new.99999"; echo keep > "$q/0000000000000005-5"
LOCK_WAIT=0 validate
is "dead tickets ahead: the run waits for nothing" "$status" 0
is "dead tickets ahead: each is removed" "$(tickets)" ""
is "dead tickets ahead: what is not a ticket is left" "$(ls -A "$q" | env LC_ALL=C sort | tr '\n' ' ')" ".new.99999 0000000000000005-5 notes "
printf '%s\n%s\n%s\n' "$alive" "$(began "$alive")" "ahead 0000006" > "$q/0000000000000006-0000006"
LOCK_WAIT=2 validate
is "a live ticket ahead: exits 2" "$status" 2
case "$out" in *"Waiting for a checkout (1 ahead in the line, the first ahead 0000006, pid "*")"*) ok "a live ticket ahead: it is waited behind, by name" ;; *) fail "a live ticket ahead: $out" ;; esac
is "a live ticket ahead: no suite ran" "$(recorded suites)" ""
is "a wait that ran out: the run's own ticket is gone, the one ahead left" "$(tickets)" "0000000000000006-0000006 "
# A signal while in the line.
waiter "$theirs" term; term=$run
until_true has_ticket "$term" || fail "a signal in the line: the run never took a place: $(cat "$work/line/term.out")"
kill -TERM "$term"; wait "$term"; is "a signal in the line: exits 143" "$?" 143
is "a signal in the line: its ticket is gone" "$(ticket_of "$term")" ""
kill "$alive"; wait "$alive" 2>/dev/null
LOCK_WAIT=0 validate
is "the process ahead ended: the run waits for nothing" "$status" 0
is "the process ahead ended: its ticket is removed" "$(tickets)" ""
# A ticket written in the very second its process began, its start read back nonblank and
# matching, is a live run: the later run waits behind it, by name.
# The ps on PATH says every live process began in the one second FAKE_LSTART names, this run
# and the ticket's included, so the ticket is of this run's own second whatever the clock does.
export FAKE_LSTART="Mon Nov  9 08:00:00 2026"
sleep 600 & fresh=$!
printf '%s\n%s\n%s\n' "$fresh" "$FAKE_LSTART" "fresh 0000009" > "$q/0000000000000009-0000009"
PATH="$work/psbin:$PATH" LOCK_WAIT=2 validate
unset FAKE_LSTART
kill "$fresh"; wait "$fresh" 2>/dev/null
is "a ticket of this second: exits 2" "$status" 2
case "$out" in *"Waiting for a checkout (1 ahead in the line, the first fresh 0000009, pid $fresh)"*) ok "a ticket of this second: its run is live, and waited behind" ;; *) fail "a ticket of this second: $out" ;; esac
rm -f "$q/0000000000000009-0000009"
# The line's lock held past QUEUE_WAIT, and nothing else moving: each look that cannot have it
# is charged QUEUE_WAIT and sleeps no LOCK_POLL of its own, so with LOCK_WAIT 10, QUEUE_WAIT 1
# and LOCK_POLL 30 the run gives up at its eleventh try for the lock, the ten before it having
# spent the allowance, and sleeps no look. Charged LOCK_POLL it would give up at its second try;
# sleeping it, it would sleep. Counted by a `lockf` that notes each try for the line's lock and a
# `sleep` that notes each look, not off the clock.
mkdir -p "$work/lockbin"
cat > "$work/lockbin/lockf" <<'LOCKF'
#!/usr/bin/env bash
[ "$*" != "-s -t $QUEUE_WAIT 5" ] || echo try >> "$TRIES"
exec /usr/bin/lockf "$@"
LOCKF
cat > "$work/lockbin/sleep" <<'SLEEP'
#!/usr/bin/env bash
[ "$*" != "$LOCK_POLL" ] || echo look >> "$TRIES.looks"
exec /bin/sleep "$@"
SLEEP
chmod +x "$work/lockbin/lockf" "$work/lockbin/sleep"
tries() { echo "$(grep -c . "$TRIES" 2>/dev/null) tries, $(grep -c . "$TRIES.looks" 2>/dev/null) looks"; }
perl -MFcntl=:flock -e 'open(my $l, ">>", $ARGV[0]) or die; flock($l, LOCK_EX) or die; open(my $m, ">", $ARGV[1]); print $m "$$\n"; close $m; sleep 600' \
  "$TOPO_VALIDATE_CACHE/queue.lock" "$work/line/queue-held" & queue_lock=$!
until_true reached "$work/line/queue-held" || fail "the line's lock held: never taken"
export TRIES="$work/line/queue.tries"; : > "$TRIES"; : > "$TRIES.looks"
PATH="$work/lockbin:$PATH" LOCK_WAIT=10 QUEUE_WAIT=1 LOCK_POLL=30 validate
is "the line's lock held: exits 2" "$status" 2
case "$out" in *"gave up after waiting 0 min, the last of it for a checkout (the line, being read by another run)"*) ok "the line's lock held: it gives up, saying the line is being read" ;; *) fail "the line's lock held: $out" ;; esac
is "the line's lock held: each look is charged QUEUE_WAIT" "$(tries)" "11 tries, 0 looks"
is "the line's lock held: no suite ran" "$(recorded suites)" ""
: > "$TRIES"; : > "$TRIES.looks"
held_out="$(cd "$work" && PATH="$work/lockbin:$work/bin:$PATH" LOCK_WAIT=10 QUEUE_WAIT=1 LOCK_POLL=30 "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo held' 2>&1)" && status=0 || status=$?
out="$held_out"
is "a hold, the line's lock held: exits 2" "$status" 2
case "$held_out" in *held) fail "a hold, the line's lock held: its command ran" ;; *"gave up after waiting 0 min, the last of it for a checkout (the line, being read by another run)"*) ok "a hold, the line's lock held: it gives up, saying the line is being read" ;; *) fail "a hold, the line's lock held: $held_out" ;; esac
is "a hold, the line's lock held: each look is charged QUEUE_WAIT" "$(tries)" "11 tries, 0 looks"
kill "$queue_lock"; wait "$queue_lock" 2>/dev/null
is "the line's lock held: no ticket is left" "$(tickets)" ""
# The line moving is counted in looks, as the allowance is, and not off the clock, which a
# loaded Mac stretches: a `sleep` that notes each look's wait in POLLS and, at the look of a
# step's number, runs that step (`step <n> <command>` after `steps <name>`), and ends the run at
# the twentieth look so one that never moves fails here.
mkdir -p "$work/stepbin"
cat > "$work/stepbin/sleep" <<'SLEEP'
#!/usr/bin/env bash
if [ "$*" = "$LOCK_POLL" ]; then
  echo look >> "$POLLS"
  n="$(wc -l < "$POLLS" | tr -d ' ')"
  [ ! -x "$STEPS/$n" ] || "$STEPS/$n"
  [ "$n" -lt 20 ] || { kill -TERM "$PPID"; exit 1; }
fi
exec /bin/sleep "$@"
SLEEP
chmod +x "$work/stepbin/sleep"
steps() { STEPS="$work/steps/$1"; rm -rf "$STEPS"; mkdir -p "$STEPS"; POLLS="$STEPS.looks"; : > "$POLLS"; export STEPS POLLS; }
step() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$STEPS/$1"; chmod +x "$STEPS/$1"; }
looks() { wc -l < "$POLLS" 2>/dev/null | tr -d ' '; }
# A line that moves: two runs ahead, each served after three of the four looks the allowance
# holds, so the whole wait is six looks and no part of it four. The run keeps its place and has
# the checkout, where a run sent away at the allowance would come back behind every run that
# began since.
two_ahead() {
  sleep 600 & first_ahead=$!
  sleep 600 & second_ahead=$!
  printf '%s\n%s\n%s\n' "$first_ahead" "$(began "$first_ahead")" "ahead 0000007" > "$q/0000000000000007-0000007"
  printf '%s\n%s\n%s\n' "$second_ahead" "$(began "$second_ahead")" "ahead 0000008" > "$q/0000000000000008-0000008"
  steps "$1"; step 3 "kill $first_ahead"; step 6 "kill $second_ahead"
}
two_ahead moving
PATH="$work/stepbin:$PATH" LOCK_WAIT=4 validate
kill "$first_ahead" "$second_ahead" 2>/dev/null; wait "$first_ahead" "$second_ahead" 2>/dev/null
is "a line that moves: the run waits it out and exits 0" "$status" 0
case "$out" in *"Waiting for a checkout (2 ahead in the line, the first ahead 0000007, "*"Waiting for a checkout (1 ahead in the line, the first ahead 0000008, "*) ok "a line that moves: it waited behind each in turn" ;; *) fail "a line that moves: $out" ;; esac
is "a line that moves: six looks, past the allowance of four" "$(looks)" 6
is "a line that moves: its suite ran" "$(recorded suites)" "topo_unit topo_ui others"
# A hold through a line that moves keeps its place the same way.
two_ahead moving-hold
held_out="$(cd "$work" && PATH="$work/stepbin:$work/bin:$PATH" LOCK_WAIT=4 "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo held' 2>&1)" && status=0 || status=$?
kill "$first_ahead" "$second_ahead" 2>/dev/null; wait "$first_ahead" "$second_ahead" 2>/dev/null
out="$held_out"
is "a hold through a line that moves: exits 0" "$status" 0
case "$held_out" in *held) ok "a hold through a line that moves: its command ran" ;; *) fail "a hold through a line that moves: $held_out" ;; esac
is "a hold through a line that moves: six looks, past the allowance of four" "$(looks)" 6
# The slot changing hands is the line moving, with nobody ahead in it: the slot is held for
# three looks of the four, then by another for three, then let go.
mkdir -p "$TOPO_VALIDATE_CACHE/slots/1"
lockf -k "$TOPO_VALIDATE_CACHE/slots/1/lock" sh -c "echo \$\$ > '$q/../slot-held'; exec sleep 60" &
slot_lock=$!
until_true reached "$q/../slot-held" || fail "the slot changing hands: the slot was never held"
echo "one 0000009, pid 9, since 00:00" > "$TOPO_VALIDATE_CACHE/slots/1/holder"
steps slot-hands
step 3 "echo 'another 0000010, pid 10, since 00:01' > '$TOPO_VALIDATE_CACHE/slots/1/holder'"
step 6 "rm -f '$TOPO_VALIDATE_CACHE/slots/1/holder'; kill \"\$(cat '$q/../slot-held')\""
PATH="$work/stepbin:$PATH" LOCK_WAIT=4 validate
kill "$(cat "$q/../slot-held")" 2>/dev/null; wait "$slot_lock" 2>/dev/null; rm -f "$q/../slot-held"
is "the slot changing hands: the run waits it out and exits 0" "$status" 0
case "$out" in *"Waiting for a checkout (slot 1: one 0000009, "*) ok "the slot changing hands: it waited for the slot, nobody ahead" ;; *) fail "the slot changing hands: $out" ;; esac
is "the slot changing hands: six looks, past the allowance of four" "$(looks)" 6
# A run whose one suite left is a sibling's waits for that suite's name, not a slot, and the
# slot changing hands under the sibling is the line moving there too: topo_ui's name and the
# slot are held by one run, then another, then a third, each for two looks of the three the
# allowance holds, and then let go, so the whole wait is seven looks, past twice the allowance,
# and no part of it is the allowance.
lockf -k "$TOPO_VALIDATE_CACHE/slots/1/lock" lockf -k "$TOPO_VALIDATE_CACHE/suite-topo_ui.lock" sh -c "echo \$\$ > '$q/../name-held'; exec sleep 60" &
name_lock=$!
until_true reached "$q/../name-held" || fail "a suite's name changing hands: the name was never held"
echo "one 0000012, pid 12, since 00:00" > "$TOPO_VALIDATE_CACHE/slots/1/holder"
echo "one 0000012, pid 12, slot 1, since 00:00" > "$TOPO_VALIDATE_CACHE/suite-topo_ui.holder"
steps name-hands
step 2 "echo 'another 0000013, pid 13, since 00:01' > '$TOPO_VALIDATE_CACHE/slots/1/holder'"
step 4 "echo 'a third 0000014, pid 14, since 00:02' > '$TOPO_VALIDATE_CACHE/slots/1/holder'"
step 6 "echo 'a fourth 0000015, pid 15, since 00:03' > '$TOPO_VALIDATE_CACHE/slots/1/holder'"
step 7 "rm -f '$TOPO_VALIDATE_CACHE/slots/1/holder'; kill \"\$(cat '$q/../name-held')\""
PATH="$work/stepbin:$PATH" LOCK_WAIT=3 validate --suites topo_ui
kill "$(cat "$q/../name-held")" 2>/dev/null; wait "$name_lock" 2>/dev/null; rm -f "$q/../name-held"
is "a suite's name changing hands: the run waits it out and exits 0" "$status" 0
case "$out" in *"Waiting for a suite (topo_ui: one 0000012, "*) ok "a suite's name changing hands: it waited for the name" ;; *) fail "a suite's name changing hands: $out" ;; esac
is "a suite's name changing hands: seven looks, past twice the allowance of three" "$(looks)" 7
is "a suite's name changing hands: its suite ran" "$(recorded suites)" "topo_ui"
# The allowance is counted in looks, LOCK_POLL seconds each, so whether a run gave up on time
# is counted the same way rather than read off the clock, which a loaded Mac's start-up alone
# can outrun: a `sleep` that notes each look's wait, and ends the run at the tenth, so a run
# that never gives up fails here rather than holding the test.
mkdir -p "$work/pollbin"
cat > "$work/pollbin/sleep" <<'SLEEP'
#!/usr/bin/env bash
if [ "$*" = "$LOCK_POLL" ]; then
  echo look >> "$POLLS"
  [ "$(wc -l < "$POLLS")" -lt 10 ] || { kill -TERM "$PPID"; exit 1; }
fi
exec /bin/sleep "$@"
SLEEP
chmod +x "$work/pollbin/sleep"
# And a suite's name held by one run that stands still runs the allowance out on time: its
# three looks and no more. The holder outlasts any run here, and is ended by the test.
lockf -k "$TOPO_VALIDATE_CACHE/slots/1/lock" lockf -k "$TOPO_VALIDATE_CACHE/suite-topo_ui.lock" sh -c "echo \$\$ > '$q/../name-held'; exec sleep 600" &
name_lock=$!
until_true reached "$q/../name-held" || fail "a suite's name standing still: the name was never held"
echo "one 0000012, pid 12, since 00:00" > "$TOPO_VALIDATE_CACHE/slots/1/holder"
export POLLS="$work/standing.looks"; : > "$POLLS"
PATH="$work/pollbin:$PATH" LOCK_WAIT=3 validate --suites topo_ui
kill "$(cat "$q/../name-held")" 2>/dev/null; wait "$name_lock" 2>/dev/null; rm -f "$q/../name-held" "$TOPO_VALIDATE_CACHE/slots/1/holder"
is "a suite's name standing still: exits 2" "$status" 2
is "a suite's name standing still: gave up within the allowance" "$(looks)" 3
is "a suite's name standing still: no suite ran" "$(recorded suites)" ""
# A line that stands still while which of a ticket's names reads free flickers, as it does
# when every run in the line asks those locks at each look: the same ticket ahead, the same
# slot, and the allowance runs out on time.
# The run ahead and the flicker both last until the test ends them, however long the run takes
# to reach its wait.
sleep 600 & still=$!
printf '%s\n%s\n%s\n%s\n' "$still" "$(began "$still")" "still 0000011" "topo_unit others" > "$q/0000000000000011-0000011"
(while :; do
   lockf -k "$TOPO_VALIDATE_CACHE/suite-topo_unit.lock" perl -e 'select(undef,undef,undef,0.7)'
   lockf -k "$TOPO_VALIDATE_CACHE/suite-others.lock" perl -e 'select(undef,undef,undef,0.7)'
 done) 2>/dev/null &
flicker=$!
export POLLS="$work/flicker.looks"; : > "$POLLS"
PATH="$work/pollbin:$PATH" LOCK_WAIT=3 validate
kill "$flicker" "$still" 2>/dev/null; wait "$flicker" "$still" 2>/dev/null
is "a flickering line that stands still: exits 2" "$status" 2
case "$out" in *"the first still 0000011, pid $still, for "*) ok "a flickering line that stands still: it waited behind the one ahead" ;; *) fail "a flickering line that stands still: $out" ;; esac
is "a flickering line that stands still: gave up within the allowance" "$(looks)" 3
is "a flickering line that stands still: no suite ran" "$(recorded suites)" ""
rm -f "$q/0000000000000011-0000011"
# A `ps` that answers nothing for a run that is still going, as a loaded Mac's can: the ticket
# is that run's still, and the run behind waits for it rather than taking it for dead.
sleep 600 & still=$!
printf '%s\n%s\n%s\n' "$still" "$(began "$still")" "still 0000013" > "$q/0000000000000013-0000013"
export POLLS="$work/blankps.looks"; : > "$POLLS"
PATH="$work/psbin:$work/pollbin:$PATH" FAKE_PS_SILENT_PID="$still" LOCK_WAIT=3 validate
is "a ps that answers nothing: exits 2" "$status" 2
case "$out" in *"still 0000013, pid $still"*) ok "a ps that answers nothing: it waited behind the run ahead" ;; *) fail "a ps that answers nothing: $out" ;; esac
is "a ps that answers nothing: no suite ran" "$(recorded suites)" ""
[ -e "$q/0000000000000013-0000013" ] && ok "a ps that answers nothing: the ticket stands" || fail "a ps that answers nothing: the ticket was removed"
kill "$still" 2>/dev/null; wait "$still" 2>/dev/null
rm -f "$q/0000000000000013-0000013"
# A ticket's names changing hands mid-look: the run ahead wants topo_unit or others, and while
# the run behind reads it, topo_unit is let go and others taken, between the two asks. A run
# takes a name only under the line's lock, as here, so the taking waits for the look to end and
# the ticket is still read as wanting a name that is free.
sleep 600 & still=$!
printf '%s\n%s\n%s\n%s\n' "$still" "$(began "$still")" "race 0000014" "topo_unit others" > "$q/0000000000000014-0000014"
mkdir -p "$work/race"
lockf -k "$TOPO_VALIDATE_CACHE/suite-topo_unit.lock" sh -c "echo \$\$ > '$work/race/unit-held'; exec sleep 600" & unit_lock=$!
until_true reached "$work/race/unit-held" || fail "a ticket's names changing hands: topo_unit was never held"
: > "$work/race/probe.hold"
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_RECORD="$work/race/record" FAKE_PROBE_HOLD="$work/race/probe.hold" LOCK_WAIT=0 \
  scripts/validate-and-push.sh --suites topo_ui > "$work/race/out" 2>&1) & behind=$!
until_true test -e "$work/race/probe.hold.reached" || fail "a ticket's names changing hands: the look never asked topo_unit: $(cat "$work/race/out")"
kill "$(cat "$work/race/unit-held")" 2>/dev/null; wait "$unit_lock" 2>/dev/null
# others taken as a run takes a name: the line's lock, then the name, then the line's lock let go.
perl -MFcntl=:flock -e '
  my ($line, $name, $mark) = @ARGV;
  open(my $l, ">>", $line) or die; flock($l, LOCK_EX) or die;
  open(my $n, ">>", $name) or die; flock($n, LOCK_EX) or die;
  close $l;
  open(my $m, ">", $mark); print $m "$$\n"; close $m;
  sleep 600' "$TOPO_VALIDATE_CACHE/queue.lock" "$TOPO_VALIDATE_CACHE/suite-others.lock" "$work/race/others-held" & others_lock=$!
for _ in $(seq 20); do [ -s "$work/race/others-held" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
rm -f "$work/race/probe.hold"
wait "$behind"; status=$?; out="$(cat "$work/race/out")"
until_true reached "$work/race/others-held" || fail "a ticket's names changing hands: others was never taken"
kill "$others_lock" "$still" 2>/dev/null; wait "$others_lock" "$still" 2>/dev/null
is "a ticket's names changing hands: the run behind exits 2" "$status" 2
case "$out" in *"the first race 0000014, pid $still, for others"*) ok "a ticket's names changing hands: it waited behind the run ahead" ;; *) fail "a ticket's names changing hands: $out" ;; esac
is "a ticket's names changing hands: no suite ran" "$(FAKE_RECORD="$work/race/record" recorded suites)" ""
rm -f "$q/0000000000000014-0000014"

# With another Mac named and busy, a run waits here in the line and asks the Mac again: it is
# out of the line for each asking and back under its own name, so a run that came later does
# not pass it. Once the Mac takes its suite it is out of the line for as long as that runs,
# and the run behind has the checkout.
scratch away Apps/Client/SettingsView.swift
sibling away theirs Apps/TopoHub/HubModel.swift
theirs="$other"
sibling away later Apps/TopoHub/HubModel.swift
later="$other"
mkdir -p "$work/line" "$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
mkdir -p "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1"
lockf -k "$FAKE_HOSTS/laptop/Library/Caches/topo-validate/slots/1/lock" sh -c "echo \$\$ > '$work/away/held'; exec sleep 120" &
holder=$!
until_true reached "$work/away/held"
begin "$repo" "$work/away/first" "$work/away/first.hold" FAKE_HOLD_SUITE=topo_unit TOPO_VALIDATE_HOSTS=
first=$run
waiter "$theirs" away-a TOPO_VALIDATE_HOSTS=laptop HOST_RETRY=1 LOCK_POLL=1; a=$run
until_true has_ticket "$a" || fail "a busy Mac: the run took no place here: $(cat "$work/line/away-a.out")"
a_ticket="$(ticket_of "$a")"
waiter "$later" away-b TOPO_VALIDATE_HOSTS= LOCK_POLL=1; b=$run
until_true has_ticket "$b" || fail "a busy Mac: the later run took no place: $(cat "$work/line/away-b.out")"
asked="$(grep -c '^laptop bash -s' "$SSH_CALLS")"
asked_again() { [ "$(grep -c '^laptop bash -s' "$SSH_CALLS")" -ge "$((asked + 3))" ]; }
until_true asked_again || fail "a busy Mac: it was not asked again"
until_true has_ticket "$a"
is "a busy Mac asked again and again: the run keeps its place" "$(tickets)" "$a_ticket $(ticket_of "$b") "
kill "$(cat "$work/away/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
until_true reached "$work/line/away-a.hold" || fail "the Mac free: the run's suite never started there: $(cat "$work/line/away-a.out")"
until_true no_ticket "$a" && ok "a suite running on another Mac: its run is out of the line here" || fail "a suite running on another Mac: its run is still in the line here"
release "$work/away/first.hold"; wait "$first" 2>/dev/null
until_true reached "$work/line/away-b.hold" || fail "a suite running on another Mac: the run behind never had the checkout: $(cat "$work/line/away-b.out")"
kill -0 "$(cat "$work/line/away-a.hold")" 2>/dev/null && ok "a suite running on another Mac: the run behind has the checkout meanwhile" || fail "a suite running on another Mac: it had ended"
release "$work/line/away-a.hold"; release "$work/line/away-b.hold"
wait "$a"; is "a suite on another Mac: its run exits 0" "$?" 0
wait "$b"; is "a suite on another Mac: the run behind exits 0" "$?" 0
is "the line: empty when all are done" "$(tickets)" ""

# A run's place is when it began, not when it reached the line: one that began first and was
# slow to get there (its first `git` waits on a gate the test holds until the later run is in
# the line) is ahead of one that began after it and was waiting already.
mkdir -p "$work/slowbin"
: > "$work/line/slow.gate"
printf '#!/usr/bin/env bash\n[ -e "%s" ] || { : > "%s"; while [ -e "%s" ]; do perl -e "select(undef,undef,undef,0.1)"; done; }\nexec "%s" "$@"\n' "$work/line/slowed" "$work/line/slowed" "$work/line/slow.gate" "$(command -v git)" > "$work/slowbin/git"
chmod +x "$work/slowbin/git"
waiter "$repo" slow-first FAKE_HOLD_SUITE=topo_unit TOPO_VALIDATE_HOSTS=; first=$run
until_true reached "$work/line/slow-first.hold" || fail "began first: the holder never started: $(cat "$work/line/slow-first.out")"
waiter "$theirs" slow-a PATH="$work/slowbin:$work/bin:$PATH" LOCK_POLL=1 TOPO_VALIDATE_HOSTS=; a=$run
until_true test -e "$work/line/slowed" || fail "began first: the slow run never reached its git: $(cat "$work/line/slow-a.out")"
waiter "$later" slow-b LOCK_POLL=1 TOPO_VALIDATE_HOSTS=; b=$run
until_true has_ticket "$b" || fail "began first: the later run took no place: $(cat "$work/line/slow-b.out")"
[ -z "$(ticket_of "$a")" ] && ok "began first: the later run is in the line before it" || fail "began first: the slow run was in the line already"
rm -f "$work/line/slow.gate"
until_true has_ticket "$a" || fail "began first: the slow run took no place: $(cat "$work/line/slow-a.out")"
is "began first, reached the line second: ahead" "$(tickets)" "$(ticket_of "$a") $(ticket_of "$b") "
release "$work/line/slow-first.hold"; wait "$first" 2>/dev/null
until_true reached "$work/line/slow-a.hold" && [ ! -s "$work/line/slow-b.hold" ] && ok "began first: it has the checkout first" || fail "began first: the later run took the checkout: $(cat "$work/line/slow-a.out")"
release "$work/line/slow-a.hold"; wait "$a" 2>/dev/null
until_true reached "$work/line/slow-b.hold" || fail "began first: the later run never had the checkout"
release "$work/line/slow-b.hold"; wait "$b" 2>/dev/null

# A slot is a suite here and no more. With the Mac busy a run runs its first suite here, and
# once the Mac is free its next one there: the slot is let go between them, nobody holds it
# while that suite is there, and a run here meanwhile takes it at once. With the Mac lent for
# two and a second run's suite there too, the one slot still runs a third run's suite.
scratch slot-suite Apps/Client/SettingsView.swift
sibling slot-suite theirs Apps/TopoHub/HubModel.swift; theirs="$other"
sibling slot-suite later Apps/TopoHub/x; later="$other"
there_cache="$FAKE_HOSTS/laptop/Library/Caches/topo-validate"
mkdir -p "$there_cache"; echo 2 > "$there_cache/slots.count"
mkdir -p "$there_cache/slots/1" "$there_cache/slots/2"
lockf -k "$there_cache/slots/1/lock" lockf -k "$there_cache/slots/2/lock" sh -c "echo \$\$ > '$work/slot-suite/held'; exec sleep 120" &
holder=$!
until_true reached "$work/slot-suite/held"
begin "$repo" "$work/slot-suite/first" "$work/slot-suite/first.hold" TOPO_VALIDATE_HOSTS=laptop HOST_RETRY=0 LOCK_POLL=1 FAKE_HOLD_SUITE="topo_unit topo_ui:quiet"
first=$run
is "a suite here with the Mac busy: it runs here" "$(sed -n 's/^suites=//p' "$work/slot-suite/first"):$(ran_in "$work/slot-suite/first")" "topo_unit:$(here_slot)"
kill "$(cat "$work/slot-suite/held")" "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
release "$work/slot-suite/first.hold"
until_true reached "$work/slot-suite/first.hold" || fail "the Mac free: the next suite never started there: $(cat "$work/slot-suite/first.out")"
is "the next suite on the Mac: it runs there" "$(sed -n 's/^suites=//p' "$work/slot-suite/first"):$(ran_in "$work/slot-suite/first")" "topo_unit topo_ui:quiet:$(there laptop)"
is "a suite on the Mac: no slot is held here" "$(lockf -k -s -t 0 "$TOPO_VALIDATE_CACHE/slots/1/lock" echo free 2>/dev/null || echo held)" free
[ ! -e "$TOPO_VALIDATE_CACHE/slots/1/holder" ] && ok "a suite on the Mac: no holder on record here" || fail "a suite on the Mac: a holder on record: $(cat "$TOPO_VALIDATE_CACHE/slots/1/holder")"
is "a suite on the Mac: its run is not in the line here" "$(ticket_of "$first")" ""
begin "$theirs" "$work/slot-suite/second" "$work/slot-suite/second.hold" TOPO_VALIDATE_HOSTS=laptop; second=$run
is "a second run's suite on the Mac lent for two: it runs there" "$(ran_in "$work/slot-suite/second")" "$(cd "$there_cache/slots/2/checkout" && pwd -P)"
is "two runs' suites on the Mac: still no slot held here" "$(lockf -k -s -t 0 "$TOPO_VALIDATE_CACHE/slots/1/lock" echo free 2>/dev/null || echo held)" free
out="$(cd "$later" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/slot-suite/third" TOPO_VALIDATE_HOSTS= LOCK_WAIT=0 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "two runs' suites on the Mac: a third run here waits for nothing" "$status" 0
is "two runs' suites on the Mac: the third ran here, in the one slot" "$(ran_in "$work/slot-suite/third")" "$(here_slot)"
release "$work/slot-suite/second.hold"; wait "$second"; is "the second run on the Mac: exits 0" "$?" 0
release "$work/slot-suite/first.hold"; wait "$first"; is "the run that went between the Macs: exits 0" "$?" 0
is "the run that went between the Macs: every suite, the microphone's part last" "$(sed -n 's/^suites=//p' "$work/slot-suite/first")" "topo_unit topo_ui:quiet others topo_ui:mic"
is "the run that went between the Macs: one success per suite" "$(posted)" "local/topo_unit=success local/topo_ui=success local/mic=success local/others=success "
is "the line: empty when all are done" "$(tickets)" ""
rm -f "$there_cache/slots.count"

# Waiting for a suite's name is in the line too. Two checkouts, a run in `others`: of two runs
# that need it, the one that began first has it when it is free, though the later one looks
# five times as often. And a run waiting for a name that is not free holds nobody up: a later
# run whose suite is free runs at once.
scratch name-line Apps/TopoHub/HubModel.swift
sibling name-line theirs Apps/TopoHub/x; theirs="$other"
sibling name-line later Apps/TopoHub/y; later="$other"
sibling name-line free scripts/janitor.py; free_run="$other"
begin "$repo" "$work/name-line/holder" "$work/name-line/holder.hold" TOPO_VALIDATE_SLOTS=2; holder=$run
waiter "$theirs" name-a LOCK_POLL=5 TOPO_VALIDATE_SLOTS=2; a=$run
until_true has_ticket "$a" || fail "a run waiting for a name: it took no place: $(cat "$work/line/name-a.out")"
is "a run waiting for a name: its ticket names it" "$(sed -n 4p "$TOPO_VALIDATE_CACHE/queue/$(ticket_of "$a")")" others
until_true said "$work/line/name-a.out" 'Waiting for a suite' || true
case "$(cat "$work/line/name-a.out")" in *"Waiting for a suite (others: topic "*) ok "a run waiting for a name: it says whose it is" ;; *) fail "a run waiting for a name: $(cat "$work/line/name-a.out")" ;; esac
waiter "$later" name-b LOCK_POLL=1 TOPO_VALIDATE_SLOTS=2; b=$run
until_true has_ticket "$b" || fail "a later run waiting for the name: it took no place: $(cat "$work/line/name-b.out")"
out="$(cd "$free_run" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/name-line/free" TOPO_VALIDATE_SLOTS=2 LOCK_WAIT=0 scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?
is "runs waiting for a name that is not free: a later run whose suite is free waits for nothing" "$status" 0
release "$work/name-line/holder.hold"; wait "$holder" 2>/dev/null
until_true reached "$work/line/name-a.hold" || fail "the name free: the run that began first never had it: $(cat "$work/line/name-a.out")"
[ ! -s "$work/line/name-b.hold" ] && ok "the name free: the run that began first has it, the later one waits" || fail "the name free: the later run took it first"
release "$work/line/name-a.hold"; wait "$a"; is "the name free: the first to come exits 0" "$?" 0
until_true reached "$work/line/name-b.hold" || fail "the name free again: the later run never had it: $(cat "$work/line/name-b.out")"
release "$work/line/name-b.hold"; wait "$b"; is "the name free again: the later run exits 0" "$?" 0
is "the line: empty when all are done" "$(tickets)" ""

# A ticket that names suites counts while one of them is free, and not while each is held
# by a run or on record as left going without its script, which no wait ends.
scratch named Apps/TopoHub/HubModel.swift
sibling named free scripts/janitor.py; free_run="$other"
q="$TOPO_VALIDATE_CACHE/queue"; mkdir -p "$q" "$TOPO_VALIDATE_CACHE/slots/1"
sleep 600 & waits=$!
printf '%s\n%s\n%s\n%s\n' "$waits" "$(began "$waits")" "named 0000001" "topo_unit" > "$q/0000000000000001-0000001"
named_run() { out="$(cd "$free_run" && PATH="$work/bin:$PATH" FAKE_RECORD="$work/named/record" TOPO_VALIDATE_SLOTS=2 LOCK_WAIT="$1" scripts/validate-and-push.sh 2>&1)" && status=0 || status=$?; }
named_run 2
is "a ticket whose name is free: a later run waits behind it" "$status" 2
case "$out" in *"1 ahead in the line, the first named 0000001, pid $waits, for topo_unit"*) ok "a ticket whose name is free: it is named, with the suite" ;; *) fail "a ticket whose name is free: $out" ;; esac
lockf -k "$TOPO_VALIDATE_CACHE/suite-topo_unit.lock" sh -c "echo \$\$ > '$work/named/held'; exec sleep 60" & name_holder=$!
until_true reached "$work/named/held"
named_run 0
is "a ticket whose name is held: a later run waits for nothing" "$status" 0
kill "$(cat "$work/named/held")" "$name_holder" 2>/dev/null; wait "$name_holder" 2>/dev/null
sleep 600 & left_going=$!
printf '%s\n%s\n%s\n' "$left_going" "$(began "$left_going")" topo_unit > "$TOPO_VALIDATE_CACHE/slots/1/suite"
named_run 0
is "a ticket whose name is on record as left going: a later run waits for nothing" "$status" 0
is "a ticket whose name is on record as left going: it runs in the other checkout" "$(sed -n 's/^checkout=//p' "$work/named/record")" "$(cd "$TOPO_VALIDATE_CACHE/slots/2/checkout" && pwd -P)"
kill "$left_going" "$waits" 2>/dev/null; wait "$left_going" "$waits" 2>/dev/null
rm -f "$TOPO_VALIDATE_CACHE/slots/1/suite"

# By hand: a command with the checkout held, in the line as a validation is. It asks nothing
# of where it is run from, has the command's output and exit, starts no suite and posts and
# pushes nothing; a validation meanwhile waits; what the command leaves running holds
# nothing; a signal ends the command; the slot's holder goes as the hold ends; and a command
# a SIGKILL of the script left running is found by the next run, which starts nothing beside
# it.
scratch hold Apps/TopoHub/HubModel.swift
held_out="$(cd "$work" && PATH="$work/bin:$PATH" "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo said; exit 7' 2>/dev/null)" && status=0 || status=$?
is "a hold, from no worktree at all: the command's exit" "$status" 7
is "a hold: the command's output" "$held_out" "said"
is "a hold: nothing posted" "$(grep -c . "$GH_CALLS")" 0
is "a hold ended: its slot's holder is gone with it" "$(cat "$TOPO_VALIDATE_CACHE"/slots/*/holder 2>/dev/null)" ""
[ ! -e "$TOPO_VALIDATE_CACHE/slots/1/checkout" ] && ok "a hold: no checkout is made" || fail "a hold: a checkout was made"
# The command's simulator: one iPhone of the pinned runtime (mac-suite.sh's), made once the
# slot is held and named for the hold, its udid in the command's TOPO_HOLD_UDID, and deleted as
# the hold ends; one that cannot be made, or not within its bound, starts nothing.
is "the hold's runtime is the one mac-suite.sh pins" "$(sed -n 's/^HOLD_RUNTIME=//p' "$root/scripts/validate-and-push.sh")" "$(sed -n 's/^IOS_SIMULATOR_RUNTIME=//p' "$root/scripts/mac-suite.sh")"
mkdir -p "$FAKE_SIMS/devices"; rm -f "$FAKE_SIMS"/devices/*; : > "$FAKE_SIMS/calls"
held_out="$(cd "$work" && PATH="$work/bin:$PATH" "$repo/scripts/validate-and-push.sh" --hold -- sh -c 'echo "$TOPO_HOLD_UDID"; cat "$FAKE_SIMS/devices/$TOPO_HOLD_UDID"' 2>"$work/hold/sim.err")" && status=0 || status=$?
udid="$(sed -n 1p <<< "$held_out")"
is "a hold's simulator: the command ran" "$status" 0
[[ "$udid" =~ ^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$ ]] && ok "a hold's simulator: TOPO_HOLD_UDID is a udid" || fail "a hold's simulator: TOPO_HOLD_UDID is '$udid': $(cat "$work/hold/sim.err")"
is "a hold's simulator: an iPhone of the pinned runtime, named for the hold" "$(sed 1d <<< "$held_out" | jq -r '"\(.type) \(.runtime) \(.name | sub("[0-9]+$"; "<pid>"))"' 2>/dev/null)" "com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-27-3 topo-validate-hold-<pid>"
is "a hold's simulator: deleted as the hold ends" "$(sims_left)" ""
grep -qx "delete $udid" "$FAKE_SIMS/calls" && ok "a hold's simulator: that device is the one deleted" || fail "a hold's simulator: $(cat "$FAKE_SIMS/calls")"
for refusal in "FAKE_SIM_CREATE=fail:could not make the hold's simulator" "FAKE_SIM_RUNTIME=com.apple.CoreSimulator.SimRuntime.iOS-26-0:no iPhone simulator of com.apple.CoreSimulator.SimRuntime.iOS-27-3" "FAKE_SIM_CREATE=hang:could not make the hold's simulator (com.apple.CoreSimulator.SimDeviceType.iPhone-17, com.apple.CoreSimulator.SimRuntime.iOS-27-3) within 2s"; do
  : > "$work/hold/marker"; : > "$FAKE_SIMS/calls"
  out="$(cd "$work" && bounded 60 env PATH="$work/bin:$PATH" HOLD_SIM_BOUND=2 "${refusal%%:*}" "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo ran > '$work/hold/marker'" 2>&1)" && status=0 || status=$?
  is "a hold whose simulator is refused (${refusal%%:*}): exits 70" "$status" 70
  case "$out" in *"${refusal#*:}"*"nothing was started"*) ok "a hold whose simulator is refused (${refusal%%:*}): says why" ;; *) fail "a hold whose simulator is refused (${refusal%%:*}): $out" ;; esac
  is "a hold whose simulator is refused (${refusal%%:*}): its command never ran" "$(cat "$work/hold/marker")" ""
  is "a hold whose simulator is refused (${refusal%%:*}): its slot's record and holder are gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
  is "a hold whose simulator is refused (${refusal%%:*}): no simulator is left" "$(sims_left)" ""
  case "$refusal" in FAKE_SIM_RUNTIME=*) is "a hold refused before its simulator is asked for: no teardown calls" "$(grep -v '^list devices available' "$FAKE_SIMS/calls")" "" ;; esac
done
# A teardown whose delete fails or hangs, or whose listing cannot be read or hangs: the hold's own
# udid is still deleted where it can be, every call is bounded, and what is left is said.
for teardown in "FAKE_SIM_DELETE=fail:is still on" "FAKE_SIM_DELETE=hang:is still on" "list=fail:could not read whether the hold's simulator" "list=hang:could not read whether the hold's simulator"; do
  rm -f "$FAKE_SIMS"/devices/* "$work/hold/listing"; : > "$FAKE_SIMS/calls"
  mode="${teardown%%:*}"
  case "$mode" in list=*) set_list="echo ${mode#list=} > '$work/hold/listing'" ;; *) set_list=":" ;; esac
  out="$(cd "$work" && bounded 60 env PATH="$work/bin:$PATH" HOLD_SIM_BOUND=2 FAKE_SIM_LIST="$work/hold/listing" "${teardown%%:*}" "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo \"\$TOPO_HOLD_UDID\" > '$work/hold/udid'; $set_list" 2>&1)" && status=0 || status=$?
  is "a hold's teardown (${teardown%%:*}): exits as its command did" "$status" 0
  case "$out" in *"${teardown#*:}"*) ok "a hold's teardown (${teardown%%:*}): says so" ;; *) fail "a hold's teardown (${teardown%%:*}): $out" ;; esac
  grep -qx "delete $(cat "$work/hold/udid")" "$FAKE_SIMS/calls" && ok "a hold's teardown (${teardown%%:*}): its own udid is deleted" || fail "a hold's teardown (${teardown%%:*}): calls: $(cat "$FAKE_SIMS/calls")"
  case "$teardown" in list=*) is "a hold's teardown (${teardown%%:*}): its simulator is gone" "$(sims_left)" "" ;; esac
  is "a hold's teardown (${teardown%%:*}): its slot's holder is gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
done
rm -f "$FAKE_SIMS"/devices/* "$work/hold/listing"
(cd "$repo" && PATH="$work/bin:$PATH" scripts/validate-and-push.sh --hold) > /dev/null 2>&1 && status=0 || status=$?
is "a hold with no command: exits 2" "$status" 2
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" exec "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo \$\$ > '$work/hold/marker'; while [ -s '$work/hold/marker' ]; do sleep 0.1; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold: its command never started: $(cat "$work/hold/out")"
LOCK_WAIT=2 validate
is "a hold standing: a validation exits 2" "$status" 2
case "$out" in *"Waiting for a checkout (slot 1: by hand sh, pid $holding,"*) ok "a hold standing: the validation waits for it, by name" ;; *) fail "a hold standing: $out" ;; esac
is "a hold standing: no suite ran" "$(recorded suites)" ""
held_pid="$(cat "$work/hold/marker")"
kill -TERM "$holding"; wait "$holding"; is "a signal to a hold: exits 143" "$?" 143
is "a signal to a hold: its simulator is gone" "$(sims_of "$holding")" ""
until_true eval "! kill -0 $held_pid 2>/dev/null" && ok "a signal to a hold: its command is ended" || fail "a signal to a hold: its command is still running"
is "a signal to a hold: its slot's holder is gone with it" "$(cat "$TOPO_VALIDATE_CACHE"/slots/*/holder 2>/dev/null)" ""
LOCK_WAIT=0 validate
is "a hold ended: the next validation waits for nothing" "$status" 0
(cd "$work" && PATH="$work/bin:$PATH" "$repo/scripts/validate-and-push.sh" --hold -- sh -c "sleep 30 & echo \$! > '$work/hold/left'") > /dev/null 2>&1
left="$(cat "$work/hold/left")"
kill -0 "$left" 2>/dev/null && ok "a hold whose command left a process: it is still running" || fail "a hold: the process left behind is gone"
LOCK_WAIT=0 validate
is "a hold whose command left a process: the checkout is free" "$status" 0
kill "$left" 2>/dev/null
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" exec "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo \$\$ > '$work/hold/marker'; exec sleep 60") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
until_true eval "[ \"\$(sed -n 1p \"\$TOPO_VALIDATE_CACHE/slots/1/suite\" 2>/dev/null)\" = \"\$held_pid\" ]"
kill -KILL "$holding"; wait "$holding" 2>/dev/null
LOCK_WAIT=2 validate
is "a hold killed outright, its command still running: the next validation exits 2" "$status" 2
case "$out" in *"hold of an earlier validation is still running without its script, pid $held_pid"*) ok "a hold killed outright: its command is named as what is left" ;; *) fail "a hold killed outright: $out" ;; esac
is "a hold killed outright: no suite ran beside its command" "$(recorded suites)" ""
is "a run that died for an orphan: no ticket of it is left" "$(tickets)" ""
kill "$held_pid" 2>/dev/null
until_true eval "! kill -0 $held_pid 2>/dev/null"
LOCK_WAIT=5 validate
is "the command left behind ended: the next validation runs" "$status" 0
# A hold's limit: the command is ended at it and the hold exits 124, its slot let go; the
# limit is on the slot's record, in seconds, while the command runs (30 minutes unless
# --limit names another); and a limit that is no time is refused before anything waits.
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" exec "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo \$\$ > '$work/hold/marker'; exec sleep 60") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold: its command never started: $(cat "$work/hold/out")"
until_true test -s "$TOPO_VALIDATE_CACHE/slots/1/suite"
is "a hold with no limit named: 30 minutes on the slot's record" "$(sed -n 3,4p "$TOPO_VALIDATE_CACHE/slots/1/suite" | tr '\n' ' ')" "hold 1800 "
kill -TERM "$holding"; wait "$holding" 2>/dev/null
: > "$work/hold/marker"
started=$SECONDS
(cd "$work" && PATH="$work/bin:$PATH" exec "$repo/scripts/validate-and-push.sh" --hold --limit 3s -- sh -c "echo \$\$ > '$work/hold/marker'; exec sleep 60") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a limited hold: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
until_true test -s "$TOPO_VALIDATE_CACHE/slots/1/suite"
is "a limited hold: its limit on the slot's record" "$(sed -n 3,4p "$TOPO_VALIDATE_CACHE/slots/1/suite" | tr '\n' ' ')" "hold 3 "
wait "$holding"; is "a hold past its limit: exits 124" "$?" 124
took=$((SECONDS - started))
# Its own end is sixty seconds on: ended before that, and not before its limit, by a clock begun
# before the hold was, which load can only lengthen.
[ "$took" -ge 3 ] && [ "$took" -lt 60 ] && ok "a hold past its limit: ended at it, not before and not at its command's end" || fail "a hold past its limit: took $took s for a limit of 3 s"
kill -0 "$held_pid" 2>/dev/null && fail "a hold past its limit: its command is still running" || ok "a hold past its limit: its command is ended"
case "$(cat "$work/hold/out")" in *"ran past its limit of 3s"*) ok "a hold past its limit: says so" ;; *) fail "a hold past its limit: $(cat "$work/hold/out")" ;; esac
is "a hold past its limit: its slot's record and holder are gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
is "a hold past its limit: its simulator is gone" "$(sims_of "$holding")" ""
LOCK_WAIT=0 validate
is "a hold past its limit: the next validation waits for nothing" "$status" 0
# A command that ignores SIGTERM: killed HOLD_KILL_AFTER seconds on, and the hold exits 124.
: > "$work/hold/marker"
started=$SECONDS
(cd "$work" && PATH="$work/bin:$PATH" HOLD_KILL_AFTER=2 exec "$repo/scripts/validate-and-push.sh" --hold --limit 2s -- sh -c "trap '' TERM; echo \$\$ > '$work/hold/marker'; while :; do sleep 1; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold ignoring SIGTERM: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
wait "$holding"; is "a hold whose command ignores SIGTERM: exits 124" "$?" 124
took=$((SECONDS - started))
[ "$took" -ge 4 ] && [ "$took" -lt 60 ] && ok "a hold whose command ignores SIGTERM: killed at its limit and two seconds, not before" || fail "a hold whose command ignores SIGTERM: took $took s"
kill -0 "$held_pid" 2>/dev/null && { fail "a hold whose command ignores SIGTERM: it is still running"; kill -KILL "$held_pid"; } || ok "a hold whose command ignores SIGTERM: it is killed"
case "$(cat "$work/hold/out")" in *"did not end at SIGTERM in 2s; it is killed"*) ok "a hold whose command ignores SIGTERM: says so" ;; *) fail "a hold whose command ignores SIGTERM: $(cat "$work/hold/out")" ;; esac
is "a hold whose command ignores SIGTERM: its slot's record and holder are gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
# The command's process group is ended, not its leader alone: what it started that ignores
# SIGTERM too is killed with it, and so is what outlived a leader that SIGTERM ended.
for case in "both ignore" "child ignores"; do
  : > "$work/hold/marker"; : > "$work/hold/child"
  if [ "$case" = "both ignore" ]; then
    held="trap '' TERM; echo \$\$ > '$work/hold/marker'; sleep 600 & echo \$! > '$work/hold/child'; wait"
  else
    held="echo \$\$ > '$work/hold/marker'; (trap '' TERM; exec sleep 600) & echo \$! > '$work/hold/child'; wait"
  fi
  (cd "$work" && PATH="$work/bin:$PATH" HOLD_KILL_AFTER=2 exec "$repo/scripts/validate-and-push.sh" --hold --limit 2s -- sh -c "$held") > "$work/hold/out" 2>&1 &
  holding=$!
  until_true reached "$work/hold/child" || fail "a hold, $case: its command never started: $(cat "$work/hold/out")"
  held_pid="$(cat "$work/hold/marker")" child="$(cat "$work/hold/child")"
  wait "$holding"; is "a hold, $case SIGTERM: exits 124" "$?" 124
  until_true eval "! kill -0 $child 2>/dev/null" && ok "a hold, $case SIGTERM: what its command started is killed" || { fail "a hold, $case SIGTERM: pid $child still runs: $(cat "$work/hold/out")"; kill -KILL "$child"; }
  kill -0 -- "-$held_pid" 2>/dev/null && { fail "a hold, $case SIGTERM: its group still has a member"; kill -KILL -- "-$held_pid"; } || ok "a hold, $case SIGTERM: its group is empty"
done
# The record gone by the limit (the command ending at it, here taking it away itself): the
# hold still ends its command and exits 124.
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" exec "$repo/scripts/validate-and-push.sh" --hold --limit 2s -- sh -c "echo \$\$ > '$work/hold/marker'; while [ ! -s '$TOPO_VALIDATE_CACHE/slots/1/suite' ]; do sleep 0.1; done; rm -f '$TOPO_VALIDATE_CACHE/slots/1/suite'; exec sleep 60") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold whose record is gone: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
wait "$holding"; is "a hold whose record is gone by its limit: exits 124" "$?" 124
until_true eval "! kill -0 $held_pid 2>/dev/null" && ok "a hold whose record is gone by its limit: its command is ended" || { fail "a hold whose record is gone: its command still runs"; kill -KILL "$held_pid"; }
# The record gone by the limit and the command ignoring SIGTERM: its group is the one its keeper
# kept beside the record, so it is killed all the same, and nothing of it outlives the hold.
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" HOLD_KILL_AFTER=2 exec "$repo/scripts/validate-and-push.sh" --hold --limit 2s -- sh -c "trap '' TERM; echo \$\$ > '$work/hold/marker'; while [ \"\$(sed -n 1p '$TOPO_VALIDATE_CACHE/slots/1/suite' 2>/dev/null)\" != \$\$ ]; do sleep 0.1; done; rm -f '$TOPO_VALIDATE_CACHE/slots/1/suite'; while :; do sleep 1; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold ignoring SIGTERM, its record gone: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
wait "$holding"; is "a hold ignoring SIGTERM, its record gone by its limit: exits 124" "$?" 124
until_true eval "! kill -0 $held_pid 2>/dev/null" && ok "a hold ignoring SIGTERM, its record gone by its limit: its command is dead after the hold" || { fail "a hold ignoring SIGTERM, its record gone: pid $held_pid still runs: $(cat "$work/hold/out")"; kill -KILL -- "-$held_pid"; }
# The command's start never read (ps answers nothing for it), so the record names its keeper:
# the limit still ends the command, by the group its keeper kept.
: > "$work/hold/marker"
(cd "$work" && PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_HIDE_HELD=1 HOLD_KILL_AFTER=2 exec "$repo/scripts/validate-and-push.sh" --hold --limit 2s -- sh -c "trap '' TERM; echo \$\$ > '$work/hold/marker'; while :; do sleep 1; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold whose command's start is never read: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
is "a hold whose command's start is never read: the record names its keeper" "$(sed -n 1p "$TOPO_VALIDATE_CACHE/slots/1/suite" 2>/dev/null)" "$(ps -o ppid= -p "$held_pid" | tr -d ' ')"
wait "$holding"; is "a hold whose command's start is never read: exits 124 at its limit" "$?" 124
until_true eval "! kill -0 $held_pid 2>/dev/null" && ok "a hold whose command's start is never read: its command is dead after the hold" || { fail "a hold whose command's start is never read: pid $held_pid still runs: $(cat "$work/hold/out")"; kill -KILL -- "-$held_pid"; }
# A signal to a hold whose command ignores SIGTERM: ended as at its limit, SIGKILL after
# HOLD_KILL_AFTER, and the hold exits 143 with nothing of the command left.
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" HOLD_KILL_AFTER=2 exec "$repo/scripts/validate-and-push.sh" --hold -- sh -c "trap '' TERM; echo \$\$ > '$work/hold/marker'; while :; do sleep 1; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a signal to a hold ignoring SIGTERM: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
until_true eval "[ \"\$(sed -n 1p '$TOPO_VALIDATE_CACHE/slots/1/suite' 2>/dev/null)\" = '$held_pid' ]"
kill -TERM "$holding"
for _ in $(seq 300); do kill -0 "$holding" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
if kill -0 "$holding" 2>/dev/null; then fail "a signal to a hold ignoring SIGTERM: the hold never exits"; kill -KILL "$holding" 2>/dev/null; fi
wait "$holding"; is "a signal to a hold ignoring SIGTERM: exits 143" "$?" 143
until_true eval "! kill -0 $held_pid 2>/dev/null" && ok "a signal to a hold ignoring SIGTERM: its command is dead after the hold" || { fail "a signal to a hold ignoring SIGTERM: pid $held_pid still runs"; kill -KILL -- "-$held_pid"; }
is "a signal to a hold ignoring SIGTERM: its slot's record and holder are gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
# A hold past its limit over a command that ends at SIGTERM: the SIGTERM comes at the limit, not
# HOLD_KILL_AFTER later, since the group the keeper kept is read at once.
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" HOLD_KILL_AFTER=30 exec "$repo/scripts/validate-and-push.sh" --hold --limit 3s -- sh -c "trap 'exit 0' TERM; echo \$\$ > '$work/hold/marker'; while :; do sleep 0.2; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold past its limit, its command ending at SIGTERM: never started: $(cat "$work/hold/out")"
SECONDS=0
wait "$holding"; is "a hold past its limit, its command ending at SIGTERM: exits 124" "$?" 124
[ "$SECONDS" -lt 25 ] && ok "a hold past its limit, its command ending at SIGTERM: ended before HOLD_KILL_AFTER (${SECONDS}s)" || fail "a hold past its limit, its command ending at SIGTERM: took ${SECONDS}s from its start, HOLD_KILL_AFTER is 30"
# A signal while the hold's simulator is being made: the hold exits 143 once the simctl call's
# bound is up, with nothing run and its slot's holder gone.
mkdir -p "$FAKE_SIMS/devices"; rm -f "$FAKE_SIMS"/devices/*; : > "$FAKE_SIMS/calls"; rm -f "$work/hold/ran"
(cd "$work" && PATH="$work/bin:$PATH" FAKE_SIM_CREATE=hang HOLD_SIM_BOUND=3 exec "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo ran > '$work/hold/ran'") > "$work/hold/out" 2>&1 &
holding=$!
until_true eval "grep -q '^create ' '$FAKE_SIMS/calls'" || fail "a signal while a hold's simulator is made: no create: $(cat "$work/hold/out")"
kill -TERM "$holding"
for _ in $(seq 300); do kill -0 "$holding" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
if kill -0 "$holding" 2>/dev/null; then fail "a signal while a hold's simulator is made: the hold never exits"; kill -KILL "$holding" 2>/dev/null; fi
wait "$holding"; is "a signal while a hold's simulator is made: exits 143" "$?" 143
is "a signal while a hold's simulator is made: its command never ran" "$(cat "$work/hold/ran" 2>/dev/null)" ""
is "a signal while a hold's simulator is made: its slot's holder is gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
# A signal while the hold's simulator is being deleted: the teardown runs to its end, so the
# slot's holder and the simulator are both gone.
rm -f "$FAKE_SIMS"/devices/*; : > "$FAKE_SIMS/calls"
(cd "$work" && PATH="$work/bin:$PATH" FAKE_SIM_SHUTDOWN_SLOW=3 exec "$repo/scripts/validate-and-push.sh" --hold -- true) > "$work/hold/out" 2>&1 &
holding=$!
until_true eval "grep -q '^shutdown ' '$FAKE_SIMS/calls'" || fail "a signal while a hold's simulator is deleted: no shutdown: $(cat "$work/hold/out")"
kill -TERM "$holding" && ok "a signal while a hold's simulator is deleted: it lands during the teardown" || fail "a signal while a hold's simulator is deleted: the hold had already exited"
wait "$holding"
is "a signal while a hold's simulator is deleted: its slot's holder is gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
is "a signal while a hold's simulator is deleted: its simulator is gone" "$(sims_left)" ""
# A signal between the keeper's start of a command that ignores SIGTERM and its write of the
# command's group (an mv held for 3 s): the hold waits for the group and ends it.
mkdir -p "$work/mvbin"; rm -f "$work/hold/mv-held"
cat > "$work/mvbin/mv" <<MV
#!/bin/sh
for a in "\$@"; do last="\$a"; done
case "\$last" in */group.*) [ -e '$work/hold/mv-held' ] || { : > '$work/hold/mv-held'; /bin/sleep 3; } ;; esac
exec /bin/mv "\$@"
MV
chmod +x "$work/mvbin/mv"
: > "$work/hold/marker"
(cd "$work" && PATH="$work/mvbin:$work/bin:$PATH" HOLD_KILL_AFTER=6 exec "$repo/scripts/validate-and-push.sh" --hold -- sh -c "trap '' TERM; echo \$\$ > '$work/hold/marker'; while :; do sleep 1; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a signal before a hold's group is kept: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
[ -e "$work/hold/mv-held" ] && ok "a signal before a hold's group is kept: the group's write is held" || fail "a signal before a hold's group is kept: the group's write was not held"
kill -TERM "$holding"
for _ in $(seq 300); do kill -0 "$holding" 2>/dev/null || break; perl -e 'select(undef,undef,undef,0.1)'; done
if kill -0 "$holding" 2>/dev/null; then fail "a signal before a hold's group is kept: the hold never exits"; kill -KILL "$holding" 2>/dev/null; fi
wait "$holding"; is "a signal before a hold's group is kept: exits 143" "$?" 143
until_true eval "! kill -0 $held_pid 2>/dev/null" && ok "a signal before a hold's group is kept: its command is dead after the hold" || { fail "a signal before a hold's group is kept: pid $held_pid still runs"; kill -KILL -- "-$held_pid"; }
# Its keeper SIGKILLed while ps answers nothing for the command: the command still runs, and
# its record is left for the next run to find rather than taken for that of a process gone.
: > "$work/hold/marker"; : > "$work/hold/hidden"
(cd "$work" && PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_HIDE="$work/hold/hidden" exec "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo \$\$ > '$work/hold/marker'; exec sleep 60") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a keeper killed, ps blind: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
until_true eval "[ \"\$(sed -n 1p '$TOPO_VALIDATE_CACHE/slots/1/suite' 2>/dev/null)\" = '$held_pid' ]"
echo "$held_pid" > "$work/hold/hidden"
kill -KILL "$(ps -o ppid= -p "$held_pid" | tr -d ' ')"
wait "$holding" 2>/dev/null
is "a keeper killed, ps blind: the record of its live command stands" "$(sed -n 1p "$TOPO_VALIDATE_CACHE/slots/1/suite" 2>/dev/null)" "$held_pid"
kill "$held_pid" 2>/dev/null; until_true eval "! kill -0 $held_pid 2>/dev/null"; rm -f "$TOPO_VALIDATE_CACHE/slots/1/suite"
# A keeper whose start ps never answers: the hold ends within a bound, saying so, its command
# never run and nothing of it left.
: > "$work/hold/marker"; rm -f "$FAKE_SIMS"/devices/*
out="$(cd "$work" && PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_HIDE_ALL=1 bounded 60 "$repo/scripts/validate-and-push.sh" --hold -- sh -c "echo ran > '$work/hold/marker'" 2>&1)" && status=0 || status=$?
is "a keeper whose start is never read: exits 70" "$status" 70
case "$out" in *"could not put the keeper of hold on slot 1's record"*"nothing was started"*) ok "a keeper whose start is never read: says so" ;; *) fail "a keeper whose start is never read: $out" ;; esac
is "a keeper whose start is never read: its command never ran" "$(cat "$work/hold/marker")" ""
is "a keeper whose start is never read: its slot's record and holder are gone" "$(ls "$TOPO_VALIDATE_CACHE"/slots/1/ | grep -x -e suite -e holder)" ""
is "a keeper whose start is never read: its simulator is gone" "$(sims_left)" ""
# The leader's pid another process's by the SIGKILL (its start reads otherwise, by a fake ps
# that turns once the hold has sent SIGTERM): nothing is killed, and the hold still exits 124.
: > "$work/hold/marker"; : > "$work/hold/flag"
(cd "$work" && PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_TURN="$work/hold/flag" HOLD_KILL_AFTER=3 exec "$repo/scripts/validate-and-push.sh" --hold --limit 2s -- sh -c "trap '' TERM; echo \$\$ > '$work/hold/marker'; while :; do sleep 1; done") > "$work/hold/out" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold whose pid turns: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
for _ in $(seq 100); do grep -q "ran past its limit" "$work/hold/out" && break; perl -e 'select(undef,undef,undef,0.1)'; done
echo "$held_pid" > "$work/hold/flag"
wait "$holding"; is "a hold whose pid reads another's by the SIGKILL: exits 124" "$?" 124
kill -0 "$held_pid" 2>/dev/null && ok "a hold whose pid reads another's by the SIGKILL: it is not killed" || fail "a hold whose pid reads another's by the SIGKILL: it was killed: $(cat "$work/hold/out")"
case "$(cat "$work/hold/out")" in *"pid $held_pid is another process's by now; nothing of it is killed"*) ok "a hold whose pid turns: says so" ;; *) fail "a hold whose pid turns: $(cat "$work/hold/out")" ;; esac
kill -KILL -- "-$held_pid" 2>/dev/null
# A command that is not there: 127, as a shell gives.
(cd "$work" && PATH="$work/bin:$PATH" "$repo/scripts/validate-and-push.sh" --hold -- no-such-command-here) > "$work/hold/out" 2>&1 && status=0 || status=$?
is "a hold of a command that is not there: exits 127" "$status" 127
# The timer signals only the process that began when the hold did: one whose start reads
# otherwise by then (its pid another's), or not at all (gone), is signalled nothing, and the
# command runs to its own end. The start reads so from the moment the command has begun, well
# inside the limit.
for mode in changed missing; do
  : > "$work/hold/marker"; : > "$work/hold/flag"
  (cd "$work" && PATH="$work/psbin:$work/bin:$PATH" FAKE_PS_TURN="$work/hold/flag" exec "$repo/scripts/validate-and-push.sh" --hold --limit 5s -- sh -c "echo \$\$ > '$work/hold/marker'; sleep 8") > "$work/hold/out" 2>&1 &
  holding=$!
  until_true reached "$work/hold/marker" || fail "a hold's start $mode: its command never started: $(cat "$work/hold/out")"
  echo "$holding $mode" > "$work/hold/flag"
  wait "$holding"; is "a hold whose start reads $mode at its limit: its command runs to its end" "$?" 0
  case "$(cat "$work/hold/out")" in *"past its limit"*) fail "a hold whose start reads $mode: signalled: $(cat "$work/hold/out")" ;; *) ok "a hold whose start reads $mode: not signalled" ;; esac
done
# A hold killed outright leaves its timer, which holds none of its output and no lock.
rm -f "$work/hold/fifo"; mkfifo "$work/hold/fifo"
cat "$work/hold/fifo" > "$work/hold/out" &
reader=$!
: > "$work/hold/marker"
(cd "$work" && PATH="$work/bin:$PATH" exec "$repo/scripts/validate-and-push.sh" --hold --limit 1m -- sh -c "echo \$\$ > '$work/hold/marker'; exec sleep 60") > "$work/hold/fifo" 2>&1 &
holding=$!
until_true reached "$work/hold/marker" || fail "a hold killed outright with its timer: its command never started: $(cat "$work/hold/out")"
held_pid="$(cat "$work/hold/marker")"
kill -KILL "$holding"; wait "$holding" 2>/dev/null
kill "$held_pid" 2>/dev/null
until_true eval "! kill -0 $reader 2>/dev/null" && ok "a hold killed outright: its timer holds none of its output" || { fail "a hold killed outright: its output is still held open"; kill "$reader"; }
is "a hold killed outright: its timer holds no slot's lock" "$(lockf -k -s -t 0 "$TOPO_VALIDATE_CACHE/slots/1/lock" echo free 2>/dev/null || echo held)" free
held_out="$(cd "$work" && PATH="$work/bin:$PATH" "$repo/scripts/validate-and-push.sh" --hold --limit 1h -- sh -c 'for _ in $(seq 100); do [ -z "$(sed -n 4p "$0" 2>/dev/null)" ] || break; sleep 0.1; done; sed -n 4p "$0"' "$TOPO_VALIDATE_CACHE/slots/1/suite" 2>/dev/null)" && status=0 || status=$?
is "a hold limited in hours: in seconds on the record" "$status:$held_out" "0:3600"
for limit in 0 0s 5d m -3 ""; do
  (cd "$work" && PATH="$work/bin:$PATH" "$repo/scripts/validate-and-push.sh" --hold --limit "$limit" -- sh -c "echo ran > '$work/hold/refused.ran'") > /dev/null 2>&1 && status=0 || status=$?
  is "a hold limited by '$limit': refused" "$status" 2
done
(cd "$work" && PATH="$work/bin:$PATH" "$repo/scripts/validate-and-push.sh" --hold --limit) > /dev/null 2>&1 && status=0 || status=$?
is "a hold with --limit and nothing after: refused" "$status" 2
[ ! -e "$work/hold/refused.ran" ] && ok "a refused limit: the command never ran" || fail "a refused limit: the command ran"
# From a worktree no validation would run in, detached and dirty: the command runs, and the
# tree, origin and the commit's statuses are as they were.
git -C "$repo" checkout -q --detach
echo dirt >> "$repo/scripts/ci-select-lane.sh"; echo x > "$repo/untracked"
tree() { git -C "$repo" status --porcelain; git -C "$repo" rev-parse HEAD; cat "$repo/scripts/ci-select-lane.sh" "$repo/untracked" | shasum; }
tree_before="$(tree)" origin_before="$(git -C "$work/hold/origin.git" for-each-ref)" posted_before="$(grep -c . "$GH_CALLS")"
(cd "$repo" && PATH="$work/bin:$PATH" scripts/validate-and-push.sh --hold -- sh -c "echo ran > '$work/hold/detached.ran'; exit 3") > "$work/hold/detached.out" 2>&1 && status=0 || status=$?
is "a hold from a detached, dirty worktree: the command's exit" "$status" 3
is "a hold from a detached, dirty worktree: the command ran" "$(cat "$work/hold/detached.ran" 2>/dev/null)" "ran"
is "a hold from a detached, dirty worktree: the tree is as it was, its files' contents too" "$(tree)" "$tree_before"
is "a hold from a detached, dirty worktree: origin is as it was" "$(git -C "$work/hold/origin.git" for-each-ref)" "$origin_before"
is "a hold from a detached, dirty worktree: nothing posted" "$(grep -c . "$GH_CALLS")" "$posted_before"
(cd "$repo" && PATH="$work/bin:$PATH" scripts/validate-and-push.sh) > "$work/hold/detached.out" 2>&1 && status=0 || status=$?
is "a validation from that worktree: refused" "$status" 2

# What a run says on its PR.
export FAKE_PRS='[{"number": 9, "isDraft": true, "isCrossRepository": true}, {"number": 7, "isDraft": true, "isCrossRepository": false}]'
said() { cat "$GH_CALLS.said" 2>/dev/null; }
marker() { said | sed -n 's/^<!-- validation-run: \([a-z]*\) -->$/\1/p' | tr '\n' ' '; }
says() { case "$(said)" in *"$2"*) ok "$1" ;; *) fail "$1: wanted '$2' in: $(said) -- $out" ;; esac; }
scratch say Apps/Client/SettingsView.swift
FAKE_SUITES="topo_unit=failure" validate
is "said, red: exits 1, origin never at the commit" "$status:$(origin_head)" "1:"
is "said, red: one comment, failed, on this repository's PR" "$(marker)$(said | grep '^===')" "failed === repos/samdu/topo/issues/7/comments"
is "said, red: the marker is the first line" "$(said | sed -n 2p)" "<!-- validation-run: failed -->"
says "said, red: names the commit" "**Validation failed** at \`${sha:0:7}\`, fast lane"
says "said, red: the red suite" "- \`topo_unit\`: **fail**, 0 min on $this_mac"
says "said, red: a green one beside it" "- \`others\`: pass, 0 min on $this_mac"
says "said, red: not pushed" "\`${sha:0:7}\` was not pushed."
is "said, red: names this run's logs" "$(said | grep -c "Logs: \`$this_mac:.*/$sha/[0-9TZ]*-[0-9]*\`")" 1
rm -f "$GH_CALLS.said"
validate
is "said, green: one comment, passed" "$status:$(marker)" "0:passed "
says "said, green: pushed and posted" "\`${sha:0:7}\` is on \`topic\` and its statuses are posted."
is "said, green: no suite is said to fail" "$(said | grep -c 'fail')" 0
rm -f "$GH_CALLS.said"
FAKE_POST=fail POST_RETRY=0 validate --no-push
is "said, the statuses refused: exits 2, incomplete" "$status:$(marker)" "2:incomplete "
says "said, the statuses refused: why" "The run ended early (exit 2): could not post local/topo_unit"
says "said, the statuses refused: the suites passed all the same" "- \`topo_unit\`: pass"
rm -f "$GH_CALLS.said"
FAKE_SAY=fail validate --no-push
is "said, the comment refused: the exit is the run's" "$status:$(marker)" "0:"
case "$out" in *"warning: could not say the verdict on #7."*) ok "said, the comment refused: a warning" ;; *) fail "said, the comment refused: $out" ;; esac
FAKE_SAY=hang PR_BOUND=1 validate --no-push
is "said, the comment hangs: bounded, the exit is the run's" "$status:$(marker)" "0:"
FAKE_PRS='[]' validate --no-push
is "said, no open PR: nothing said" "$status:$(marker)" "0:"
validate --suites none --no-push
is "said, no suite: passed" "$status:$(marker)" "0:passed "
says "said, no suite: says so" "No suite was needed."
rm -f "$GH_CALLS.said"
echo y >> "$repo/Apps/Client/SettingsView.swift"; g -C "$repo" commit -qam more; sha="$(git -C "$repo" rev-parse HEAD)"
validate --no-push
is "said, refused before its suites: nothing said" "$status:$(marker)" "2:"
# A push origin refuses after green suites: its branch moved on while they ran.
g -C "$repo" checkout -q -b elsewhere origin/main && g -C "$repo" commit -q --allow-empty -m theirs
git -C "$repo" push -q -f origin elsewhere:topic; g -C "$repo" checkout -q topic
POST_RETRY=0 validate
is "said, the push refused: exits 2, incomplete" "$status:$(marker)" "2:incomplete "
says "said, the push refused: not pushed" "\`${sha:0:7}\` was not pushed."
rm -f "$GH_CALLS.said"
# A signal in the second suite: the first's result stands, the rest have none.
begin "$repo" "$work/say/signal" "$work/say/hold" FAKE_HOLD_SUITE=topo_ui
kill "$run"; wait "$run" && status=0 || status=$?
out="$(cat "$work/say/signal.out")"
is "said, a signal: exits 143, incomplete" "$status:$(marker)" "143:incomplete "
says "said, a signal: what had ended" "- \`topo_unit\`: pass"
says "said, a signal: what had not" "- \`topo_ui\`: no result"
says "said, a signal: says so" "stopped by a signal (exit 143)"
rm -f "$GH_CALLS.said"
# A signal once the suites are over, held at the first status: never a pass. A run of its suites, a
# carry and one with no suite each have the trap.
signalled_at_post() {  # signalled_at_post <case> [args]
  local case="$1" pid; shift
  : > "$work/say/post"; rm -f "$work/say/post.reached" "$GH_CALLS.said"
  (cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_POST_HOLD="$work/say/post" scripts/validate-and-push.sh "$@" > "$work/say/post.out" 2>&1) &
  pid=$!
  for _ in $(seq 300); do [ -e "$work/say/post.reached" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
  kill "$pid"; rm -f "$work/say/post"
  wait "$pid" && status=0 || status=$?
  out="$(cat "$work/say/post.out")"
  is "said, $case signalled as it posts: exits 143, incomplete" "$status:$(marker)" "143:incomplete "
  says "said, $case signalled as it posts: its statuses are not all posted" "its statuses are not all posted."
}
git -C "$repo" push -q -f origin topic
signalled_at_post "a run"
says "said, a run signalled as it posts: the suites passed all the same" "- \`topo_unit\`: pass"
FAKE_STATUSES="$(statuses "$(st topo_unit success full)" "$(st topo_ui success full)" "$(st others success full)")"
export FAKE_STATUSES
g -C "$repo" commit -q --allow-empty -m nothing; sha="$(git -C "$repo" rev-parse HEAD)"
signalled_at_post "a carry"
says "said, a carry signalled as it posts: what it carries" "- \`topo_unit\`: pass, carried from"
unset FAKE_STATUSES
# With no suite there is no post to hold it at: the look for a red test job is.
: > "$work/say/look"; rm -f "$work/say/look.reached" "$GH_CALLS.said"
(cd "$repo" && exec env PATH="$work/bin:$PATH" FAKE_RUN_HOLD="$work/say/look" scripts/validate-and-push.sh --suites none > "$work/say/look.out" 2>&1) &
run=$!
for _ in $(seq 300); do [ -e "$work/say/look.reached" ] && break; perl -e 'select(undef,undef,undef,0.1)'; done
kill "$run"; rm -f "$work/say/look"; wait "$run" && status=0 || status=$?
out="$(cat "$work/say/look.out")"
is "said, no suite and signalled as it ends: exits 143, incomplete" "$status:$(marker)" "143:incomplete "
rm -f "$GH_CALLS.said"
# Cut off: its output's reader gone (SIGPIPE), as an ssh that drops.
git -C "$repo" push -q -f origin topic
(cd "$repo" && PATH="$work/bin:$PATH" FAKE_SUITE_SLOW=1 scripts/validate-and-push.sh --no-push --suites "topo_unit others" 2>/dev/null | head -n 1 > /dev/null)
for _ in $(seq 100); do [ -z "$(marker)" ] || break; perl -e 'select(undef,undef,undef,0.1)'; done
out=""
is "said, its output's reader gone: incomplete, never passed" "$(marker)" "incomplete "
says "said, its output's reader gone: says so" "The run was cut off"
rm -f "$GH_CALLS.said"
# Behind a sibling's slot until the wait runs out.
sibling say other Apps/Client/SettingsView.swift
begin "$other" "$work/say/sib" "$work/say/hold" FAKE_PRS='[]'
LOCK_WAIT=2 validate
is "said, gave up waiting: exits 2, incomplete" "$status:$(marker)" "2:incomplete "
says "said, gave up waiting: no suite has a result" "- \`topo_unit\`: no result"
says "said, gave up waiting: why" "The run ended early (exit 2): gave up after waiting"
kill "$run"; wait "$run" 2>/dev/null
rm -f "$GH_CALLS.said"
(cd "$repo" && PATH="$work/bin:$PATH" scripts/validate-and-push.sh --hold -- true) > /dev/null 2>&1
is "said, a hold: nothing said" "$(marker)" ""
unset FAKE_PRS

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"

