#!/usr/bin/env bash
# The microphone test's input-capable lane: BlackHole (a virtual loopback device; test tooling,
# never bundled) as the default input and output, and the test fixture playing into it until
# `stop`, which is what the simulator's microphone hears. It installs the driver where it is
# missing and changes the Mac's default audio devices: buddybox's, or a lent laptop's that has
# them already, for `topo_ui`'s microphone part (scripts/mac-suite.sh), and buddybox's for
# `scripts/simulator-run.sh --talk`, each of which stops it after its run.
#
#   scripts/ci-audio-lane.sh start [fixture]  # install, pin, and start the supervised feeder
#                                             # (default Tests/Fixtures/purple-elephants.wav);
#                                             # refuses (exit 3) while a started lane still runs
#                                             # or another start is under way, unless the run
#                                             # that started that lane is provably gone
#   scripts/ci-audio-lane.sh check <when>     # fail, naming what died, unless the lane still holds
#   scripts/ci-audio-lane.sh stop             # stop the feeder, restore the Mac's own defaults start saved,
#                                             # and warn of any feeder it did not start
#
# What start saves to restore is the Mac's own default, never BlackHole: a default that is
# BlackHole already (a lane left behind, or one an earlier stop could not undo) is taken as the
# last other device start found for that direction, or else the first other device the Mac
# lists. Start also unmutes the output once BlackHole is its default: a muted output plays the
# fixture as silence (macOS can mute it with nobody asking), and check names a muted output as the
# cause.
#
# The feeder (scripts/ci-audio-feeder.swift) is one long-lived engine that loops the fixture
# into the default output and listens to the default input in the same process; it restarts
# itself on three seconds of silence or a device change, and logs each restart. It runs under a
# loop that restarts it if it exits. `check` holds that the supervisor is alive, the feeder's
# heartbeat is fresh, both defaults are BlackHole, the output is not muted, and that a separate meter
# (scripts/ci-audio-meter.swift) hears the fixture on BlackHole's input; it prints the feeder's
# log, with every restart or exit as a warning. It never makes a silent lane pass: the UI test
# still asserts the fixture's energy at the tap.
#
# AUDIO_LANE_OWNER=<pid> in start's environment names the run the lane is for (scripts/mac-suite.sh
# and scripts/simulator-run.sh --talk pass their own pids), and start records it with when it
# began. A later start that finds the lane still running stops it and starts its own only when
# that owner is on record and no longer running, which is a run ended by SIGKILL, whose trap never stopped its lane. A lane with no
# owner on record, or whose owner still runs, is refused.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
device="BlackHole 2ch"
state="${RUNNER_TEMP:-/tmp}/audio-lane"
# Held by a start for as long as it runs (lockf(1), on descriptor 9).
lock="$state/start.lock"
pidfile="$state/supervisor.pid"
# When that supervisor began, as ps's lstart gives it.
startedfile="$state/supervisor.started"
# The run the lane is for (AUDIO_LANE_OWNER), and when it began, as ps's lstart gives it.
ownerfile="$state/owner.pid"
ownerstartedfile="$state/owner.started"
feederpid="$state/feeder.pid"
# The Mac's own default input and output (own_default), one per line, for stop.
previous="$state/previous-defaults"
# The last default of each direction start found that was not BlackHole (real-input, real-output).
real="$state/real"
heartbeat="$state/heartbeat"
log="$state/feeder.log"
feeder="$state/ci-audio-feeder"
meter="$state/ci-audio-meter"
# The feeder writes a heartbeat every half second.
stale_after=10
# Over three seconds the looping fixture measures about 0.05 to 0.12 RMS; silence is 0.
audible=0.01

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# The Mac's own default for a direction, to put back at stop: the default now unless that is
# BlackHole, then the last one start found, while the Mac still lists it, then the first device
# the Mac lists that is not BlackHole. An empty line when there is none.
own_default() {  # own_default input|output
  local now listed remembered
  now="$(SwitchAudioSource -c -t "$1" 2>/dev/null || true)"
  if [ -n "$now" ] && [ "$now" != "$device" ]; then
    printf '%s\n' "$now" > "$real-$1"
    printf '%s\n' "$now"
    return
  fi
  listed="$(SwitchAudioSource -a -t "$1" 2>/dev/null || true)"
  remembered="$(cat "$real-$1" 2>/dev/null || true)"
  if [ -n "$remembered" ] && grep -qxF -- "$remembered" <<< "$listed"; then
    printf '%s\n' "$remembered"
    return
  fi
  # One line whatever is found, an empty one for none: stop reads the input's line, then the output's.
  printf '%s\n' "$(grep -vxF -- "$device" <<< "$listed" | head -n 1 || true)"
}

