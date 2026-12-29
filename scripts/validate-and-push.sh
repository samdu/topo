#!/usr/bin/env bash
# The engineer's push, and the merge gate's evidence: runs the PR check's Mac suites on this Mac
# at the commit being pushed, pushes that commit, and posts each suite's result to it as a commit
# status, which is what pr-validate.yaml's `test` job requires in place of a hosted macOS run.
#
#   scripts/validate-and-push.sh [--no-push] [--after-verdict] [--suites "<suite>..."|all|none] [--lane fast|full]
#   scripts/validate-and-push.sh --hold [--limit <time>] -- <command…>
#
# Run from the worktree whose HEAD is the commit to push, on its branch. In order:
#
#   1. Chooses the suites and the lane as the `select` job does, from the paths the commit
#      changes against its merge base with origin/main (fetched first), with the commit's own
#      scripts/ci-select-suites.sh and scripts/ci-select-lane.sh over the SUITE_RULES,
#      VOICE_PATHS and PRESS_PATHS lists read out of the commit's own .github/workflows/pr-validate.yaml.
#      topo_ui takes its microphone part (`mic`) on the full lane or when a changed path is on
#      PRESS_PATHS, and is its quiet part alone (`topo_ui:quiet`, on any Mac) otherwise; --lane full,
#      and --suites naming topo_ui or all, run it whole.
#      --suites and --lane override the choice, for a head whose `test` job names a status this
#      choice left out (the two read different diffs once main has moved under the branch).
#      --suites also takes `launch`, the app opened once, which no path selects, `all` leaves
#      out and `test` never asks for: publish-topo.sh --prototype reads its status. A run of
#      it, alone or with `topo_unit`, goes ahead of the others in the line (step 3).
#      With `topo_ui` and its microphone part chosen it asks whether this shell holds the microphone grant the audio
#      lane needs, and exits 2 at once when it does not, as a shell started over ssh never
#      does, unless this Mac is kept out (step 3): such a run is started in a session of its own
#      on buddy's tmux server (docs/testing.md).
#      A head whose tree differs from a green head of the branch (origin's, or the commit's
#      first parent when origin is at the commit) only in paths that select no suite, a merge
#      of main that brought documentation, runs nothing: each suite chosen has a success on
#      that head on this lane, and those successes are posted to it, carried (step 5).
#   2. Takes a slot for each suite it runs here, which is a checkout: one of
#      TOPO_VALIDATE_SLOTS directories (or as many as slots.count in the cache says, which
#      validate-host.sh writes on a lent Mac and buddybox has none of) under ~/Library/Caches/topo-validate/slots, each with a
#      lock held for that suite alone and a validation worktree of this repository, detached
#      at the commit. There is one unless more are asked for, so one suite is on this Mac at a
#      time and another waits: buddybox shares its memory with the house's voice assistant,
#      and one suite's simulators are what it has room for. A run holds no slot while a suite
#      of its runs on another Mac, while it waits for one, or while it waits for a suite's
#      name here. So what runs is the commit and
#      nothing else: uncommitted changes and untracked files in the engineer's worktree are not
#      in it, and the projects XcodeGen regenerates are not written over the engineer's. A
#      slot's path never changes, so its DerivedData, the guest's framework and build/ stay
#      warm; with TOPO_VALIDATE_SLOTS=2 two runs at once are in two slots.
#   3. Runs each suite under that suite's own lock (suite-<name>.lock beside the slots), one
#      call of scripts/mac-suite.sh a suite, the commit's own copy: the first of the suites
#      still to run whose lock is free, in the order they were chosen or asked for, so a run
#      whose `topo_unit` is a sibling's goes on with its next. One suite of a name runs on this
#      Mac at a time (the audio lane is one per Mac), and with more slots than one two runs
#      overlap in two different suites. The waits for a slot and for a suite are LOCK_WAIT
#      seconds between them (three hours), begun again each
#      time a run ahead leaves the line or a slot changes hands while the run waits for a checkout
#      or for a suite's name, so a run is never sent away from a line that is moving. The wait for a slot
#      is in the order the runs began: a run that has to wait takes a ticket in
#      ~/Library/Caches/topo-validate/queue, named for the microsecond the run began (since
#      this Mac started) and its pid, and only the run whose ticket is first asks for a slot. A run
#      of `launch`, alone or with `topo_unit`, comes before every other: its ticket is named in
#      seconds, which sorts first. A
#      ticket whose process is gone holds nobody. The wait for a suite's name here is in the
#      same line: a ticket names the suites its run still has to run here, and holds a run
#      behind it up only while one of those names is free. A run that has just let a slot go
#      is back in the line at once, in its own place, for its next suite here. The waits for
#      another Mac are in no order. A run that reached the line
#      within one look of another, one that came back to it from asking another Mac in the
#      look it was freed, can still take a slot out of turn. Reading the line and taking a
#      suite's name and a slot are one step, under the line's own lock
#      (~/Library/Caches/topo-validate/queue.lock), so no name is taken while a run reads the line.
#      With another Mac named (TOPO_VALIDATE_HOSTS="thicc-boi", or a line of
#      ~/Library/Caches/topo-validate/hosts while the variable is not set, which is what
#      scripts/validate-host.sh writes, read again at each look; neither by default)
#      `topo_unit`, `others`, `scripts` and `launch` go there first, over ssh, and here only when it is busy or
#      cannot be used: the commit is pushed to a repository of the Mac's own
#      (~/Library/Caches/topo-validate/repo.git there), checked out in a validation
#      worktree there under its lock (one such worktree, or two where validate-host.sh lent
#      the Mac for two validations at once, and never two suites of one name), the commit's `scripts/mac-suite.sh --check` asked whether
#      the Mac can run the suite, and the suite run in its login session, held awake, its
#      results copied into this run's logs. `topo_ui` goes as its two parts then: the
#      quiet one (`topo_ui:quiet`, every UI class but the microphone's) there as any suite,
#      and the microphone's (`topo_ui:mic`) here, last, while this Mac takes suites and this
#      shell holds the microphone grant. With this Mac kept out, or no grant here, it goes to a
#      lent Mac instead, asked first: one whose --check says it is not prepared for it (exit 3:
#      no BlackHole among its inputs, no SwitchAudioSource, or no tmux session topo-mic holding
#      the grant) is not asked it again, and with none prepared the run exits 2. There it runs in a
#      window of that session, its output copied into this run's log. With the Mac
#      busy, unusable or losing the quiet part, `topo_ui` runs here whole in one call. A Mac that lacks something is said
#      and asked again (a minute on, then every ten), its suites running here meanwhile; one
#      that is not reached or loses the suite partway is said and runs nothing more of this
#      validation. Neither is ever a red suite: the suite runs here. A pass counts only when the connection outlived it. A red result the Mac
#      wrote is red, as this Mac's would be, whatever there made it so. With this Mac kept out
#      (TOPO_VALIDATE_HERE=off, or here.off in the cache, which `validate-host.sh here off`
#      writes) nothing runs here: every suite waits for a lent Mac, in the same allowance, out of
#      the line with a mark in waiting/; a run that has suites and no lent Mac is refused before
#      it waits, one that loses its last lent Mac exits 2, and a hold is refused, waiting or not.
#   4. Pushes the commit to its branch on origin, without force, only when every suite passed.
#      A red suite pushes nothing. --no-push never pushes. A push to a PR that is ready and whose
#      newest Codex verdict read an earlier head is refused before any suite runs, since it
#      would start a review round nobody chose; --after-verdict pushes it anyway.
#   5. Posts the statuses to the commit, once origin's branch is at it: `local/<suite>` as
#      `success` or `failure` for each suite run, and `local/real_ear` beside a `topo_ui` that
#      passed on the full lane, and `local/mic` beside one whose microphone part ran and passed.
#      `topo_ui` run as its two parts is the one status, a success when both are; without its
#      microphone part it is the quiet part's, and its description says `quiet part`. GitHub takes a status only for a commit it has, which is why the
#      push comes first; a commit that was already origin's head when the run began (a draft
#      pushed without this script) gets its statuses whatever the suites did. A suite the choice
#      left out gets none, and `test` asks for none.
#   6. Re-runs the `test` job of the commit's newest pull_request run when that run has
#      concluded with `test` red, which is a head validated after its push: `test` waited two
#      minutes for a status and gave up. Only that job (`gh run rerun --job`), and what depends
#      on it.
#   7. Says the run's verdict on the branch's open PR, a draft included, as the last thing it
#      does however it ends: one comment, a line for each suite, the commit and where the logs
#      are. The `githubpr` channel hands it to the sessions subscribed to the PR, which is how
#      the one that began the run learns its result (docs/testing.md). A comment, since a red
#      run's commit is never pushed and GitHub takes a status only for a commit it has. A run
#      refused before its suites were due (step 1), a hold, a branch with no open PR and a
#      SIGKILL say nothing there; a comment that fails is a warning and changes no exit. Every
#      call to GitHub from the suites on, but the push, is bounded (PR_BOUND, 30 s).
#
# Each status's description says pass or fail, the lane, the minutes and where the logs are:
# this Mac, by its name, and ~/Library/Logs/topo-validate/<sha>/ on it (the Mac alone where
# the two would pass GitHub's 140 characters, cut at its end where even that would), one directory per run inside it (named for
# when the run began, UTC), so a head run again after a red
# keeps the red run's logs. The ten newest commits are kept, and each one's five newest runs. It exits 0
# when every suite passed and the statuses are posted, 1 on a red suite, 2 on anything that
# stopped it earlier, and 143 when a signal ended it, its suite ended with it (one on another
# Mac while that Mac answers; within about a minute and a half, the signal is heard anyway).
#
# A SIGKILL ends the script and not its suite, and the kernel drops the locks with the script.
# So the suite's pid and name are on record in its slot (slots/<n>/suite), and while that suite
# is still going no run takes the slot, whose checkout would be moved to another commit under
# it, and none starts a suite of its name.
#
# --hold -- <command…> validates nothing: it waits in the same line, takes a slot, and runs
# the command with it held, as a suite is run (its pid on
# record in the slot, nothing it leaves behind holding the slot), then exits with the
# command's status. It asks nothing of the tree, runs no suite, pushes and posts nothing. A
# simulator run by hand goes through it, so it is never beside a validation's suite here. Run on
# a lent Mac, from a worktree there, it takes one of that Mac's slots (slots.count there), and
# its record in the slot (slots/<n>/suite) keeps a validation's suite sent there off it, a
# command a SIGKILL of this script left going included (on_host's record_live). Such a command runs
# on to its own end there: the limit is this script's, and the janitor reads buddybox's slots.
# The command has a time limit, HOLD_LIMIT unless --limit names one (`<n>` minutes, or `<n>s`,
# `<n>m`, `<n>h`), counted from its start. The command runs in a process group of its own, and
# at the limit that group is sent SIGTERM, then SIGKILL when it has not ended HOLD_KILL_AFTER
# seconds on, and the hold exits 124. The limit is on the slot's record beside the command's pid,
# where the janitor reads a hold that stands past it (docs/janitor.md). A signal to the hold ends
# the command the same way. The group is kept beside the record (slots/<n>/group.<pid>), which the
# command or a run can take away. The command has a simulator the hold makes once it has the slot
# and deletes as it ends, its udid in TOPO_HOLD_UDID (docs/testing.md).
# The whole script is one { … } block ending in `exit`, so bash parses it all before running
# any of it. Bash otherwise reads a script as it goes, from the engineer's worktree, and an edit
# to this file there while a suite runs would hand the rest of the run a different file.
{
set -euo pipefail

cache="${TOPO_VALIDATE_CACHE:-$HOME/Library/Caches/topo-validate}"
logs_root="${TOPO_VALIDATE_LOGS:-$HOME/Library/Logs/topo-validate}"
repo_slug="${TOPO_VALIDATE_REPO:-samdu/topo}"
LOCK_WAIT="${LOCK_WAIT:-10800}"
LOCK_POLL="${LOCK_POLL:-5}"   # seconds between looks at a lock that is held
QUEUE_WAIT="${QUEUE_WAIT:-60}"   # seconds to wait for the line's lock before looking again
HOST_RETRY="${HOST_RETRY:-60}"   # seconds before a Mac found busy is asked again
HOST_REFUSED_RETRY="${HOST_REFUSED_RETRY:-600}"   # seconds before a Mac that refused twice is asked again
HOLD_LIMIT=30m   # what a --hold command has unless --limit names another
HOLD_KILL_AFTER="${HOLD_KILL_AFTER:-10}"   # seconds a held command has to end at its limit before SIGKILL
HOLD_SIM_BOUND="${HOLD_SIM_BOUND:-120}"   # seconds each simctl call a hold makes has
# The runtime a hold's simulator is made from: mac-suite.sh's IOS_SIMULATOR_RUNTIME, which
# scripts/tests/validate-and-push-test.sh holds this to.
HOLD_RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-3"
# When this run began, in microseconds: its place in the line for a slot, whenever it gets
# there (a prototype's is cut to seconds below, which puts it first). By the clock that counts from this Mac's start and is never set, so no correction of
# the time of day puts a later run first; a ticket from before a restart is of a pid long gone.
arrived="$(perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e 'printf "%.0f", clock_gettime(CLOCK_MONOTONIC) * 1e6')"
[[ "$arrived" =~ ^[0-9]{1,16}$ ]] || { echo "error: could not read this Mac's clock for a place in the line." >&2; exit 2; }
# The slots here: TOPO_VALIDATE_SLOTS, or on a Mac validate-host.sh lent, the count it wrote
# there (slots.count), so a hold run on that Mac takes the slots its validations use.
SLOTS="${TOPO_VALIDATE_SLOTS:-$(cat "$cache/slots.count" 2>/dev/null || true)}"
case "${TOPO_VALIDATE_SLOTS-}:$SLOTS" in :1 | :2) ;; :*) SLOTS=1 ;; esac
KEEP_LOGS=10
KEEP_RUNS=5
POST_RETRY="${POST_RETRY:-3}"   # seconds before a status is posted again, times the try
SUITES=(topo_unit topo_ui others scripts)
# What `--suites all` runs: `others` runs the tests `scripts` is.
EVERY=(topo_unit topo_ui others)
# What --suites may name: those, and `launch`, which no path selects and `all` leaves out: the
# app opened once, for a prototype build (docs/process.md, *A prototype build*).
NAMED=("${SUITES[@]}" launch)

