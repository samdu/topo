#!/usr/bin/env bash
# The review cap (docs/process.md, *The fix loop*): a PR carrying REVIEW_CAP Codex verdicts (3) is
# not reviewed again, or REVIEW_CAP + 2 (5) once it carries the `second-chance` label, the PM's one
# grant of two more rounds. The label is read whole as present or absent, so the cap is one of those
# two numbers and no grant after the first adds a round. Prints `capped=true` or `capped=false` on
# stdout, for $GITHUB_OUTPUT; the count is scripts/review-verdicts.sh's, the same one
# scripts/review-prompt.sh reads the round off.
#
#   PR_NUMBER=143 GITHUB_REPOSITORY=samdu/topo scripts/review-cap.sh >> "$GITHUB_OUTPUT"
#
# pr-validate.yaml runs it twice per run: in `review_cap`, before the reviewer is spent, and in
# `post_feedback`, immediately before the verdict is posted, since a run in flight when another
# posted its verdict counted before that one landed. At the cap it posts one comment saying so,
# under its own marker (`<!-- topo-review-cap -->`, never the codex one, so it is never counted as a
# verdict) with the cap it was posted at on its second line (`<!-- topo-review-cap-at: N -->`),
# unless the bot has already posted one at that cap: a PR capped at three and granted its second
# chance is told again at five. A count or a label that cannot be read, or a cap comment that
# cannot be posted, exits 1 and prints nothing: the step fails and a rerun tries again, and no job
# reads a cap nobody was told about.
#
# A review Codex could not finish is posted under its own marker (`<!-- agent-review: codex-incomplete -->`,
# pr-validate.yaml's post_feedback), so it is no verdict and counts toward no cap. Its bound is per
# head instead: given HEAD_SHA, two incomplete reviews of that head already on the PR is
# `capped=true` too, with one comment saying so under the cap's marker and the head on its second
# line (`<!-- topo-review-stalled-at: <sha> -->`), so a head Codex cannot read whole spends no more
# of its quota and goes to the PM. A push moves the head, and the new head has its two tries.
#
#   PR_NUMBER=143 GITHUB_REPOSITORY=samdu/topo HEAD_SHA=<pr head> scripts/review-cap.sh
set -euo pipefail

: "${PR_NUMBER:?PR_NUMBER is the pull request number}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is owner/repo}"
BASE="${REVIEW_CAP:-3}"
HEAD_SHA="${HEAD_SHA:-}"
INCOMPLETE_MARKER='<!-- agent-review: codex-incomplete -->'
INCOMPLETE_TRIES=2
SECOND_CHANCE_LABEL=second-chance
CAP_MARKER='<!-- topo-review-cap -->'
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/review-lib.sh"

log() { echo "review-cap: $*" >&2; }

# Tried as scripts/review-verdicts.sh tries its read, by the same `review_gh`.
granted="$(review_gh "this PR's labels" "the cap" api "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER" \
  --jq "any(.labels[]; .name == \"$SECOND_CHANCE_LABEL\")")" || exit 1
case "$granted" in
  true) CAP=$(( BASE + 2 )) ;;
  false) CAP="$BASE" ;;
  *) log "::error::could not read this PR's labels (answered: ${granted:-nothing}), so the cap is unknown; re-run the job"; exit 1 ;;
esac

# say <notice marker line> <body> — posts the body under the cap's marker unless the bot has already
# posted that notice line; exits 1 when it cannot.
say() {
  local line="$1" text="$2" notices said
  notices="$("$here/review-verdicts.sh" "$CAP_MARKER")" || exit 1
  said="$(printf '%s' "$notices" | grep -cF -- "$line" || true)"
  if [ "$said" -gt 0 ]; then
    log "the notice $line is already on the PR"
    return 0
  fi
  if ! out="$(gh api --method POST "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" -f body="$CAP_MARKER
$line

$text" 2>&1 >/dev/null)"; then
    log "::error::could not post the review-cap comment; re-run the job: $(head -n 1 <<<"$out")"
    exit 1
  fi
  log "posted the notice $line"
}

verdicts="$("$here/review-verdicts.sh")"
count="$(printf '%s' "$verdicts" | grep -c . || true)"
log "Codex verdicts on this PR: $count (cap $CAP$([ "$granted" = true ] && echo ", with its second chance"))"
if [ "$count" -lt "$CAP" ]; then
  if [ -n "$HEAD_SHA" ]; then
    # Line two of each incomplete review names the head it read (scripts/review-lib.sh's verdict_sha).
    incompletes="$("$here/review-verdicts.sh" "$INCOMPLETE_MARKER")" || exit 1
    tries=0
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      [ "$(verdict_sha "$(jq -r . <<<"$line")")" = "$HEAD_SHA" ] && tries=$(( tries + 1 ))
    done <<<"$incompletes"
    log "incomplete Codex reviews of $HEAD_SHA: $tries (bound $INCOMPLETE_TRIES)"
    if [ "$tries" -ge "$INCOMPLETE_TRIES" ]; then
      say "<!-- topo-review-stalled-at: $HEAD_SHA -->" "### Codex could not finish this head

Codex could not finish a review of ${HEAD_SHA:0:7} $tries times, so it does not review this head again, and \`review_gate\` holds the merge. No round was counted. The engineer tells the PM, with the incomplete reviews above; a push of a new head gets two more tries."
      echo "capped=true"
      exit 0
    fi
  fi
  echo "capped=false"
  exit 0
fi

notices="$("$here/review-verdicts.sh" "$CAP_MARKER")"
said="$(printf '%s' "$notices" | grep -cF -- "<!-- topo-review-cap-at: $CAP -->" || true)"
if [ "$said" -gt 0 ]; then
  log "the cap comment at $CAP is already on the PR"
else
  if [ "$granted" = true ]; then
    way="Its second chance is spent: what the PM rules next is a decision card for Sam."
  else
    way="The engineer stops and tells the PM, who rules: two more rounds once (the \`$SECOND_CHANCE_LABEL\` label), a merge as it stands with the findings filed, or a decision card for Sam."
  fi
  body="$CAP_MARKER
<!-- topo-review-cap-at: $CAP -->
### Review cap reached

This PR carries $count Codex verdicts, and the cap is $CAP (docs/process.md, *The fix loop*). Codex does not review it again, and \`review_gate\` holds the merge. $way"
  if ! out="$(gh api --method POST "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" -f body="$body" 2>&1 >/dev/null)"; then
    log "::error::could not post the review-cap comment; re-run the job: $(head -n 1 <<<"$out")"
    exit 1
  fi
  log "posted the cap comment"
fi
echo "capped=true"