# Whether the default output is muted, as macOS says: true, false, or what it answered instead
# (a device with no mute answers `missing value`).
output_muted() { osascript -e 'output muted of (get volume settings)' 2>&1 || true; }

supervise() {
  fixture="$1"
  while true; do
    status=0
    "$feeder" "$fixture" "$state" &
    echo $! > "$feederpid"
    wait $! || status=$?
    echo "$(now) the feeder exited $status; restarting it" >> "$log"
    sleep 1
  done
}

# Whether the supervisor start recorded is still running. A pid alone can be recycled, so start
# records when its supervisor began (ps's lstart) and this holds the pid to it.
supervisor_running() {
  [ -s "$pidfile" ] || return 1
  began="$(ps -o lstart= -p "$(cat "$pidfile")" 2>/dev/null)" || return 1
  [ -n "$began" ] || return 1
  [ ! -s "$startedfile" ] || [ "$began" = "$(cat "$startedfile")" ]
}

# Whether the run the lane was started for is on record and has ended: its pid runs no process,
# or one that began at another time (a pid the Mac has given to something else since). A lane
# with no owner on record is never taken for one whose owner has gone.
owner_gone() {
  [ -s "$ownerfile" ] && [ -s "$ownerstartedfile" ] || return 1
  [ "$(ps -o lstart= -p "$(cat "$ownerfile")" 2>/dev/null || true)" != "$(cat "$ownerstartedfile")" ]
}

# Every feeder running on this Mac, one "pid parent" per line: a process whose executable is
# named ci-audio-feeder, from any lane's state directory, and the supervisor it runs under. ps's
# comm is the executable's path alone, so no argument can pass for one.
feeders() {
  ps -axwwo pid=,ppid=,comm= | while read -r pid parent executable; do
    [ "${executable##*/}" != ci-audio-feeder ] || echo "$pid $parent"
  done
}