push=yes
after_verdict=no
suites_arg=""
lane_arg=""
hold=no
hold_command=()
hold_limit="$HOLD_LIMIT"
while [ $# -gt 0 ]; do
  case "$1" in
    --hold)
      shift
      if [ "${1-}" = --limit ]; then hold_limit="${2-}"; shift 2 || shift $#; fi
      [ "${1-}" = -- ] && [ $# -ge 2 ] || { echo "--hold takes a command after --: --hold [--limit <time>] -- <command>..." >&2; exit 2; }
      hold=yes; shift; hold_command=("$@"); break
      ;;
    --no-push) push=no; shift ;;
    --after-verdict) after_verdict=yes; shift ;;
    --suites) suites_arg="${2:-}"; [ -n "$suites_arg" ] || { echo "--suites takes suite names, all or none" >&2; exit 2; }; shift 2 ;;
    --lane) lane_arg="${2:-}"; [ -n "$lane_arg" ] || { echo "--lane takes full or fast" >&2; exit 2; }; shift 2 ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
done
case "$lane_arg" in "" | full | fast) ;; *) echo "no such lane '$lane_arg': full or fast" >&2; exit 2 ;; esac
# The hold's limit in seconds: <n> minutes, or <n> with s, m or h.
hold_limit_s=0
if [[ "$hold_limit" =~ ^([0-9]{1,6})([smh]?)$ ]]; then
  case "${BASH_REMATCH[2]}" in
    s) hold_limit_s=$((10#${BASH_REMATCH[1]})) ;;
    h) hold_limit_s=$((10#${BASH_REMATCH[1]} * 3600)) ;;
    *) hold_limit_s=$((10#${BASH_REMATCH[1]} * 60)) ;;
  esac
fi
[ "$hold_limit_s" -gt 0 ] || { echo "--limit is '$hold_limit': a time more than none, <n> minutes or <n>s, <n>m or <n>h" >&2; exit 2; }
case "$SLOTS" in "" | *[!0-9]* | 0) echo "TOPO_VALIDATE_SLOTS is '$SLOTS': a count of checkouts, one or more" >&2; exit 2 ;; esac

# bounded <seconds> <command…> — the command, ended by SIGALRM past the bound.
bounded() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }
died=""   # why the run ended early, for its PR
die() { died="$*"; echo "error: $*" >&2; exit 2; }
# Whether this Mac is kept out of validation: TOPO_VALIDATE_HERE=off for one run, or here.off in
# the cache while the variable is not set, which `scripts/validate-host.sh here off` writes. Kept
# out, no suite and no hold runs here: every suite goes to a lent Mac and waits for one, and none
# comes back here. Read again at each look, as the hosts are.
case "${TOPO_VALIDATE_HERE-}" in "" | on | off) ;; *) die "TOPO_VALIDATE_HERE is '$TOPO_VALIDATE_HERE': on or off" ;; esac
here_off() {
  case "${TOPO_VALIDATE_HERE-}" in
    off) return 0 ;;
    on) return 1 ;;
    *) [ -e "$cache/here.off" ] ;;
  esac
}
if [ -n "${TOPO_VALIDATE_HERE-}" ]; then
  kept_out="this Mac is kept out of validation (TOPO_VALIDATE_HERE=$TOPO_VALIDATE_HERE)"
else
  kept_out="this Mac is kept out of validation ($cache/here.off, which \`scripts/validate-host.sh here on\` takes away)"
fi
# When a pid began, as ps's lstart gives it in one zone and one locale whatever the caller's are,
# so two runs from two sessions read the same words. Empty for a pid that is not running.
# A command is given its locale through env, never as an assignment of the shell's own: bash
# sets its own locale again after such an assignment, and a Homebrew bash linked to gettext's
# libintl, with LANG and LC_ALL unset, asks CoreFoundation for the preferred languages to do
# it, which inside a forked subshell (`$( … )`) on an account whose AppleLocale carries a
# region override (`@rg=`) can segfault the subshell (a keeper that dies reads as a red suite).
#
# The readers of what is running, the same text here and on a lent Mac, where on_host is sent it
# ahead of its own. A pid alone can be another process's by then, so a process is a pid and when
# it began. A start ps does not answer for a pid that is running is read as that process: ps can
# answer nothing for a live pid on a loaded Mac, and a process read as gone is a slot, a name or
# logs taken from under it. `going` and `left_in` read a validation's run by its name in the
# arguments of its processes (on_host), and a listing that cannot be read is a run still going.
# The listing is read whole and counted, since a grep that left at its first match would end what
# writes to it with SIGPIPE, which pipefail reads as no match.
readers='
began_of() { env LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null || true; }
is_process() {  # is_process <pid> <began>
  local now
  [ -n "$1" ] && [ -n "$2" ] || return 1
  now="$(began_of "$1")"
  [ "$now" = "$2" ] || { [ -z "$now" ] && kill -0 "$1" 2>/dev/null; }
}
record_live() {  # record_live <file whose first two lines are a pid and when it began>
  local pid="" began=""
  { IFS= read -r pid; IFS= read -r began; } 2>/dev/null < "$1" || true
  is_process "$pid" "$began"
}
going() {  # going <run>
  local processes
  processes="$(ps -axww -o args=)" && [ -n "$processes" ] || return 0
  [ "$(grep -v grep <<< "$processes" | grep -c -e "$cache/logs/$1[\" ]" -e " -s -- [0-9a-f]\{40\} [a-z]* [a-z_:]* $1\$" || true)" -gt 0 ]
}
left_in() { [ -s "$1/run" ] && going "$(sed -n 1p "$1/run")"; }
'
eval "$readers"

# A hold validates nothing, so it asks nothing of the tree: no commit, branch, fetch or suite.
branch="by hand" sha="" short="${hold_command[0]-}" lane="" mic=yes mic_here=yes chosen=()
short="${short##*/}"
if [ "$hold" = no ]; then
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not in a git worktree."
  cd "$top"
  branch="$(git symbolic-ref --quiet --short HEAD)" || die "HEAD is detached; check out the branch the commit is pushed to."
  [ "$branch" != main ] || die "this is main; a change lands as a PR from its own branch."
  sha="$(git rev-parse HEAD)"
  short="${sha:0:7}"
  if [ -n "$(git status --porcelain)" ]; then
    echo "warning: this worktree has uncommitted changes or untracked files; they are not in $short, which is what is validated and pushed." >&2
  fi

  git fetch --quiet origin main || die "could not fetch origin/main to choose the suites against."
  base="$(git merge-base origin/main "$sha")" || die "$short has no merge base with origin/main."

  # Whether origin's branch is at the commit, read from origin and never a local ref.
  remote_head() { git ls-remote origin "refs/heads/$branch" | cut -f1; }
  already_pushed=no
  [ "$(remote_head)" != "$sha" ] || already_pushed=yes
  if [ "$push" = no ] && [ "$already_pushed" = no ]; then
    die "origin's $branch is not at $short, and --no-push posts only to a commit origin already has as the branch's head."
  fi

  # A push to a ready PR whose newest Codex verdict read an earlier head starts a review round
  # nobody chose, out of the three the cap allows: a fix after a verdict goes to a draft, which the
  # engineer marks ready when it wants the round. Asked before any suite runs, so a refusal
  # costs no queue. --after-verdict is the push meant anyway. A PR list or a comment read that
  # fails is said and refuses nothing, since GitHub being slow is no reason to hold a push.
  if [ "$push" = yes ] && [ "$already_pushed" = no ] && [ "$after_verdict" = no ]; then
    if open_pr="$(gh pr list --repo "$repo_slug" --head "$branch" --state open --json number,isDraft \
        --jq '.[0] | select(. != null) | "\(.number) \(.isDraft)"' 2>/dev/null)"; then
      if [ -n "$open_pr" ] && [ "${open_pr#* }" = false ]; then
        # One JSON string a verdict, oldest first, so the newest is the last line whole, and its
        # head is its second line alone, as scripts/review-prompt.sh reads it: a marker a finding
        # quotes further down is the finding's, not the verdict's.
        if marks="$(gh api --paginate "repos/$repo_slug/issues/${open_pr%% *}/comments" \
            --jq '.[] | select(.user.login == "github-actions[bot]" and (.body | startswith("<!-- agent-review: codex -->"))) | .body | @json' 2>/dev/null)" \
            && newest="$(tail -n 1 <<<"$marks" | jq -r 'select(. != null)' 2>/dev/null)"; then
          read_at="$(sed -n '2s/^<!-- agent-review-sha: \([0-9a-f]*\) -->$/\1/p' <<<"$newest")"
          if [ -n "$read_at" ] && [ "$read_at" != "$sha" ]; then
            die "#${open_pr%% *} is ready and its newest Codex verdict read ${read_at:0:7}: a push of $short to it starts another review round. Put it back to draft first (gh pr ready ${open_pr%% *} --undo), or pass --after-verdict to push it anyway."
          fi
        else
          echo "warning: could not read #${open_pr%% *}'s comments to see whether a verdict stands; going on." >&2
        fi
      fi
    else
      echo "warning: could not ask GitHub for $branch's open PR to see whether a verdict stands; going on." >&2
    fi
  fi

  # The lists `select` reads, out of the commit's own workflow.
  workflow="$(git show "$sha:.github/workflows/pr-validate.yaml")" || die "$short has no .github/workflows/pr-validate.yaml."
  list() {  # list <step id> <env name>
    ruby -ryaml -e '
      w = YAML.safe_load(STDIN.read, aliases: true)
      print w.fetch("jobs").fetch("select").fetch("steps").find { |s| s["id"] == ARGV[0] }.fetch("env").fetch(ARGV[1])
    ' "$1" "$2" <<<"$workflow"
  }
  rules="$(list suites SUITE_RULES)" || die "could not read SUITE_RULES from $short's workflow."
  voice="$(list lane VOICE_PATHS)" || die "could not read VOICE_PATHS from $short's workflow."
  # The lane step was read for VOICE_PATHS, so a PRESS_PATHS not read is one not there, and then
  # the microphone part runs, as it did before the list.
  press="$(list lane PRESS_PATHS 2>/dev/null)" || press=""

  # The selectors are the commit's own too, as `select` runs them: a copy edited and not committed
  # in this worktree would choose here what the workflow does not.
  selectors="$(mktemp -d -t topo-validate-select)" || die "could not make a directory for the commit's selectors."
  # A run's mark on its logs stands until the run is over, its push and its statuses included.
  # What it holds goes first, and then the PR is told, by a run whose suites were due.
  trap 'ended=$?; rm -rf "$selectors"; [ -z "${logs-}" ] || rm -f "$logs/running"; [ -z "${ticket-}" ] || rm -f "$ticket"; [ -z "${away-}" ] || rm -f "$away"; [ -z "${due-}" ] || tell_pr "$ended"' EXIT
  for selector in ci-select-suites.sh ci-select-lane.sh; do
    git show "$sha:scripts/$selector" > "$selectors/$selector" || die "$short has no scripts/$selector."
  done
  # yq, which the selector reads project.yml and the workflow with for the paths SUITE_RULES says
  # `read`, fetched by the commit's own fetcher at its pin. A commit with none, or a fetch that
  # fails, gives the selector no yq, and those paths run every suite.
  yq=""
  if git show "$sha:scripts/fetch-yq.sh" > "$selectors/fetch-yq.sh" 2>/dev/null; then
    yq="$(bash "$selectors/fetch-yq.sh" "$cache/yq" 2>/dev/null)" \
      || { yq=""; echo "warning: yq could not be fetched; a path read by its content runs every suite." >&2; }
  fi
  selection="$(YQ="$yq" SUITE_RULES="$rules" bash "$selectors/ci-select-suites.sh" --git "$base" "$sha" 2>/dev/null)" || die "scripts/ci-select-suites.sh failed."
  lane="$(VOICE_PATHS="$voice" bash "$selectors/ci-select-lane.sh" --git "$base" "$sha" 2>/dev/null | sed -n 's/^lane=//p')"
  case "$lane" in full | fast) ;; *) die "scripts/ci-select-lane.sh gave no lane." ;; esac
  # topo_ui's microphone part: on the full lane, or a changed path on the press path. Anything
  # but `fast` over that list, an unread diff or a missing list included, runs it.
  mic=yes
  if [ "$lane" = fast ] && [ -n "$press" ] \
    && [ "$(VOICE_PATHS="$press" bash "$selectors/ci-select-lane.sh" --git "$base" "$sha" 2>/dev/null | sed -n 's/^lane=//p')" = fast ]; then
    mic=no
  fi
  chosen=()
  for suite in "${SUITES[@]}"; do
    case "$(sed -n "s/^$suite=//p" <<<"$selection")" in
      true) chosen+=("$suite") ;;
      false) ;;
      *) die "scripts/ci-select-suites.sh said neither true nor false for $suite." ;;
    esac
  done
  echo "select: ${chosen[*]:-no suite} ($(sed -n 's/^reason=//p' <<<"$selection")); lane $lane; microphone part $mic"
  case "$suites_arg" in
    "") ;;
    all) chosen=("${EVERY[@]}") ;;
    none) chosen=() ;;
    *)
      chosen=()
      for suite in $suites_arg; do
        case " ${chosen[*]-} " in *" $suite "*) continue ;; esac
        case " ${NAMED[*]} " in *" $suite "*) chosen+=("$suite") ;; *) die "no such suite '$suite': one of ${NAMED[*]}, all or none." ;; esac
      done
      ;;
  esac
  # A run of `launch`, alone or with topo_unit, is a prototype's, for somebody waiting to try it,
  # and goes ahead of every run that is not: its place is its arrival in seconds, which sorts before any in
  # microseconds, for every copy of this script that reads the line. No running suite is stopped.
  case "${chosen[*]-}" in launch | "launch topo_unit" | "topo_unit launch") arrived=$((10#$arrived / 1000000)) ;; esac
  [ -z "$lane_arg" ] || lane="$lane_arg"
  # The full lane, or topo_ui named by hand, runs the part: --suites runs what it names whole.
  [ "$lane" = fast ] || mic=yes
  case " $suites_arg " in *" topo_ui "* | " all ") mic=yes ;; esac
  [ -z "$suites_arg$lane_arg" ] || echo "asked for: ${chosen[*]:-no suite}; lane $lane; microphone part $mic"

  # A head whose tree differs from a green one of the branch's only where no suite looks (a
  # merge of main that brought documentation, its conflict resolved) carries that head's
  # results rather than running them again: the code the suites ran is the same code. The
  # green head is origin's branch, or the commit's first parent when origin is at the commit
  # already, and an ancestor of it; the difference is judged by the commit's own selector
  # over the two trees, as the suites are chosen; and every suite chosen here has a success
  # on it on this lane (a full lane's success serves a fast one, topo_ui's full lane wants
  # local/real_ear beside it, and its microphone part local/mic). Anything unread or unmet runs the suites as ever, and
  # --suites or --lane always does.
  carried=""
  if [ -z "$suites_arg$lane_arg" ] && [ "${#chosen[@]}" -gt 0 ]; then
    green="$(remote_head 2>/dev/null)" || green=""
    [ "$green" != "$sha" ] || green="$(git rev-parse --verify --quiet "$sha^1" || true)"
    if [ -n "$green" ] && git merge-base --is-ancestor "$green" "$sha" 2>/dev/null \
      && { git diff --quiet "$green" "$sha" 2>/dev/null \
           || { between="$(YQ="$yq" SUITE_RULES="$rules" bash "$selectors/ci-select-suites.sh" --git "$green" "$sha" 2>/dev/null)" \
                && ! grep -q '=true$' <<<"$between"; }; } \
      && statuses="$(gh api "repos/$repo_slug/commits/$green/status?per_page=100" \
           --jq '.statuses[] | "\(.context)\t\(.state)\t\(.description)"' 2>/dev/null)"; then
      carried="$green"
      for suite in "${chosen[@]}"; do
        case "$(awk -F '\t' -v c="local/$suite" '$1 == c { print $2 "\t" $3 }' <<<"$statuses")" in
          "success"$'\t'"$suite passed, full lane,"*) ;;
          "success"$'\t'"$suite passed, fast lane,"*) [ "$lane" = fast ] || carried="" ;;
          *) carried="" ;;
        esac
      done
      case "$lane: ${chosen[*]} " in
        "full: "*" topo_ui "* | "full: topo_ui "*) grep -q "^local/real_ear"$'\t'"success"$'\t' <<<"$statuses" || carried="" ;;
      esac
      # The microphone part called for wants it passed there too: a quiet part's topo_ui, or a
      # head from before local/mic, carries nothing.
      case "$mic: ${chosen[*]} " in
        "yes: "*" topo_ui "* | "yes: topo_ui "*) grep -q "^local/mic"$'\t'"success"$'\t' <<<"$statuses" || carried="" ;;
      esac
    fi
    if [ -n "$carried" ]; then
      echo "carry: $short differs from ${carried:0:7}, green on the $lane lane for ${chosen[*]}, only where no suite looks; its results are carried, and no suite runs."
    fi
  fi

  # topo_ui's microphone lane hears only with the microphone granted to the process macOS holds
  # responsible for this shell, which over ssh is sshd-keygen-wrapper and never has it
  # (docs/simulator.md). Asked before any wait, so a run that would run the part here and hear
  # silence takes no place in the line and no slot for a suite that would fail late. Kept out,
  # the part goes to a lent Mac prepared for it (scripts/mac-suite.sh --check), so no grant
  # here is no refusal, and the part never runs here (mic_here) should the switch be undone
  # mid-run. Asking never prompts and changes no grant: 3 is authorized, and 0 to 2 are not.
  case "$carried:$mic: ${chosen[*]-} " in
    ":yes: "*" topo_ui "* | ":yes: topo_ui "*)
      grant="$(osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSBundle.bundleWithPath("/System/Library/Frameworks/AVFoundation.framework").load; ObjC.unwrap($.NSClassFromString("AVCaptureDevice").authorizationStatusForMediaType("soun"))' 2>/dev/null || true)"
      case "$grant" in
        3) ;;
        0 | 1 | 2)
          mic_here=no
          here_off || die "topo_ui's audio lane would hear silence: this shell holds no microphone grant (auth=$grant), which a shell started over ssh never does. Start the run in a session of its own on buddy's tmux server: ssh buddybox 'tmux -N new-session -d -s validate-<topic> -c <worktree> \"scripts/validate-and-push.sh > <log> 2>&1\"' (docs/testing.md). Nothing is pushed or posted." ;;
        *) echo "warning: could not ask whether this shell holds the microphone grant topo_ui's audio lane needs (got '$grant'); going on." >&2 ;;
      esac
      ;;
  esac
