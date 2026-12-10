# What the review scripts share, sourced by each from its own directory:
#   . "$(dirname "${BASH_SOURCE[0]}")/review-lib.sh"
# It is not a script of its own. The caller defines `log` (its prefix is the caller's) before it
# calls `review_gh`. The cap, carry and prompt tests (scripts/tests/review-{cap,carry,prompt}-test.sh)
# hold it through the scripts that source it.

# review_gh <what> <unknown> <gh argument>... — runs `gh <argument>...` and prints its stdout,
# tried REVIEW_GH_ATTEMPTS times (4) with a linear backoff of REVIEW_GH_BACKOFF seconds (5, then
# 10, then 15). Each failed attempt is logged with the first line of gh's stderr, as "could not
# read <what>". One that still fails logs an `::error::` saying <unknown> is unknown, prints
# nothing and returns 1, so a caller reading it as `x="$(review_gh …)" || exit 1` fails its step
# and a rerun tries again.
review_gh() {
  local what="$1" unknown="$2" attempts="${REVIEW_GH_ATTEMPTS:-4}" backoff="${REVIEW_GH_BACKOFF:-5}" attempt=1 out err
  shift 2
  err="$(mktemp)" || { log "::error::could not make a temporary file to read $what, so $unknown is unknown; re-run the job"; return 1; }
  until out="$(gh "$@" 2>"$err")"; do
    if [ "$attempt" -ge "$attempts" ]; then
      log "::error::could not read $what after $attempts attempts, so $unknown is unknown; re-run the job: $(head -n 1 "$err")"
      rm -f "$err"
      return 1
    fi
    log "could not read $what (attempt $attempt of $attempts), retrying in $(( backoff * attempt ))s: $(head -n 1 "$err")"
    sleep "$(( backoff * attempt ))"
    attempt=$(( attempt + 1 ))
  done
  rm -f "$err"
  [ -z "$out" ] || printf '%s\n' "$out"
}

# newest_verdict <bodies> — the newest of scripts/review-verdicts.sh's lines (one JSON string each,
# oldest first), decoded to the comment's body.
newest_verdict() { tail -n 1 <<<"$1" | jq -r .; }

# verdict_sha <body> — the PR head a codex verdict read: its second line and no other, the
# `<!-- agent-review-sha: <sha> -->` post_feedback writes under the codex marker, so the same text
# anywhere else in a verdict is words, not a record of what was reviewed. Prints nothing when that
# line is not the marker.
verdict_sha() { sed -n '2s/^<!-- agent-review-sha: \([0-9a-f]\{40\}\) -->$/\1/p' <<<"$1"; }