start() {
  fixture="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
  [ -f "$fixture" ] || { echo "no fixture at $1" >&2; exit 1; }
  # The owner is read once, here, before anything is touched: a run that ends while start works
  # is still on record by the pid and start time it had, and so is found gone later.
  owner_started=""
  if [ -n "${AUDIO_LANE_OWNER:-}" ]; then
    owner_started="$(ps -o lstart= -p "$AUDIO_LANE_OWNER" 2>/dev/null || true)"
    if [ -z "$owner_started" ]; then
      echo "AUDIO_LANE_OWNER=$AUDIO_LANE_OWNER is not a running process" >&2
      exit 2
    fi
  fi
  # Before anything is touched: a second supervisor would orphan the first and its feeder, and
  # two feeders double the level on the device. Exit 3 tells the caller the running lane is not
  # the one it asked for, and so not its to stop. The lock is held until start exits, so of two
  # starts that overlap one refuses here; the kernel drops it if start dies.
  mkdir -p "$state"
  exec 9> "$lock"
  if ! lockf -s -t 0 9; then
    echo "::error::audio lane is being started by another \`$0 start\` ($lock is held), and the lane is that one's" >&2
    exit 3
  fi
  if supervisor_running; then
    if owner_gone; then
      echo "::warning::audio lane: supervisor $(cat "$pidfile") is still running for run $(cat "$ownerfile"), which has ended without stopping it; stopping that lane first"
      release
    else
      if [ -s "$ownerfile" ]; then
        whose="for run $(cat "$ownerfile"), which is still running"
      else
        whose="with no run on record as its owner"
      fi
      echo "::error::audio lane already started: supervisor $(cat "$pidfile") is running ($pidfile) $whose; run \`$0 stop\` first" >&2
      exit 3
    fi
  fi
  # The owner is on record before there is a supervisor to own, so no lane is ever recorded
  # without the owner it was started for. No supervisor is recorded at this point, so an owner
  # record whose start then dies describes no lane, and the next start writes its own.
  rm -f "$ownerfile" "$ownerstartedfile"
  if [ -n "${AUDIO_LANE_OWNER:-}" ]; then
    echo "$AUDIO_LANE_OWNER" > "$ownerfile"
    printf '%s\n' "$owner_started" > "$ownerstartedfile"
  fi
  : > "$log"
  # Installed only where either is missing, so a Mac that has both (a lent laptop, prepared by
  # its person) is never sent to Homebrew, whose install updates and upgrades as it goes.
  if ! command -v SwitchAudioSource >/dev/null || ! SwitchAudioSource -a -t input | grep -x "$device" >/dev/null; then
    brew install --quiet blackhole-2ch switchaudio-osx
  fi
  swiftc -O "$root/scripts/ci-audio-feeder.swift" -o "$feeder"
  swiftc -O "$root/scripts/ci-audio-meter.swift" -o "$meter"
  { own_default input; own_default output; } > "$previous"
  # A driver just installed is not a device until coreaudiod reloads its plug-ins.
  SwitchAudioSource -a -t input | grep -qx "$device" || sudo killall coreaudiod
  for _ in $(seq 30); do
    SwitchAudioSource -a -t input | grep -qx "$device" && break
    sleep 1
  done
  SwitchAudioSource -t input -s "$device"
  SwitchAudioSource -t output -s "$device"
  test "$(SwitchAudioSource -c -t input)" = "$device"
  test "$(SwitchAudioSource -c -t output)" = "$device"
  if [ "$(output_muted)" = true ]; then
    echo "audio lane: $device's output was muted; unmuting it"
    osascript -e 'set volume without output muted' || echo "::warning::audio lane: could not unmute $device's output; check will say so"
  fi
  # The supervisor outlives start, so it must not inherit the lock.
  nohup "$0" supervise "$fixture" >/dev/null 2>&1 9>&- &
  echo $! > "$pidfile"
  ps -o lstart= -p $! > "$startedfile"
  for _ in $(seq 20); do
    [ -s "$heartbeat" ] && break
    sleep 0.5
  done
  sleep 3
  check started
}

check() {
  when="${1:-now}"
  failures=()
  if [ ! -s "$pidfile" ]; then
    failures+=("the feeder was never started (no $pidfile)")
  elif ! kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    failures+=("the feeder's supervisor $(cat "$pidfile") is dead")
  fi
  age="?"
  if [ ! -s "$heartbeat" ]; then
    failures+=("the feeder never wrote a heartbeat")
  else
    age=$(( $(date +%s) - $(cat "$heartbeat") ))
    [ "$age" -le "$stale_after" ] || failures+=("the feeder's last heartbeat was ${age} s ago")
  fi
  input="$(SwitchAudioSource -c -t input 2>&1 || true)"
  output="$(SwitchAudioSource -c -t output 2>&1 || true)"
  [ "$input" = "$device" ] || failures+=("the default input is \"$input\", not $device")
  [ "$output" = "$device" ] || failures+=("the default output is \"$output\", not $device")
  muted="$(output_muted)"
  [ "$muted" != true ] || failures+=("the default output \"$output\" is muted, so the fixture plays as silence; \`osascript -e 'set volume without output muted'\` unmutes it, as start does")
  heard="no meter"
  if [ -x "$meter" ]; then
    heard="$("$meter" 3 2>&1 | tail -1)"
    rms="$(printf '%s\n' "$heard" | sed -nE 's/.* rms=([0-9.]+).*/\1/p')"
    if [ -z "$rms" ] || ! awk -v r="$rms" -v t="$audible" 'BEGIN { exit !(r >= t) }'; then
      case "$heard" in
        auth=0\ *) failures+=("$device's input is silent over 3 s ($heard): auth=0 is a process that holds no microphone grant, which a shell started over ssh never does; start it from buddy's tmux server (docs/simulator.md)") ;;
        *) failures+=("$device's input is silent over 3 s ($heard)") ;;
      esac
    fi
  else
    failures+=("the meter was never built ($meter)")
  fi
  if [ -s "$log" ]; then
    while IFS= read -r line; do
      case "$line" in
        *restart*|*exited*|*"did not start"*|*"no format"*|*"could not"*) echo "::warning::audio lane: $line" ;;
        *) echo "audio lane: $line" ;;
      esac
    done < "$log"
  fi
  if [ "${#failures[@]}" -gt 0 ]; then
    for failure in "${failures[@]}"; do
      echo "::error::audio lane dead $when the microphone test: $failure"
    done
    exit 1
  fi
  echo "audio lane holds $when the microphone test: supervisor $(cat "$pidfile") alive, heartbeat ${age} s old, input and output $device, $heard"
}