fi

commit_logs="$logs_root/$sha"
logs=""   # this run's own directory under the commit's, made once the slot is held
# The Mac the run began on, as ssh names it: lent Macs are named in lower case, and macOS may
# answer with a laptop's name capitalised.
host="$(hostname -s | tr '[:upper:]' '[:lower:]')"
results=""   # `<suite>=success|failure` lines, as mac-suite.sh wrote them
took=""      # `<suite>=<minutes>` lines
minutes=0

# The suite a slot has on record, as `<pid> <suite>`, while it is still running: one whose
# script was killed outright. A record with no start is of nothing live.
orphan_in() {  # orphan_in <directory holding a `suite` record>
  [ -s "$1/suite" ] && record_live "$1/suite" || return 1
  echo "$(sed -n 1p "$1/suite") $(sed -n 3p "$1/suite")"
}
# One look's wait at something held, against the LOCK_WAIT seconds the run has for all of them;
# who holds it is said when the wait begins, when what is waited for changes (a suite's name,
# then a checkout), and every ten minutes after. The line moving is not waiting on something
# stuck: when, waiting for a checkout or for a suite's name, the run finds a ticket that was
# ahead of it at its last look gone from the line (served, or its run ended) or a slot's holder
# changed (a sibling's suite of the name it waits for ends as its slot is let go), the allowance
# begins again, so a run deep in a line that moves keeps its place for as long as it moves, and
# the allowance runs out only on a line that has stood still for all of it. Which of a run's
# names reads free is no part of it: every run in the line asks each name's lock at each look,
# so that flickers on a line that stands still.
waited=0
say_at=0
said_for=""
line_was=""      # the tickets ahead of this run at its last wait
holders_was=""   # and the slots' holders then
looked=""
waiting() {  # waiting <for what> <who holds it> [seconds already waited, in place of the wait]
  local line_now holders_now
  line_now="$(env LC_ALL=C ls -1 "$queue" 2>/dev/null | env LC_ALL=C sort | while IFS= read -r name; do
    [[ "$name" =~ ^[0-9]{16}-[0-9]{7}$ ]] || continue
    [ "$queue/$name" != "$ticket" ] || break
    echo "$name"
  done)"
  holders_now="$(cat "$cache"/slots/*/holder 2>/dev/null || true)"
  if [ -n "$looked" ] && { [ "$holders_now" != "$holders_was" ] \
    || [ -n "$(env LC_ALL=C comm -23 <(echo "$line_was") <(echo "$line_now") | grep . || true)" ]; }; then
    waited=0 say_at=0
  fi
  line_was="$line_now" holders_was="$holders_now" looked=yes
  [ "$waited" -lt "$LOCK_WAIT" ] || die "gave up after waiting $((LOCK_WAIT / 60)) min, the last of it for $1 ($2). Nothing is pushed or posted."
  if [ "$waited" -ge "$say_at" ] || [ "$1" != "$said_for" ]; then
    echo "Waiting for $1 ($2); up to $(((LOCK_WAIT - waited) / 60)) min more."
    say_at=$((waited + 600)) said_for="$1"
  fi
  [ -n "${3-}" ] || sleep "$LOCK_POLL"
  waited=$((waited + ${3:-$LOCK_POLL}))
}

# The other Macs a suite may run on, off unless named: TOPO_VALIDATE_HOSTS, or the lines of
# $cache/hosts when that is not set at all, each an ssh alias. The file is read again at each
# look of a run that has suites still to run, so a Mac lent while it waits takes its next one and
# one taken back is asked nothing more; a Mac this run has dropped stays dropped.
dropped=" "   # the Macs that ran nothing more of this validation
read_hosts() {  # read_hosts <die|skip>: $hosts, a name that is no ssh alias refused or left out
  local name named
  if [ -n "${TOPO_VALIDATE_HOSTS+set}" ]; then
    named="$TOPO_VALIDATE_HOSTS"
  else
    named="$(sed -e 's/#.*//' "$cache/hosts" 2>/dev/null | tr '\n' ' ' || true)"
  fi
  hosts=""
  set -f   # a name is never a pattern over this directory
  for name in $named; do
    case "$name" in
      *[!A-Za-z0-9._-]* | -*)
        [ "$1" = skip ] || die "'$name' is not a host: TOPO_VALIDATE_HOSTS and $cache/hosts name ssh aliases."
        continue ;;
    esac
    case "$dropped$hosts " in *" $name "*) ;; *) hosts="$hosts${hosts:+ }$name" ;; esac
  done
  set +f
}
read_hosts die
if [ "$hold" = no ] && [ "${#chosen[@]}" -gt 0 ] && [ -z "${carried-}" ] && [ -z "$hosts" ] && here_off; then
  die "no Mac is lent ($cache/hosts names none, or TOPO_VALIDATE_HOSTS is empty) and $kept_out, so nothing can run. Nothing is pushed or posted."
fi
ran_on=""   # `<suite>=<host>` lines, for a suite that ran on another Mac
# Every connection gives up on a Mac that stops answering within a minute, so one that fell
# asleep is found out and not waited on; and each is a connection of its own, since one
# carried by a shared master (ControlMaster) is the master's to give up on, which it does
# not.
ssh_options="-o BatchMode=yes -o ControlPath=none -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=4"
ssh_to() { ssh $ssh_options "$@"; }
# What a host is asked to do, as `bash -s -- <sha> <lane> <suite> <run>` there: under the
# lock of one of that Mac's slots (as many as its slots.count says, one or two, which
# validate-host.sh writes; each a checkout of its own) and the lock of the suite's name,
# the commit checked out in the slot's validation worktree, mac-suite.sh asked
# whether the Mac can run the suite, and then the suite, in the login session where there is a
# way into it and held awake, its display too, so that it does not lock for idleness under
# the suite. It exits 75 when the Mac is busy, 76 when it cannot run the
# suite, each before anything ran, and otherwise as the suite did. Its pid is in the run's
# host.pid from the moment it has the lock, and a TERM to that pid ends whatever it has
# started: nothing more if the suite is not yet running, and otherwise the suite, by the pid
# its mac-suite.pids leads with (the way into the session is root's, and takes no signal from
# here). The suite has no git configuration of that Mac's person: the tests commit in
# scratch repositories, and a laptop that signs its owner's commits would ask a key of them
# for each. TOPO_VALIDATE_SESSION_RUN in that Mac's environment names another way into the
# session, or none when it is empty.
on_host="$readers"'
sha="$1" lane="$2" suite="$3" run="$4"
cache="$HOME/Library/Caches/topo-validate"
results="$cache/logs/$run"
refuse() { echo "error: $1 on $(hostname -s)." >&2; exit 76; }
busy() { echo "busy: $1 on $(hostname -s)." >&2; exit 75; }
# Whether anything of a run is still going (going, left_in, in the readers sent ahead of this):
# every process of a suite here has the run'"'"'s results directory in its arguments, from the
# way into the session down to mac-suite.sh, and this script has the run'"'"'s name as the last of
# its own, which a child it has forked to start the suite still has until it is the suite. So a
# script killed as it starts its suite leaves a run that is going from the fork on, with no
# moment between. A hold run on this Mac (validate-and-push.sh --hold) is on its slot'"'"'s
# record as a suite run there is (slots/<n>/suite: a pid and when it began, written before its
# command starts), and holds the slot while that is a live process (record_live), its script
# killed or not.
# What the attempt leaves, whatever it ends in: the ref the commit was pushed to, and the
# slot'"'"'s record of its run while it is still this run'"'"'s. A SIGKILL leaves the record, which is
# what keeps a suite it left going in its checkout.
slot=""
done_here() {
  git --git-dir="$cache/repo.git" update-ref -d "refs/validate/$sha" 2>/dev/null
  [ -z "$slot" ] || [ "$(sed -n 1p "$cache/slots/$slot/run" 2>/dev/null)" != "$run" ] || rm -f "$cache/slots/$slot/run"
}
trap done_here EXIT
# One suite of a name at a time: by its lock, and by the record of one a killed run left going.
# The name and the slot are taken under the line'"'"'s lock, as a run here takes them.
exec 5>> "$cache/queue.lock"
lockf -s -t 60 5 || busy "the line here is being read"
exec 6>> "$cache/suite-$suite.lock"
lockf -s -t 0 6 || busy "another validation is running $suite"
slots="$(cat "$cache/slots.count" 2>/dev/null)"
case "$slots" in 1 | 2) ;; *) slots=1 ;; esac
slot=""
for n in $(seq "$slots"); do
  mkdir -p "$cache/slots/$n"
  ! { left_in "$cache/slots/$n" && [ "$(sed -n 2p "$cache/slots/$n/run")" = "$suite" ]; } || busy "$suite of an earlier validation is still running without its script"
done
for n in $(seq "$slots"); do
  exec 9>> "$cache/slots/$n/lock"
  if lockf -s -t 0 9 && ! left_in "$cache/slots/$n" && ! record_live "$cache/slots/$n/suite"; then slot="$n"; break; fi
  exec 9>&-
done
exec 5>&-
[ -n "$slot" ] || busy "every checkout ($slots) is held by another validation"
rm -rf "$results"
mkdir -p "$results" || refuse "could not make $results"
child="" follow=""
stop() {
  trap "" TERM INT HUP PIPE
  if [ -n "$child" ]; then
    for _ in $(seq 80); do
      [ ! -s "$results/mac-suite.pids" ] || break
      ps -p "$child" > /dev/null || break
      sleep 0.5
    done
    [ ! -s "$results/mac-suite.pids" ] || kill "$(head -n 1 "$results/mac-suite.pids")" 2>/dev/null
    wait "$child" 2>/dev/null
  fi
  # A suite in a topo-mic window is not this script'"'"'s child: its end is its window'"'"'s exit, or
  # the window gone, which is waited for (its trap stops the lane) before the slot'"'"'s record goes.
  if [ -s "$results/mic-window.pid" ]; then
    for _ in $(seq 180); do
      [ ! -s "$results/mic.status" ] && kill -0 "$(cat "$results/mic-window.pid")" 2>/dev/null || break
      sleep 0.5
    done
  fi
  [ -z "$follow" ] || { kill "$follow" 2>/dev/null; wait "$follow" 2>/dev/null; }
  exit 143
}
trap stop TERM INT HUP PIPE
echo $$ > "$results/host.pid"
# Slot 1'"'"'s checkout is $cache/checkout, slot n'"'"'s slots/n/checkout.
if [ "$slot" = 1 ]; then checkout="$cache/checkout"; else checkout="$cache/slots/$slot/checkout"; fi
printf "%s\n%s\n" "$run" "$suite" > "$cache/slots/$slot/run"
if [ ! -e "$checkout/.git" ]; then
  git --git-dir="$cache/repo.git" worktree prune 6>&- 9>&-
  git --git-dir="$cache/repo.git" worktree add --quiet --detach "$checkout" "$sha" 6>&- 9>&- || refuse "could not make a worktree at $checkout"
fi
git -C "$checkout" checkout --quiet --force --detach "$sha" 6>&- 9>&- && git -C "$checkout" clean --quiet -fd 6>&- 9>&- \
  || refuse "could not check $sha out in $checkout"
[ "$(git -C "$checkout" rev-parse HEAD)" = "$sha" ] || refuse "$checkout is not at $sha"
cd "$checkout" || refuse "could not enter $checkout"
# The check runs as the suite will: a login shell, as the session'"'"'s user where the Mac has a
# way into it, so the jq, node and python3 it finds are the ones the suite'"'"'s will.
session="${TOPO_VALIDATE_SESSION_RUN-/usr/local/libexec/gui-session-run}"
as_suite() { if [ -n "$session" ] && [ -x "$session" ]; then sudo -n "$session" "$@"; else "$@"; fi; }
# Its exit 3 is a Mac not prepared for the microphone part, which only its person mends (77 here).
code=0
as_suite /bin/bash -lc "cd \"$checkout\" && exec scripts/mac-suite.sh --check --cache \"$cache\" $suite" 6>&- 9>&- || code=$?
case "$code:$suite" in 0:*) ;; 3:topo_ui:mic) exit 77 ;; *) exit 76 ;; esac
ls -1t "$cache/logs" 2>/dev/null | tail -n +6 | while IFS= read -r old; do going "$old" || rm -rf "${cache:?}/logs/$old"; done
command="cd \"$checkout\" && exec env GIT_CONFIG_GLOBAL=/dev/null scripts/mac-suite.sh --lane $lane --results \"$results\" --cache \"$cache\" $suite"
# The microphone part hears only from a process the Mac holds the microphone grant for, which
# no way in over ssh is: it runs in a window of the tmux session topo-mic, which the Mac'"'"'s
# person started from Terminal in the desktop session and --check found holding it. The window
# writes its pid, the suite'"'"'s output and its exit, which are waited for here, the output sent on
# up the connection as it comes, with a line of this script'"'"'s own every MIC_BEAT seconds: a
# connection gone is a write that fails, whether the suite is saying anything or not, and the
# suite is ended then (stop), as one this script started would end with its pipe. The pid gone with no exit is
# a suite that ended without one. new-window starts no server.
if [ "$suite" = topo_ui:mic ]; then
  window="$results/mic-window.sh"
  { echo "echo \$\$ > \"$results/mic-window.pid\""
    echo "/usr/bin/caffeinate -di /bin/bash -lc $(printf %q "$command") > \"$results/mic.out\" 2>&1"
    echo "echo \$? > \"$results/mic.status\""; } > "$window"
  : > "$results/mic.out"
  PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" tmux new-window -d -t "=topo-mic:" -n "validate-$run" "/bin/bash \"$window\"" 6>&- 9>&- \
    || refuse "could not open a window in the tmux session topo-mic"
  tail -n +1 -f "$results/mic.out" 6>&- 9>&- &
  follow=$!
  (
    for _ in $(seq 240); do [ ! -s "$results/mic-window.pid" ] || break; sleep 0.5; done
    [ -s "$results/mic-window.pid" ] || { echo "error: the window in topo-mic never began." >&2; exit 1; }
    beat=$SECONDS
    while [ ! -s "$results/mic.status" ]; do
      kill -0 "$follow" 2>/dev/null || exit 141
      if [ $((SECONDS - beat)) -ge "${MIC_BEAT:-30}" ]; then
        beat=$SECONDS
        echo "topo_ui:mic: still running in topo-mic" 2>/dev/null || exit 141
      fi
      kill -0 "$(cat "$results/mic-window.pid")" 2>/dev/null || [ -s "$results/mic.status" ] \
        || { echo "error: the window in topo-mic ended with no exit from the suite." >&2; exit 1; }
      sleep 1
    done
    exit "$(cat "$results/mic.status")"
  ) 6>&- 9>&- &
  child=$!
  status=0
  wait "$child" || status=$?
  # The rest of the output, then the follower ended; a connection lost meanwhile ends the suite.
  sleep 1
  kill "$follow" 2>/dev/null; wait "$follow" 2>/dev/null
  [ "$status" != 141 ] || stop
  exit "$status"
fi
if [ -n "$session" ] && [ -x "$session" ]; then
  sudo -n "$session" /usr/bin/caffeinate -di /bin/bash -lc "$command" 6>&- 9>&- &
else
  /usr/bin/caffeinate -di /bin/bash -lc "$command" 6>&- 9>&- &
fi
child=$!
status=0
wait "$child" || status=$?
exit "$status"
'

# The reasons a Mac's --check last gave, kept by host for this run, so a refusal said once is not
# said again at every ask; and when a Mac that refused twice is next asked ($refused_until,
# `host=seconds` words, the newest last).
# They are kept in the run's own log directory, beside what the Mac said in mac-suite.log.
refusal_of() { cat "$logs/refusal-$1" 2>/dev/null || true; }
refusal_set() { printf '%s' "$2" > "$logs/refusal-$1"; }
refused_until=""
asked_after() {
  local word at=""
  for word in $refused_until; do [ "${word%=*}" != "$1" ] || at="${word##*=}"; done
  [ -n "$at" ] && [ "$SECONDS" -lt "$at" ]
}

# run_on <host> <suite> — the suite on that Mac, its result gathered like one run here. It
# returns 0 with a result, 1 when the Mac is busy or refused it once, 3 when it refused it
# again, and 2 when it cannot be used: not reached, or lost partway. Only a suite that ran to a result there has one: a Mac
# that fell asleep is not a red suite, and the suite is still to run.
run_on() {
  local at="$1" suite="$2" run="$short-$$-${2/:/-}" status=0 began said logged
  local there="Library/Caches/topo-validate"
  ssh_to "$at" "mkdir -p $there/logs && { [ -d $there/repo.git ] || git init --quiet --bare $there/repo.git; }" \
    || { echo "$at: not reached; it runs nothing of this validation."; return 2; }
  GIT_SSH_COMMAND="ssh $ssh_options" git push --quiet "$at:$there/repo.git" "+$sha:refs/validate/$sha" \
    || { echo "$at: would not take $short; it runs nothing of this validation."; return 2; }
  echo "$suite: began $(date '+%H:%M') on $at"
  suite_started=$SECONDS
  # Ended there by the pid the host's script left in host.pid, waited for a few seconds in
  # case the signal came before it; then this end of the connection, a minute later at most,
  # so a Mac that no longer answers does not hold the signal up.
  suite_pid=""
  trap 'ssh_to "$at" "for _ in 1 2 3 4 5 6 7 8 9 10; do [ ! -s $there/logs/$run/host.pid ] || break; sleep 0.5; done; kill \$(cat $there/logs/$run/host.pid)" 2>/dev/null || true
        if [ -n "$suite_pid" ]; then
          for _ in $(seq 60); do kill -0 "$suite_pid" 2>/dev/null || break; sleep 1; done
          kill "$suite_pid" 2>/dev/null || true; wait "$suite_pid" 2>/dev/null || true
        fi
        exit 143' TERM INT HUP
  logged=0; [ ! -e "$logs/mac-suite.log" ] || logged="$(wc -l < "$logs/mac-suite.log")"
  ssh_to "$at" bash -s -- "$sha" "$lane" "$suite" "$run" <<<"$on_host" >> "$logs/mac-suite.log" 2>&1 6>&- 7>&- &
  suite_pid=$!
  wait "$suite_pid" || status=$?
  trap 'exit 143' TERM INT HUP
  case "$status" in
    75) echo "$suite: $at is busy with another validation."; return 1 ;;
    77)
      # Not prepared for the microphone part, which its person mends: not asked it again in this run.
      echo "$suite: $at is not prepared for it, and is not asked it again in this run:"
      tail -n "+$((logged + 1))" "$logs/mac-suite.log" | sed -n '/^error: /p' | tail -n 12
      return 4 ;;
    76)
      # What --check refuses is often a moment's (a lid shut, a screen locked, a simulator
      # still being made): the Mac is asked again HOST_RETRY seconds on. One that refuses
      # again lacks something a person has to give it (disk, a runtime), so it is asked every
      # HOST_REFUSED_RETRY seconds for the rest of the run, and its reasons are said again only
      # when they change. The suites run here meanwhile.
      local why
      why="$(tail -n "+$((logged + 1))" "$logs/mac-suite.log" | sed -n '/^error: /p' | tail -n 12)"
      case " $refused_once " in
        *" $at "*)
          # Said at the second refusal, and after only as the reasons change; the reasons
          # themselves only where they are not the ones said last.
          local first=yes
          case " $refused_until " in *" $at="*) first=no ;; esac
          refused_until="$refused_until $at=$((SECONDS + HOST_REFUSED_RETRY))"
          if [ "$why" != "$(refusal_of "$at")" ]; then
            echo "$suite: $at cannot run it again, and is asked again every $HOST_REFUSED_RETRY s:"
            echo "$why"
          elif [ "$first" = yes ]; then
            echo "$suite: $at cannot run it again, for the same reasons, and is asked again every $HOST_REFUSED_RETRY s."
          fi
          refusal_set "$at" "$why"
          return 3 ;;
      esac
      refused_once="$refused_once $at"
      refusal_set "$at" "$why"
      echo "$suite: $at cannot run it now, and is asked once more in $HOST_RETRY s:"
      echo "$why"; return 1 ;;
  esac
  mkdir -p "$logs/$at"
  if ! rsync -a --exclude '*.xcresult' -e "ssh $ssh_options" "$at:$there/logs/$run/" "$logs/$at/" 2>/dev/null; then
    echo "$suite: $at ran it and its results could not be copied back; it runs nothing more of this validation."
    return 2
  fi
  # Its own line, from this run's directory there, and a connection that ended as the suite
  # did: a pass the connection did not outlive is no result, and the suite is still to run.
  said="$(grep "^$suite=\(success\|failure\)$" "$logs/$at/suites.txt" 2>/dev/null || true)"
  if [ -z "$said" ] || { [ "$status" != 0 ] && ! grep -q '=failure$' <<<"$said"; }; then
    echo "$suite: $at ended it with no result (ssh exited $status); it runs nothing more of this validation."
    return 2
  fi
  results="$results$said"$'\n'
  took="$took$suite=$(((SECONDS - suite_started) / 60))"$'\n'
  ran_on="$ran_on$suite=$at"$'\n'
  echo "$suite: $(grep -q '=failure$' <<<"$said" && echo failure || echo success) in $(((SECONDS - suite_started) / 60)) min on $at"
}