# The lane the pid files name: the supervisor first, so it restarts nothing, then the feeder;
# then the Mac's own defaults start saved.
# restore input|output <device> — the device start saved as the Mac's default for that direction,
# or, where it has gone since (headphones taken away mid-run), the first other device the Mac
# lists, so a laptop is never left playing into BlackHole. Each direction on its own: one that
# cannot be put back does not keep the other on BlackHole.
restore() {
  local other
  SwitchAudioSource -t "$1" -s "$2" 2>/dev/null && return 0
  other="$(SwitchAudioSource -a -t "$1" 2>/dev/null | grep -vxF -- "$device" | head -n 1 || true)"
  if [ -n "$other" ] && SwitchAudioSource -t "$1" -s "$other"; then
    echo "::warning::audio lane: the $1 start saved, \"$2\", is no longer listed; the default $1 is \"$other\""
  else
    echo "::warning::audio lane: the $1 start saved, \"$2\", is no longer listed and no other is; $device remains the default $1"
  fi
}

release() {
  # A supervisor pid that now belongs to something else is not this lane's to kill.
  supervisor_running || rm -f "$pidfile"
  for file in "$pidfile" "$feederpid"; do
    [ -s "$file" ] || continue
    pid="$(cat "$file")"
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 10); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    if kill -0 "$pid" 2>/dev/null; then echo "error: $pid ($file) is still running" >&2; exit 1; fi
    rm -f "$file"
  done
  rm -f "$startedfile" "$ownerfile" "$ownerstartedfile"
  if [ -s "$previous" ]; then
    { read -r input; read -r output; } < "$previous"
    # A Mac with no input of its own had no default before; with BlackHole installed it stays
    # the only input and so the default, which no switch can undo.
    if [ -n "$input" ]; then restore input "$input"; else echo "the Mac has no default input of its own; BlackHole remains the only input"; fi
    if [ -n "$output" ]; then restore output "$output"; else echo "no default output to restore"; fi
    rm -f "$previous"
  fi
}

# The lane's release, then any feeder still running: one started by something else, a start
# whose pid files were lost or another session on this Mac. It and its supervisor are named, and
# left alone.
stop() {
  release
  feeders | while read -r pid parent; do
    # A feeder whose supervisor was killed belongs to launchd.
    [ "$parent" != 1 ] || parent=gone
    echo "::warning::audio lane: feeder $pid (supervisor $parent) is still running and is not in $state's pid files; it was left alone, and still plays into $device"
  done
  echo "audio lane stopped: input \"$(SwitchAudioSource -c -t input 2>&1 || true)\", output \"$(SwitchAudioSource -c -t output 2>&1 || true)\""
}

case "${1:-}" in
  start) start "${2:-$root/Tests/Fixtures/purple-elephants.wav}" ;;
  supervise) supervise "$2" ;;
  check) check "${2:-now}" ;;
  stop) stop ;;
  *) sed -n '2,/^set -/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