# The line for a slot: a ticket a run, in $cache/queue, named for the microsecond the run
# began ($arrived) and its pid, of one width each, so the names' order under LC_ALL=C is the
# order the runs began in for every reader, but that a prototype's (`launch`, alone or with topo_unit) comes first. It holds the pid, when that began and who it is,
# and a validation's has a fourth line: the names of the suites it still has to run here
# ($wants). A run's ticket has one name for the run's life, and the file is there only while
# the run is waiting to run a suite here, for a slot or for a suite's name: it is out while a
# suite of the run is running, here or on another Mac, and while it asks another Mac, and back
# under its own name when the run next waits here.
queue="$cache/queue"
ticket=""
wants=""   # the suites' names this run waits to run here, its ticket's fourth line
mine=""    # the name whose lock this run holds as it asks for a slot
# A run's record in a directory of them, as a ticket is: named for when the run began and its
# pid, holding the pid, when it began and who it is, then what else is given, one a line. Written
# whole or not at all: under a name no reader takes for a record, then its own; a record that
# already says so is left. False when it could not be written.
record_in() {  # record_in <file> [<line>...]
  local body dir="${1%/*}"
  body="$(printf '%s\n%s\n%s' "$$" "$(began_of $$)" "$branch $short")"
  [ $# -lt 2 ] || body="$(printf '%s\n' "$body" "${@:2}")"
  [ "$(cat "$1" 2>/dev/null)" != "$body" ] || return 0
  mkdir -p "$dir" && printf '%s\n' "$body" > "$dir/.new.$$" && mv -f "$dir/.new.$$" "$1"
}
record_name() { printf '%016d-%07d' "$arrived" "$$"; }
ticket_in() {
  [ -n "$ticket" ] || ticket="$queue/$(record_name)"
  # shellcheck disable=SC2086 # the names are one line
  record_in "$ticket" ${wants:+"$wants"} || die "could not take a place in $queue."
}
ticket_out() { [ -z "$ticket" ] || rm -f "$ticket"; }
# A run kept out of this Mac waits for a lent one and for nothing here, so it is not in the line:
# its mark is in $cache/waiting, a pid, when it began and who it is, as a ticket's first three
# lines, there while it waits and gone while it asks a Mac. No run reads it, so it holds up
# nobody here, whatever copy of this script that run is; the janitor reads it as a run waiting.
# The line's directory is made too, which the wait reads.
away=""
away_in() {
  [ -n "$away" ] || away="$cache/waiting/$(record_name)"
  mkdir -p "$queue" && record_in "$away" || die "could not mark this run as waiting in $cache/waiting."
}
away_out() { [ -z "$away" ] || rm -f "$away"; }
# Whether a suite's name is free here for a run that waits for it: its lock not held, the one
# this run holds itself counted free, and no suite of the name on record in a slot. The lock is
# asked without waiting and let go at once, under the line's lock (queue_in) like every take of
# a suite's lock, so no run reading the line finds it held for that instant.
name_free() {  # name_free <name> <the names of the suites left going without their script>
  [ "$1" != "$mine" ] || return 0
  case " $2 " in *" $1 "*) return 1 ;; esac
  perl -MFcntl=:flock -e 'open(my $lock, ">>", shift) or exit 1; exit(flock($lock, LOCK_EX | LOCK_NB) ? 0 : 1)' "$cache/suite-$1.lock" 6>&- 7>&-
}
# first_free <the names of the suites left going without their script> <name>... — the first of
# the names that is free here, as name_free judges each, printed; false when none is. It is asked
# under the line's lock (queue_in), which every run takes to take a name, so between two of the
# asks a name can be let go and never taken: a ticket whose names are never all held at once
# never reads as wanting none. FAKE_PROBE_HOLD is the test's: a name found held waits there,
# while that file stands, for the test to move the names.
first_free() {
  local left="$1"; shift
  perl -MFcntl=:flock -e '
    my ($dir, $mine, $left) = splice(@ARGV, 0, 3);
    my %left = map { $_ => 1 } split " ", $left;
    for my $n (@ARGV) {
      if ($n eq $mine) { print "$n\n"; exit 0 }
      next if $left{$n};
      open(my $lock, ">>", "$dir/suite-$n.lock") or next;
      if (flock($lock, LOCK_EX | LOCK_NB)) { print "$n\n"; exit 0 }
      my $hold = $ENV{FAKE_PROBE_HOLD};
      if (defined $hold && -e $hold) {
        open(my $r, ">", "$hold.reached"); close $r;
        select(undef, undef, undef, 0.1) while -e $hold;
      }
    }
    exit 1' "$cache" "$mine" "$left" "$@" 6>&- 7>&-
}
# Who is ahead of this run, one a line: every live ticket before its own, or every live one
# when it has none in, that waits for something this run could be given in its place. A
# ticket with no fourth line (a hold)
# waits for a slot alone and always counts; one with names counts only while one of them is
# free here, since a run that cannot have any of its suites' names takes no slot. A ticket is
# live while its pid is running and began when the ticket says; one that is not, or that does
# not read as three lines, is dead and is removed here; a `ps` that answers nothing for a pid
# that is still running (a loaded Mac) is no answer, and the ticket is read as live. A live run whose
# ticket was taken for dead puts it back at its next look.
ahead() {
  local name pid began who names n dir found now left=""
  [ -d "$queue" ] || return 0
  for dir in "$cache"/slots/*/; do
    if found="$(orphan_in "$dir")"; then found="${found#* }"; left="$left ${found%%:*}"; fi
  done
  env LC_ALL=C ls -1 "$queue" | env LC_ALL=C sort | while IFS= read -r name; do
    [[ "$name" =~ ^[0-9]{16}-[0-9]{7}$ ]] || continue
    [ "$queue/$name" != "$ticket" ] || break
    pid="$(sed -n 1p "$queue/$name" 2>/dev/null)" began="$(sed -n 2p "$queue/$name" 2>/dev/null)" who="$(sed -n 3p "$queue/$name" 2>/dev/null)"
    names="$(sed -n 4p "$queue/$name" 2>/dev/null)"
    now=""
    [ -z "$pid" ] || now="$(began_of "$pid")"
    if [ -n "$pid" ] && [ -n "$began" ] && [ -n "$who" ] \
       && { [ "$now" = "$began" ] || { [ -z "$now" ] && kill -0 "$pid" 2>/dev/null; }; }; then
      if [ -z "$names" ]; then echo "$who, pid $pid"; continue; fi
      # shellcheck disable=SC2086 # the names are words
      if n="$(first_free "$left" $names)"; then echo "$who, pid $pid, for $n"; fi
    else
      rm -f "$queue/$name"
    fi
  done
}

# A slot, if one is free and nobody is ahead in the line: the line is read first, always, and
# only the run at its head, or one that finds it empty, asks for a slot's lock, without
# waiting and again every LOCK_POLL, still holding the line's lock it read the line under
# (queue_in). A run that arrived within one look of another can still take a slot out of turn;
# otherwise the order is the tickets': arrival's, a prototype's run first. The slot's lock is on descriptor 7
# until the suite it is taken for has ended (release_slot), dropped by the kernel when this
# script dies. One with an orphan in its checkout is not taken.
slot=""
slot_held=""
# The line's lock, on descriptor 5: held from reading the line to taking a name and a slot, so
# the line is read and acted on as one step and no run takes a name while another reads it.
# Released before any wait and before a suite runs. One that stays held past QUEUE_WAIT is no
# answer: the run says the line is busy and looks again at its next look.
queue_in() {
  exec 5>> "$cache/queue.lock"
  lockf -s -t "$QUEUE_WAIT" 5 && return 0
  exec 5>&-
  slot_held="the line, being read by another run"
  return 1
}
queue_out() { exec 5>&-; }
# Whether this run is first in the line, which it reads holding no suite's lock: a lock it held would
# read as busy to a run behind it reading this run's ticket, which then passes it. Not first, it
# is in the line and $slot_held says who is ahead.
line_clear() {
  local before
  [ -z "$ticket" ] || ticket_in
  before="$(ahead)"
  [ -n "$before" ] || return 0
  ticket_in
  slot_held="$(grep -c . <<<"$before") ahead in the line, the first $(sed -n 1p <<<"$before")"
  return 1
}
# A validation's suite another Mac sent here, on a lent Mac, still running though the script
# that took the slot for it (on_host, in validate-and-push.sh there) was killed: its slot's
# record of the run (slots/<n>/run) read as on_host reads it. Prints the run's name.
sent_left_in() { left_in "$1" && sed -n 1p "$1/run"; }  # sent_left_in <slot directory>
take_slot() {  # take_slot [--line-read: line_clear has said this run is first]
  local n orphan held="" orphans=""
  [ "${1-}" = --line-read ] || line_clear || return 0
  for n in $(seq "$SLOTS"); do
    mkdir -p "$cache/slots/$n"
    exec 7>> "$cache/slots/$n/lock"
    if ! lockf -s -t 0 7; then
      held="$held; slot $n: $(cat "$cache/slots/$n/holder" 2>/dev/null || echo unknown)"
    elif orphan="$(orphan_in "$cache/slots/$n")"; then
      orphans="$orphans; slot $n: ${orphan#* } of an earlier validation is still running without its script, pid ${orphan%% *}, end it with \`kill ${orphan%% *}\`"
    elif orphan="$(sent_left_in "$cache/slots/$n")"; then
      orphans="$orphans; slot $n: a suite another Mac sent here (run $orphan) is still running without its script; its processes name $cache/logs/$orphan"
    else
      slot="$n"
      break
    fi
    exec 7>&-
  done
  if [ -z "$slot" ]; then
    [ -n "$held" ] || die "no checkout is free${orphans#;}. That stops its lane and deletes its simulators; then run again."
    slot_held="$held$orphans"
    slot_held="${slot_held#; }"
    ticket_in
    return 0
  fi
  ticket_out
  slot_dir="$cache/slots/$slot"
  echo "$branch $short, pid $$, since $(date '+%H:%M')" > "$slot_dir/holder"
}
# A slot is let go as its suite ends: its holder first, while the lock is still this run's, so
# another run's is never the one removed.
release_slot() {
  rm -f "$slot_dir/holder"
  exec 7>&-
  slot=""
}

# The slot's checkout at the commit, once the slot is this run's.
checkout_slot() {
  checkout="$slot_dir/checkout"
  if [ ! -e "$checkout/.git" ]; then
    git worktree prune 6>&- 7>&-
    git worktree add --quiet --detach "$checkout" "$sha" 6>&- 7>&- || die "could not make the validation worktree at $checkout."
  fi
  [ "$(git -C "$checkout" rev-parse --git-common-dir)" -ef "$(git rev-parse --git-common-dir)" ] \
    || die "$checkout is a worktree of another repository."
  # Tracked files as the commit has them, and nothing untracked but what .gitignore names:
  # build/, DerivedData and the guest's framework are the warm cache.
  git -C "$checkout" checkout --quiet --force --detach "$sha" 6>&- 7>&- || die "could not check $short out in $checkout."
  git -C "$checkout" clean --quiet -fd 6>&- 7>&-
  [ "$(git -C "$checkout" rev-parse HEAD)" = "$sha" ] || die "$checkout is not at $short."
  echo "Slot $slot: $short in $checkout"
  say_at="$waited"
}

# What a keeper starts, as the process it then waits for. A suite has none of this script's
# output; a command held for by hand has all of it, on the descriptors the hold kept for it.
start_suite() { cd "$checkout" && exec scripts/mac-suite.sh --lane "$lane" --results "$logs" --cache "$cache" "$1" >> "$logs/mac-suite.log" 2>&1; }
# The held command leads a process group of its own, whose id is the pid on the record, so
# its limit can end what it started as well as itself. Perl's list `exec` runs no shell.
start_held() {
  exec perl -e 'setpgrp(0, 0); exec { $ARGV[0] } @ARGV; print STDERR "$ARGV[0]: $!\n"; exit 127' \
    "${hold_command[@]}" >&3 2>&4 3>&- 4>&-
}

# keep <starter> <name> [<line>] — what the starter starts, in this run's slot under a keeper,
# its exit status in $kept. A line given is the record's fourth.
kept=0
# The slot's record names the process standing for what runs in the slot (slots/<n>/suite: a
# pid, when it began, the name, a hold's limit). It is written by whoever holds the slot's
# lock, or by the keeper over a record that names the keeper, and it is taken away under the
# slot's lock, while it names nothing running or names the remover's own: so a keeper left
# behind by a script killed outright never takes away the record of a run that took the slot
# after, and the end of a keeper killed outright never takes away the record of the command it
# left running.
record_is() {  # record_is <pid> <began>: whether the slot's record names that process
  local pid="" began=""
  { IFS= read -r pid; IFS= read -r began; } 2>/dev/null < "$slot_dir/suite" || true
  [ -n "$1" ] && [ "$pid" = "$1" ] && [ "$began" = "$2" ]
}
write_record() {  # write_record <pid> <began> <name> [<line>]: whole, or not at all
  printf '%s\n' "$@" > "$slot_dir/suite.new.$1" && mv -f "$slot_dir/suite.new.$1" "$slot_dir/suite"
}
# The record taken away by this script, which holds the slot's lock, unless it names a process
# still running: one a keeper killed outright left going.
drop_record() { orphan_in "$slot_dir" > /dev/null || rm -f "$slot_dir/suite"; }
# A start ps did not answer at once is asked again: ps can answer nothing for a live pid on a
# loaded Mac.
began_now() {  # began_now <pid>
  local n=0 began=""
  while [ "$n" -lt 20 ]; do
    began="$(began_of "$1")"
    [ -z "$began" ] || break
    kill -0 "$1" 2>/dev/null || break
    perl -e 'select(undef,undef,undef,0.05)'; n=$((n + 1))
  done
  printf '%s' "$began"
}
keep() {
  local starter="$1" name="$2" more="${3-}" keeper_began="" gate
  kept=0
  # It is started by a keeper, which is what this script waits for and signals, and which
  # outlives this script. The suite has no descriptor at all: nothing it leaves running holds
  # a lock. This script tells the keeper who it is, the pid and start the record will carry,
  # over a pipe only this script writes, then, holding the slot's lock, puts the keeper on the
  # slot's record; the keeper starts nothing until the record names it. So no moment passes,
  # from the lock to what the record names, with neither standing; a script killed before it
  # wrote the record leaves a keeper that starts nothing, and one killed after leaves the
  # record standing for the keeper, which starts the suite under it. The keeper then names the
  # suite in its place, and when the suite ends takes away a record of its own, under the
  # slot's lock and only once this script, which takes it away itself, has gone; a signal to
  # it ends the suite first. It has none of this script's output either, so whoever reads that
  # is not kept reading by a suite whose script is gone.
  # The trap before the keeper it ends, so no signal finds one started and nothing to end
  # it. `|| true`: under `set -e` the wait's own status, the signal's, would end the trap there.
  # A hold ends its command at a signal as at its limit (end_held), since a command that ignores
  # SIGTERM would keep its keeper, and so this script, waiting for ever.
  suite_pid=""
  trap 'exec 8>&- 9<&-; [ "$hold" = no ] || end_held 143; [ -z "$suite_pid" ] || kill "$suite_pid" 2>/dev/null || true; [ -z "$suite_pid" ] || wait "$suite_pid" 2>/dev/null || true; drop_record; exit 143' TERM INT HUP
  gate="$slot_dir/gate.$$"
  rm -f "$gate"
  mkfifo "$gate"
  exec 8<> "$gate" 9< "$gate"
  rm -f "$gate"
  (
    exec 8>&-
    child="" child_began="" child_status=0 me="" me_began=""
    mine() { record_is "$me" "$me_began" || { [ -n "$child_began" ] && record_is "$child" "$child_began"; }; }
    # Its own record taken away, under the slot's lock, once the script has gone; a lock held by
    # another is a run that has the slot, whose record this is not to touch.
    let_go() {
      ! kill -0 $$ 2>/dev/null || return 0
      lockf -k -s -t 0 "$slot_dir/lock" /bin/bash -c '{ IFS= read -r p; IFS= read -r b; } 2>/dev/null < "$1/suite" || exit 0
        if { [ -n "$2" ] && [ "$p" = "$2" ] && [ "$b" = "$3" ]; } || { [ -n "$4" ] && [ -n "$5" ] && [ "$p" = "$4" ] && [ "$b" = "$5" ]; }; then rm -f "$1/suite"; fi' \
        _ "$slot_dir" "$me" "$me_began" "$child" "$child_began" 2>/dev/null || true
    }
    trap '[ -z "$child" ] || kill "$child" 2>/dev/null || true; [ -z "$child" ] || wait "$child" 2>/dev/null || true; let_go; exit 143' TERM INT HUP
    # FAKE_KEEP_PAUSE is the test's: the keeper waits there, before it reads who it is, while that file stands.
    if [ -n "${FAKE_KEEP_PAUSE-}" ]; then
      : > "$FAKE_KEEP_PAUSE.reached"
      while [ -e "$FAKE_KEEP_PAUSE" ]; do perl -e 'select(undef,undef,undef,0.1)'; done
    fi
    # Who it is, from the script: nothing there is a script that put no keeper on the record.
    { IFS= read -r me && IFS= read -r me_began; } <&9 || exit 143
    exec 9<&-
    [ -n "$me" ] && [ -n "$me_began" ] || exit 143
    # The record naming it, or this script gone: read again once it is gone, since it may
    # have written the record just before.
    until mine; do
      if ! kill -0 $$ 2>/dev/null; then mine && break; exit 143; fi
      perl -e 'select(undef,undef,undef,0.05)'
    done
    ("$starter" "$name") &
    child=$!
    # A hold's command leads its own process group, whose id is the pid it was started with:
    # kept for the hold's limit and signals beside the record, which a command or a run can
    # take away (slots/<n>/group.<script's pid>), at once and again with its start once read.
    if [ "$name" = hold ]; then printf '%s\n' "$child" > "$slot_dir/group.$$.new" && mv -f "$slot_dir/group.$$.new" "$slot_dir/group.$$" || true; fi
    # Then the command itself, whose pid the limit and the janitor act on. One whose start
    # cannot be read is still the keeper's to stand for.
    began="$(began_now "$child")"
    if [ "$name" = hold ] && [ -n "$began" ]; then printf '%s\n%s\n' "$child" "$began" > "$slot_dir/group.$$.new" && mv -f "$slot_dir/group.$$.new" "$slot_dir/group.$$" || true; fi
    if [ -n "$began" ] && record_is "$me" "$me_began"; then write_record "$child" "$began" "$name" ${more:+"$more"}; child_began="$began"; fi
    wait "$child" || child_status=$?
    let_go
    exit "$child_status"
  ) > /dev/null 2>&1 6>&- 7>&- &
  suite_pid=$!
  exec 9<&-
  keeper_began="$(began_now "$suite_pid")"
  # FAKE_RECORD_PAUSE is the test's: this script waits there, before it writes the record, while that file stands.
  if [ -n "${FAKE_RECORD_PAUSE-}" ]; then
    : > "$FAKE_RECORD_PAUSE.reached"
    while [ -e "$FAKE_RECORD_PAUSE" ]; do perl -e 'select(undef,undef,undef,0.1)'; done
  fi
  if [ -z "$keeper_began" ] || ! printf '%s\n%s\n' "$suite_pid" "$keeper_began" >&8 || ! write_record "$suite_pid" "$keeper_began" "$name" ${more:+"$more"}; then
    echo "error: could not put the keeper of $name on slot $slot's record (pid $suite_pid${keeper_began:+, began $keeper_began}); nothing was started." >&2
    exec 8>&-
    kill "$suite_pid" 2>/dev/null || true
    wait "$suite_pid" 2>/dev/null || true
    trap 'exit 143' TERM INT HUP
    drop_record
    kept=70
    return 0
  fi
  exec 8>&-
  wait "$suite_pid" || kept=$?
  trap 'exit 143' TERM INT HUP
  drop_record
}

# run_here <suite> <name> — the suite in this run's checkout, the lock of its name already on
# descriptor 6: a part of topo_ui holds topo_ui's.
run_here() {
  local suite="$1" suite_status=0 said
  echo "$branch $short, pid $$, slot $slot, since $(date '+%H:%M')" > "$cache/suite-$2.holder"
  echo "$suite: began $(date '+%H:%M')"
  suite_started=$SECONDS
  keep start_suite "$suite"
  suite_status="$kept"
  # Its name's lock is still this run's, so the holder removed is this run's own.
  rm -f "$cache/suite-$2.holder"
  # mac-suite.sh starts its suites.txt afresh each call. The suite has a line, or it failed:
  # a call that died early wrote none.
  said="$(grep "^$suite=" "$logs/suites.txt" 2>/dev/null || true)"
  grep -q "^$suite=\(success\|failure\)$" <<<"$said" || said="$suite=failure"
  [ "$suite_status" = 0 ] || grep -q '=failure$' <<<"$said" || die "scripts/mac-suite.sh exited $suite_status with $suite not red; see $logs/mac-suite.log."
  results="$results$said"$'\n'
  took="$took$suite=$(((SECONDS - suite_started) / 60))"$'\n'
  echo "$suite: $(grep -q '=failure$' <<<"$said" && echo failure || echo success) in $(((SECONDS - suite_started) / 60)) min"
}

# By hand: the command with a slot held, taken in the line as a validation takes one, and
# nothing else. It is kept as a suite is, so nothing it leaves running holds the slot, and
# one a SIGKILL of this script left running is on the slot's record for the next run to find.
if [ "$hold" = yes ]; then
  ! here_off || die "$kept_out, so a hold runs nothing here. Run it from a worktree on a lent Mac, where it takes that Mac's slot."
  mkdir -p "$cache/slots"
  # The slot's holder goes as the hold ends, however it ends, while its lock is still this
  # run's: the lock itself is the kernel's to drop at exit, and a holder left behind would name a
  # finished hold to every run that waits. The limit's timer, the command's group and the
  # hold's simulator go with it, the simulator once the command has ended; no signal cuts that short.
  timer="" hold_made="" hold_udid=""
  # The functions it calls are defined first, so a signal at any moment after this finds them.
  sim() { bounded "$HOLD_SIM_BOUND" xcrun simctl "$@"; }
  hold_devices() {  # the udids of the devices named for this hold; fails on a listing it could not read
    local listing
    listing="$(sim list devices --json 2>/dev/null)" || return 1
    jq -r --arg n "topo-validate-hold-$$" '.devices | .[] | .[] | select(.name == $n) | .udid' <<< "$listing" 2>/dev/null
  }
  # Its own udid is deleted whatever the listing says, and every other device of its name the
  # listing shows; a listing that still shows one, or cannot be read, is said.
  hold_simulator_gone() {
    local u left
    [ -n "$hold_made" ] || return 0
    left="$(hold_devices)" || left=""
    for u in $(printf '%s\n' "$hold_udid" $left | sort -u); do sim shutdown "$u"; sim delete "$u"; done > /dev/null 2>&1 || true
    if ! left="$(hold_devices)"; then
      echo "error: could not read whether the hold's simulator${hold_udid:+ $hold_udid} is gone from $(hostname -s); mac-suite.sh's sweep deletes it once this script has gone." >&2
    elif [ -n "$left" ]; then
      echo "error: the hold's simulator $(echo $left) is still on $(hostname -s); mac-suite.sh's sweep deletes it once this script has gone." >&2
    fi
  }
  # The limit, by a timer that signals this script, and only while it is still the process
  # that began then: a timer a SIGKILL left behind finds another and signals nothing. At the
  # limit, and at a signal to this script, the command's process group is sent SIGTERM, and its
  # keeper too. A group not ended HOLD_KILL_AFTER seconds on (a command that ignores SIGTERM, or
  # what it started) is sent SIGKILL, then the keeper. The group is the one the keeper started
  # the command in (slots/<n>/group.<pid>), or the record's pid while that names a live process,
  # and is the command's unless ps reads that pid's start as other than the one kept: a pid is
  # not given to another process while a group of its id has a member.
  within() {  # within <seconds> <command…>: whether the command is true by then
    local n=0 t="$1"
    shift
    until "$@"; do
      [ "$n" -lt "$((t * 5))" ] || return 1
      sleep 0.2; n=$((n + 1))
    done
  }
  held_ended() {
    ! kill -0 "$suite_pid" 2>/dev/null && { [ -z "$group" ] || ! kill -0 -- "-$group" 2>/dev/null; }
  }
  group_known() { [ -s "$slot_dir/group.$$" ] || ! kill -0 "$suite_pid" 2>/dev/null; }
  turned() { [ -n "$began" ] && [ -n "$1" ] && [ "$1" != "$began" ]; }  # turned <start read now>
  end_held() {  # end_held <status> [<message>]: the command's group and its keeper ended, then exit
    local pid="" began="" group=""
    trap '' TERM INT HUP USR1
    # A keeper that has started the command writes its group at once; one between its fork and
    # that write is given the moment, so no command is started that nothing then ends.
    [ -z "$suite_pid" ] || within "$HOLD_KILL_AFTER" group_known || true
    { IFS= read -r pid; IFS= read -r began; } 2>/dev/null < "$slot_dir/group.$$" || true
    if [ -z "$pid" ]; then
      { IFS= read -r pid; IFS= read -r began; } 2>/dev/null < "$slot_dir/suite" || true
      [ -n "$pid" ] && [ -n "$began" ] && [ "$(began_of "$pid")" = "$began" ] || pid=""
    fi
    [ -z "$pid" ] || turned "$(began_of "$pid")" || group="$pid"
    [ -z "${2-}" ] || echo "$2" >&2
    if [ -n "$suite_pid" ]; then
      [ -z "$group" ] || kill -TERM -- "-$group" 2>/dev/null || true
      kill "$suite_pid" 2>/dev/null || true
      if ! within "$HOLD_KILL_AFTER" held_ended; then
        echo "error: its process group did not end at SIGTERM in ${HOLD_KILL_AFTER}s; it is killed." >&2
        if [ -n "$group" ]; then
          if turned "$(began_of "$group")"; then
            echo "error: pid $group is another process's by now; nothing of it is killed." >&2
            group=""
          else
            kill -KILL -- "-$group" 2>/dev/null || true
          fi
        fi
        within "$HOLD_KILL_AFTER" held_ended || kill -KILL "$suite_pid" 2>/dev/null || true
      fi
      wait "$suite_pid" 2>/dev/null || true
    fi
    drop_record
    exit "$1"
  }
  over_limit() { end_held 124 "error: the hold ran past its limit of $hold_limit; its command is ended."; }
  trap 'trap "" TERM INT HUP; [ -z "${ticket-}" ] || rm -f "$ticket"; [ -z "$timer" ] || kill "$timer" 2>/dev/null || true; [ -z "$slot" ] || { rm -f "$slot_dir/group.$$"; release_slot; hold_simulator_gone; }' EXIT
  trap 'exit 143' TERM INT HUP
  while [ -z "$slot" ]; do
    ! here_off || die "$kept_out, so a hold runs nothing here. Run it from a worktree on a lent Mac, where it takes that Mac's slot."
    if queue_in; then
      take_slot; queue_out
      # The slot this took is let go by the exit as it ends, should the Mac be kept out since.
      [ -z "$slot" ] || ! here_off || die "$kept_out, so a hold runs nothing here. Run it from a worktree on a lent Mac, where it takes that Mac's slot."
      [ -n "$slot" ] || waiting "a checkout" "$slot_held"
    else
      waiting "a checkout" "$slot_held" "$QUEUE_WAIT"
    fi
  done
  echo "Slot $slot is held for: ${hold_command[*]}, $hold_limit at most" >&2
  # A group kept by a hold whose script was killed outright names nothing this hold ends.
  rm -f "$slot_dir"/group.*
  # The command's simulator: an iPhone of the pinned runtime, named for this script's pid
  # (topo-validate-hold-<pid>, which mac-suite.sh's sweep deletes once that pid is gone), its
  # udid in TOPO_HOLD_UDID. Found by its name once made, never read off simctl's output. Each
  # simctl call is bounded, since the limit's timer and the janitor's view of the slot begin
  # with the command.
  type="$(sim list devices available --json 2>/dev/null | jq -r --arg rt "$HOLD_RUNTIME" '
    [.devices[$rt] // [] | .[] | select(.name | startswith("iPhone"))]
    | sort_by(.name) | .[0] | if . then .deviceTypeIdentifier else empty end' 2>/dev/null)" || type=""
  [ -n "$type" ] || { echo "error: no iPhone simulator of $HOLD_RUNTIME on $(hostname -s) to make the hold's simulator from; nothing was started." >&2; exit 70; }
  hold_made=yes
  sim create "topo-validate-hold-$$" "$type" "$HOLD_RUNTIME" > /dev/null 2>&1 \
    || { echo "error: could not make the hold's simulator ($type, $HOLD_RUNTIME) within ${HOLD_SIM_BOUND}s; nothing was started." >&2; exit 70; }
  hold_udid="$(hold_devices)" || hold_udid=""
  [[ "$hold_udid" =~ ^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$ ]] \
    || { echo "error: the hold's simulator is not one device named topo-validate-hold-$$ (found: $(echo $hold_udid)); nothing was started." >&2; exit 70; }
  export TOPO_HOLD_UDID="$hold_udid"
  echo "Simulator: $hold_udid ($type, $HOLD_RUNTIME) is TOPO_HOLD_UDID, deleted as the hold ends" >&2
  trap over_limit USR1
  # Its start is read here, before the timer is, so what it compares with is this script's.
  hold_began="$(began_of $$)"
  perl -e 'my ($s, $pid, $began) = @ARGV; sleep $s;
    my $now = `env LC_ALL=C TZ=UTC ps -o lstart= -p $pid 2>/dev/null`; chomp $now;
    kill "USR1", $pid if $now ne "" && $now eq $began' "$hold_limit_s" "$$" "$hold_began" < /dev/null > /dev/null 2>&1 5>&- 6>&- 7>&- &
  timer=$!
  exec 3>&1 4>&2
  keep start_held hold "$hold_limit_s"
  exit "$kept"
fi

# suite_said <suite> — its verdict off the results so far: $state (success, failure, or empty
# with no result yet), $where_ran and $alone, for its status and for the PR.
# Red by any line that says so, as `red` below is read: never the last word of several.
# topo_ui that ran as its two parts is one verdict: a success when each part is.
# Without its microphone part, topo_ui is the quiet part's result alone, and says so.
suite_said() {
  local suite="$1" part parts="$1" on unit
  alone="" where_ran="" state=success
  if [ "$suite" = topo_ui ] && [ "$mic" = no ]; then
    parts="topo_ui:quiet" alone=" quiet part,"
  elif [ "$suite" = topo_ui ]; then
    grep -q "^topo_ui=" <<<"$results" || parts="topo_ui:quiet topo_ui:mic"
  fi
  for part in $parts; do
    if grep -q "^$part=failure$" <<<"$results"; then
      state=failure
    elif ! grep -q "^$part=success$" <<<"$results"; then
      [ "$state" = failure ] || state=""
      continue
    fi
    on="$(sed -n "s/^$part=//p" <<<"$ran_on")"
    # Short, the second part's the shorter: with the logs' path a status has 140 characters for all of it.
    unit=" min"; [ -z "$where_ran" ] || unit=""
    where_ran="$where_ran${where_ran:+ + }$(sed -n "s/^$part=//p" <<<"$took")$unit on ${on:-$host}"
  done
}

# tell_pr <exit status> — the run's verdict as one comment on the branch's open PR, whose first
# line is the marker the githubpr channel reads (samdu/buddy-channels githubpr/README.md, *Test
# verdicts*). Made of what the run holds, never of a log. `passed` is a run that
# reached its own end ($finished) with a pass for every suite, and nothing less: suites all green
# and a push refused is a run that did not do what it was for, and an exit status of 0 alone is
# no evidence, since bash runs the EXIT trap of a script an untrapped signal ended with the last
# command's. It lets go
# of its locks first, and each call is bounded, so nobody waits on GitHub for them.
PR_BOUND="${PR_BOUND:-30}"
tell_pr() {
  local code="$1" verdict=passed headline lines="" suite pr body from
  trap '' TERM INT HUP PIPE
  exec 5>&- 6>&- 7>&-
  for suite in ${chosen[@]+"${chosen[@]}"}; do
    if [ -n "${carried-}" ]; then
      lines="$lines- \`$suite\`: pass, carried from ${carried:0:7}"$'\n'
      continue
    fi
    suite_said "$suite"
    case "$state" in
      success) lines="$lines- \`$suite\`: pass,$alone $where_ran"$'\n' ;;
      failure) lines="$lines- \`$suite\`: **fail**,$alone $where_ran"$'\n'; verdict=failed ;;
      *) lines="$lines- \`$suite\`: no result"$'\n' ;;
    esac
  done
  [ -n "$lines" ] || lines="No suite was needed."$'\n'
  case "$code:$finished:$lines" in
    0:yes:*": no result"*) verdict=incomplete ;;
    0:yes:*) ;;
    *) [ "$verdict" = failed ] || verdict=incomplete ;;
  esac
  case "$verdict" in
    passed) headline="Validation passed" ;;
    failed) headline="Validation failed" ;;
    *) headline="Validation ended without a pass" ;;
  esac
  body="<!-- validation-run: $verdict -->
**$headline** at \`$short\`, $lane lane

$lines"
  # Why it stopped, where that is not the suites' own red: a signal, or an error of the script's.
  if [ "$code" = 143 ]; then
    body="$body
The run was stopped by a signal (exit 143)."
  elif [ "$code" = 141 ]; then
    body="$body
The run was cut off: what read its output went away (exit 141)."
  elif [ "$code" = 0 ] && [ "$finished" = no ]; then
    body="$body
The run was cut off before its end."
  elif [ "$code" != 0 ] && [ "$code:$verdict" != 1:failed ]; then
    body="$body
The run ended early (exit $code)${died:+: $died}"
  fi
  case "$on_origin:$statuses_posted" in
    yes:yes) from="\`$short\` is on \`$branch\` and its statuses are posted." ;;
    yes:*) from="\`$short\` is on \`$branch\`; its statuses are not all posted." ;;
    *) from="\`$short\` was not pushed." ;;
  esac
  body="$body
$from"
  if [ -n "$logs" ]; then
    from="~${logs#"$HOME"}"
    [ "$from" != "~$logs" ] || from="$logs"
    body="$body Logs: \`$host:$from\`"
  fi
  pr="$(bounded "$PR_BOUND" gh pr list --repo "$repo_slug" --head "$branch" --state open \
    --json number,isCrossRepository --jq '[.[] | select(.isCrossRepository | not)][0].number // empty' 2>/dev/null)" \
    || { echo "warning: could not ask GitHub for $branch's open PR, so its verdict is not said there." >&2; return 0; }
  [ -n "$pr" ] || return 0
  if bounded "$PR_BOUND" gh api --silent -X POST "repos/$repo_slug/issues/$pr/comments" -f body="$body" > /dev/null 2>&1; then
    echo "said on #$pr: $headline at $short." 2>/dev/null || true
  else
    echo "warning: could not say the verdict on #$pr." >&2
  fi
}
on_origin="$already_pushed" statuses_posted=no finished=no
# From here the run answers for its suites, however it ends. A signal is an exit of 143 to the
# run's end, its push and its posts included. bash takes it once the command it is on returns, so
# each call to GitHub from here is bounded. Its output's reader gone (an ssh that dropped) is an
# exit of 141, which untrapped would end it with nothing said.
trap 'exit 143' TERM INT HUP
trap 'exit 141' PIPE
due=yes

if [ "${#chosen[@]}" -gt 0 ] && [ -z "${carried-}" ]; then
  mkdir -p "$cache/slots" "$logs_root"
  # This run's logs, beside the four newest of the commit's earlier runs: by name, which is
  # when each began, so the run in hand is never one of those removed, and before the suites,
  # so a run a signal ends is counted by the next. Only what is named as a run is touched.
  mkdir -p "$commit_logs"
  ls -1 "$commit_logs" | { grep -E '^[0-9]{8}T[0-9]{6}Z-[0-9]+$' || true; } | sort -t- -k1,1r -k2,2nr | tail -n "+$KEEP_RUNS" | while IFS= read -r old; do
    # One a run is still writing, in another slot, is kept however many have begun since.
    ! record_live "$commit_logs/$old/running" || continue
    rm -rf "${commit_logs:?}/$old"
  done
  logs="$commit_logs/$(date -u +%Y%m%dT%H%M%SZ)-$$"
  mkdir "$logs" || die "could not make $logs."
  printf '%s\n%s\n' "$$" "$(began_of $$)" > "$logs/running"
  if here_off; then
    echo "Running ${chosen[*]} (lane $lane) at $short on $hosts alone, $kept_out; logs in $logs"
  else
    echo "Running ${chosen[*]} (lane $lane) at $short${hosts:+, here or on $hosts}; logs in $logs"
  fi
  started=$SECONDS

  # Whether this Mac is kept out now, in $off: and kept out, a run with nowhere left to run what
  # it has (its lent Macs all taken back or dropped) ends now rather than wait for what cannot come.
  # Kept out, or with no microphone grant in this shell, topo_ui's microphone part runs on a lent
  # Mac prepared for it alone, so one whose every lent Mac has said it is not prepared ends too.
  off=no
  mic_unprepared=""   # the lent Macs that said they are not prepared for the microphone part
  kept_out_check() {
    local lost at prepared=no why="this shell holds no microphone grant"
    off=no
    if here_off || [ "$mic_here" = no ]; then
      ! here_off || why="$kept_out"
      case "$remaining" in
        *" topo_ui "* | *" topo_ui:mic "*)
          for at in $hosts; do case " $mic_unprepared " in *" $at "*) ;; *) prepared=yes ;; esac; done
          if [ -n "$hosts" ] && [ "$prepared" = no ]; then
            die "topo_ui's microphone part runs only on a lent Mac prepared for it, which none of $(echo $hosts) is (docs/simulator.md, *A lent Mac's microphone*), and $why. Nothing is pushed or posted."
          fi
          [ -n "$hosts" ] || here_off || die "no lent Mac is left to run topo_ui's microphone part, and $why. Nothing is pushed or posted."
          ;;
      esac
    fi
    here_off || return 0
    off=yes
    if [ -z "$hosts" ]; then
      lost="$(echo $dropped)"
      die "no lent Mac is left to run $(echo $remaining)${lost:+ (dropped for this run: $lost)}, and $kept_out. Nothing is pushed or posted."
    fi
  }
  remaining=" ${chosen[*]} "
  # Without its microphone part, topo_ui is its quiet part alone, which runs anywhere as any suite.
  [ "$mic" = yes ] || remaining="${remaining/ topo_ui / topo_ui:quiet }"
  hosts_at=0   # when a host found busy is asked again
  refused_once=""   # the hosts whose --check has refused a suite once already
  while [ "$remaining" != " " ]; do
    suite="" look_began=$SECONDS
    # The Macs lent now: one lent since the last look is asked at once. With one named, a
    # topo_ui not yet begun is its two parts: the quiet one, which may leave this Mac as any
    # suite may, and the microphone's, which does only when it cannot run here.
    hosts_were="$hosts"
    read_hosts skip
    if [ "$hosts" != "$hosts_were" ]; then
      echo "Lent now: ${hosts:-none}"
      hosts_at=0
    fi
    # The microphone's part is last when it runs here, and first when it is a lent Mac's (this Mac
    # kept out, or no grant in this shell), so a lent Mac not prepared for it says so before the
    # run has spent anything.
    if [ -n "$hosts" ]; then
      case "$remaining" in
        *" topo_ui "*)
          if here_off || [ "$mic_here" = no ]; then remaining=" topo_ui:mic${remaining/ topo_ui / topo_ui:quiet }"
          else remaining="${remaining/ topo_ui / topo_ui:quiet }topo_ui:mic "; fi ;;
      esac
    fi
    # Kept out, nothing runs here, so a run whose lent Macs are all gone (taken back, or dropped
    # for this run) has nowhere to run what it has left, and ends rather than wait for nothing.
    kept_out_check
    # Another Mac first, when any is named: the first that is free takes the first suite still
    # to run that may leave this one.
    if [ -n "$hosts" ] && [ "$SECONDS" -ge "$hosts_at" ]; then
      for candidate in $remaining; do
        # topo_ui whole never leaves; its microphone part does only to a Mac that has not said it
        # is not prepared for it, and only when it cannot run here.
        case "$candidate" in
          topo_ui) continue ;;
          topo_ui:mic) [ "$off" = yes ] || [ "$mic_here" = no ] || continue ;;
        esac
        for at in $hosts; do
          ! asked_after "$at" || continue
          [ "$candidate" != topo_ui:mic ] || case " $mic_unprepared " in *" $at "*) continue ;; esac
          # Out of the line for as long as this takes: the Mac says it is busy on the same
          # connection that would start the suite, and nobody waits here behind a run that
          # is running there.
          ticket_out; away_out
          outcome=0
          run_on "$at" "$candidate" || outcome=$?
          case "$outcome" in
            0) suite="$candidate"; break 2 ;;
            1) hosts_at=$((SECONDS + HOST_RETRY)) ;;
            3) ;;
            4) mic_unprepared="$mic_unprepared$at " ;;
            *) dropped="$dropped$at "; hosts=" $hosts "; hosts="${hosts/ $at / }"; hosts="$(echo $hosts)" ;;
          esac
        done
        # The microphone's part waiting for a Mac prepared for it, busy now, leaves the others the
        # suites after it; with none prepared nothing more is begun, and the run ends below.
        if [ "$candidate" = topo_ui:mic ] && [ -n "$mic_unprepared" ]; then
          for at in $hosts; do case " $mic_unprepared " in *" $at "*) ;; *) continue 2 ;; esac; done
        fi
        break
      done
    fi
    # Then here: the first suite still to run that no sibling is running, its lock on
    # descriptor 6. A suite a killed script left going holds its name as a lock would. Only
    # with one found is a slot asked for, and it is this suite's alone: let go as it ends.
    held="" wanted="a suite" here=no wants="" mine="" waited_for=""
    # Without the grant here the microphone's part is a lent Mac's, so it names nothing this run
    # waits for here, and holds up nobody behind it in the line.
    for candidate in $remaining; do
      case "$mic_here:$candidate" in no:topo_ui | no:topo_ui:mic) continue ;; esac
      case " $wants " in *" ${candidate%%:*} "*) ;; *) wants="$wants${wants:+ }${candidate%%:*}" ;; esac
    done
    # Read again after asking the Macs, which can take a whole suite: a switch made meanwhile
    # holds from here. Kept out, the run waits for a lent Mac alone.
    [ -n "$suite" ] || kept_out_check
    if [ -z "$suite" ] && [ "$off" = no ]; then
      for candidate in $remaining; do
        # A part of topo_ui holds topo_ui's name here, the lane being one a Mac; and with both
        # parts still to run here they are the suite whole, in one call.
        name="${candidate%%:*}" what="$candidate"
        # Without the grant here, the microphone's part is a lent Mac's, and the quiet part runs alone.
        case "$candidate" in topo_ui | topo_ui:mic) [ "$mic_here" = yes ] || continue ;; esac
        case "$mic_here:$name:$remaining" in yes:topo_ui:*" topo_ui:quiet "*) case "$remaining" in *" topo_ui:mic "*) what=topo_ui ;; esac ;; esac
        # All under the line's lock: free at a look that holds it for no longer than the
        # look, and not on record as running in some slot (one whose script is gone); then
        # the line, read holding no suite's lock; and only then the name's lock, on
        # descriptor 6, and a slot.
        if ! queue_in; then
          wanted="a checkout" held="; $slot_held" waited_for="$QUEUE_WAIT"
          break
        fi
        if ! name_free "$name" ""; then
          queue_out
          held="$held; $candidate: $(cat "$cache/suite-$name.holder" 2>/dev/null || echo unknown)"
          continue
        fi
        orphan=""
        for dir in "$cache"/slots/*/; do
          if found="$(orphan_in "$dir")" && found_suite="${found#* }" && [ "${found_suite%%:*}" = "$name" ]; then orphan="${found%% *}"; fi
        done
        if [ -n "$orphan" ]; then
          queue_out
          held="$held; $candidate: still running without its script, pid $orphan, end it with \`kill $orphan\`"
          continue
        fi
        mine="$name"
        if ! line_clear; then
          queue_out
          mine="" wanted="a checkout" held="; $slot_held"
          break
        fi
        mine=""
        exec 6>> "$cache/suite-$name.lock"
        if ! lockf -s -t 0 6; then
          queue_out
          exec 6>&-
          held="$held; $candidate: $(cat "$cache/suite-$name.holder" 2>/dev/null || echo unknown)"
          continue
        fi
        # And once more holding the line's lock, the last moment before a slot is taken.
        if here_off; then
          queue_out; exec 6>&-
          kept_out_check
          break
        fi
        take_slot --line-read
        queue_out
        if [ -n "$slot" ]; then
          checkout_slot
          suite="$what"
          run_here "$suite" "$name"
          here=yes
        else
          wanted="a checkout" held="; $slot_held"
        fi
        exec 6>&-
        break
      done
    fi
    if [ -z "$suite" ]; then
      # Waiting for a suite's name is waiting in the line too, in this run's own place: its
      # ticket names what it waits for, and holds nobody up while none of those is free. Kept
      # out, the run waits for a lent Mac and is out of the line, its mark in $cache/waiting.
      # So is one with nothing left it may run here (the microphone's part, without the grant).
      if [ "$off" = yes ] || [ -z "$wants" ]; then
        # The look is counted whole, its asks of the lent Macs (each up to a slow connection
        # and --check) and the pause after them, so the allowance is time on the clock.
        ticket_out; away_in
        sleep "$LOCK_POLL"
        why="$kept_out"; [ "$off" = yes ] || why="this shell holds no microphone grant"
        wanted="a lent Mac" held="; each of $hosts is busy or cannot run $(echo $remaining) now, and $why" waited_for="$((SECONDS - look_began))"
      else
        away_out; ticket_in
      fi
      waiting "$wanted" "${held#; }" $waited_for
      continue
    fi
    say_at="$waited"
    if [ "$suite" = topo_ui ]; then remaining="${remaining/ topo_ui:quiet / }"; remaining="${remaining/ topo_ui:mic / }"; fi
    remaining="${remaining/ $suite / }"
    # A suite here lets its slot go as it ends, back in the line first, in its own place, when
    # another is still to run: nobody behind it is first in the moment between.
    if [ "$here" = yes ]; then
      wants=""
      for candidate in $remaining; do
        case "$mic_here:$candidate" in no:topo_ui | no:topo_ui:mic) continue ;; esac
        case " $wants " in *" ${candidate%%:*} "*) ;; *) wants="$wants${wants:+ }${candidate%%:*}" ;; esac
      done
      [ -z "$wants" ] || ticket_in
      release_slot
    fi
  done
  exec 6>&- 7>&-
  minutes=$(((SECONDS - started) / 60))
  # Every suite's result in the one file, as each call left its own.
  printf '%s' "$results" > "$logs/suites.txt"
  # The ten newest commits' logs are kept, and those of any commit a run is still writing: a
  # sibling's run, begun before ten other commits went through the other slot.
  ls -1t "$logs_root" | tail -n "+$((KEEP_LOGS + 1))" | while IFS= read -r old; do
    case "$old" in *[!0-9a-f]* | "") continue ;; esac
    for mark in "$logs_root/$old"/*/running; do
      ! record_live "$mark" || continue 2
    done
    rm -rf "${logs_root:?}/$old"
  done
fi

red="$(sed -n 's/=failure$//p' <<<"$results" | tr '\n' ' ')"
red="${red% }"
if [ -n "$red" ]; then
  echo "RED at $short: $red. Logs: $logs/mac-suite.log"
  # The script's own errors, a compiler's (`<file>:<line>: error: …`) and xcodebuild's
  # annotations; a lent Mac that was busy says `busy:`, which is none of them.
  { grep -E '^error: |: error: |^::error::' "$logs/mac-suite.log" || true; } | tail -n 20
elif [ -n "${carried-}" ]; then
  # What was carried passed at the green head, and is posted here as that head's.
  for suite in "${chosen[@]}"; do results="$results$suite=success"$'\n'; done
  echo "Every suite asked for passed at ${carried:0:7}, carried to $short (${chosen[*]})."
else
  echo "Every suite asked for passed at $short (${chosen[*]:-none needed}) in $minutes min."
fi

# push_green — three tries, since a push GitHub fails (a 500, a dropped connection) after every
# suite passed would otherwise cost the whole run again. A branch that has moved past anything
# this commit carries is a refusal and is not tried again; a push that failed but landed is a push.
push_green() {
  local try at
  for try in 1 2 3; do
    git push origin "$sha:refs/heads/$branch" && return 0
    at="$(remote_head)" || at=""
    [ "$at" != "$sha" ] || { echo "the push of $short answered with a failure, and origin's $branch is at it."; return 0; }
    if [ -n "$at" ] && ! git merge-base --is-ancestor "$at" "$sha" 2>/dev/null; then
      die "origin's $branch is at ${at:0:7}, which $short does not carry: the push was refused; nothing is posted."
    fi
    [ "$try" = 3 ] || { echo "the push of $short failed (try $try of 3); trying again in $((try * POST_RETRY)) s." >&2; sleep $((try * POST_RETRY)); }
  done
  die "the push of $short to $branch failed three times; nothing is posted. The suites passed: push it again once GitHub answers, then post with --no-push."
}
if [ -z "$red" ] && [ "$push" = yes ] && [ "$already_pushed" = no ]; then
  push_green
  on_origin=yes
fi
if [ "$(remote_head)" != "$sha" ]; then
  [ -z "$red" ] || { echo "Nothing was pushed and no status posted: origin's $branch is not at $short."; exit 1; }
  die "origin's $branch is not at $short after the push; nothing is posted."
fi

# post <context> <state> <description> — three tries, since a status that never lands is a
# green run the gate cannot see.
post() {
  local try said="$3${where:+ logs $where}"
  # GitHub keeps 140 characters. Over them, the logs are named by their Mac alone, after what
  # ran, and a description too long even so (a Mac with a long name) is cut at its end, so what
  # ran is always kept.
  [ "${#said}" -le 140 ] || [ -z "${where-}" ] || said="$3 logs on $host"
  [ "${#said}" -le 140 ] || said="${said:0:137}..."
  for try in 1 2 3; do
    if bounded "$PR_BOUND" gh api --silent -X POST "repos/$repo_slug/statuses/$sha" \
         -f context="$1" -f state="$2" -f description="$said" >/dev/null; then
      echo "posted $1: $2"
      return 0
    fi
    sleep $((try * POST_RETRY))
  done
  die "could not post $1 to $short; run again with --no-push once GitHub answers."
}
# The logs as a description names them: the Mac the run began on, which holds them whichever
# Mac ran the suites, and the commit's directory and not the run's inside it, which under the
# default root would take the description past the 140 characters. Carried results name no
# logs: no run here made any, and the green head's statuses, which they name, keep their own.
where="~${commit_logs#"$HOME"}"
[ "$where" != "~$commit_logs" ] || where="$commit_logs"
where="$host:$where"
[ -z "${carried-}" ] || where=""
for suite in ${chosen[@]+"${chosen[@]}"}; do
  if [ -n "${carried-}" ]; then
    post "local/$suite" success "$suite passed, $lane lane, carried from $carried"
    if [ "$suite" = topo_ui ] && [ "$lane" = full ]; then
      post local/real_ear success "Parakeet heard the fixture, carried from $carried"
    fi
    if [ "$suite" = topo_ui ] && [ "$mic" = yes ]; then
      post local/mic success "the microphone part passed, carried from $carried"
    fi
    continue
  fi
  suite_said "$suite"
  # A suite with no result by now is red.
  said=passed
  [ "$state" = success ] || state=failure said=failed
  post "local/$suite" "$state" "$suite $said, $lane lane,$alone $where_ran;"
  # Both name the Mac the microphone part ran on: here, or the lent Mac it was sent.
  mic_on="$(sed -n "s/^topo_ui:mic=//p" <<<"$ran_on")"
  if [ "$suite" = topo_ui ] && [ "$lane" = full ] && [ "$state" = success ]; then
    post local/real_ear success "Parakeet heard the fixture on ${mic_on:-$host};"
  fi
  # The microphone part's own word, so `test` can tell a topo_ui that ran it from one that did not.
  if [ "$suite" = topo_ui ] && [ "$mic" = yes ] && [ "$state" = success ]; then
    post local/mic success "the microphone part passed on ${mic_on:-$host};"
  fi
done
statuses_posted=yes

# A head validated after its push: `test` gave up waiting before these statuses existed.
rerun_test() {
  local run job
  run="$(bounded "$PR_BOUND" gh api "repos/$repo_slug/actions/workflows/pr-validate.yaml/runs?head_sha=$sha&event=pull_request&per_page=100" \
    --jq '[.workflow_runs[]] | sort_by(.created_at, .id) | last | select(. != null) | "\(.id) \(.status)"')" || return 0
  [ -n "$run" ] && [ "${run#* }" = completed ] || return 0
  job="$(bounded "$PR_BOUND" gh api "repos/$repo_slug/actions/runs/${run%% *}/jobs?filter=latest&per_page=100" \
    --jq '.jobs[] | select(.name == "test" and .conclusion == "failure") | .id')" || return 0
  [ -n "$job" ] || return 0
  if bounded "$PR_BOUND" gh run rerun --repo "$repo_slug" --job "$job"; then
    echo "re-ran the test job of run ${run%% *}, which had given up waiting for these statuses."
  else
    echo "warning: could not re-run the test job of run ${run%% *}; re-run it by hand (gh run rerun --job $job)." >&2
  fi
}
[ -n "$red" ] || rerun_test

[ -z "$red" ] || exit 1
finished=yes
exit
}
