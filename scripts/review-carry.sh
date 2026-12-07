#!/usr/bin/env bash
# Whether this run carries the PR's newest Codex verdict instead of asking Codex again: a head that
# differs from the head that verdict read only by merges of the base adds no line of the PR's own
# for a reviewer to read, so it spends no review round. Prints `carried=true` or `carried=false` on
# stdout, for $GITHUB_OUTPUT, and `carried_from=<sha>` beside a carry. The janitor brings a PR that
# is green but behind main up to date that way (docs/janitor.md, step 1), and the review cap would
# otherwise hold every such PR that passed on its last round.
#
#   PR_NUMBER=143 GITHUB_REPOSITORY=samdu/topo HEAD_SHA=… BASE_SHA=… scripts/review-carry.sh >> "$GITHUB_OUTPUT"
#
# A verdict is carried only when all of these hold, and the reason one does not is said on stderr:
#   - the newest Codex verdict (scripts/review-verdicts.sh) names the head it read on its second
#     line, as post_feedback writes it, and that head is not this one;
#   - that verdict is not blocking;
#   - `review_gate` passed at that head: the newest of the completed check runs GitHub Actions
#     made there for this PR, cancelled and skipped ones aside, concluded `success`, which is the gate's own judgement of the verdict
#     (not blocking, not a reviewer that gave up), so a blocking verdict, the cap or no verdict is
#     never carried;
#   - that head is an ancestor of this one, and every commit this head has that neither it nor the
#     base (BASE_SHA) has is a merge of two parents whose second is an ancestor of the base, and
#     whose tree is exactly the tree `git merge-tree --write-tree` makes of its parents: a merge of
#     the base that resolved no conflict by hand and changed nothing besides. A merge whose
#     resolution was written by hand is a change of the PR's own, and is reviewed.
# Anything git cannot fetch or answer is `carried=false`: the reviewer runs as it would have. A
# verdict or a check read that fails after its retries exits 1 and prints nothing, as
# scripts/review-cap.sh does, so the step fails and a rerun tries again.
set -euo pipefail

: "${PR_NUMBER:?PR_NUMBER is the pull request number}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is owner/repo}"
: "${HEAD_SHA:?HEAD_SHA is the PR head this run validates}"
: "${BASE_SHA:?BASE_SHA is the base branch SHA the PR merges into}"
REMOTE="${REVIEW_REMOTE:-origin}"
GH_ATTEMPTS="${REVIEW_GH_ATTEMPTS:-4}"
GH_BACKOFF="${REVIEW_GH_BACKOFF:-5}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log() { echo "review-carry: $*" >&2; }
fresh() { log "$1, so the reviewer runs"; echo "carried=false"; exit 0; }

bodies="$("$here/review-verdicts.sh")" || exit 1
[ -n "$bodies" ] || fresh "no Codex verdict is on this PR"
previous="$(tail -n 1 <<<"$bodies" | jq -r .)"
prev_sha="$(sed -n '2s/^<!-- agent-review-sha: \([0-9a-f]\{40\}\) -->$/\1/p' <<<"$previous")"
[ -n "$prev_sha" ] || fresh "the newest Codex verdict names no commit"
[ "$prev_sha" != "$HEAD_SHA" ] || fresh "the newest Codex verdict read this head"
# The newest verdict is the one carried, so a blocking one never is, whatever gate passed at its
# head before it was posted (a head reviewed twice, its second run cancelled). Blocking is the
# banner post_feedback writes as the line after its heading and the blank line under it (line 5),
# never the banner's words quoted in a passing verdict's prose.
case "$(sed -n '5p' <<<"$previous")" in '**Blocking —'*) fresh "the newest Codex verdict, at ${prev_sha:0:7}, is blocking" ;; esac

err="$(mktemp)"
trap 'rm -f "$err"' EXIT
attempt=1
until gate="$(gh api "repos/$GITHUB_REPOSITORY/commits/$prev_sha/check-runs?check_name=review_gate&per_page=100" \
    --jq '[.check_runs[] | select(.app.slug == "github-actions" and any(.pull_requests[]; .number == '"$PR_NUMBER"')
                            and .status == "completed" and (.conclusion != "cancelled" and .conclusion != "skipped"))]
          | max_by(.completed_at) | .conclusion // "none"' 2>"$err")"; do
  if [ "$attempt" -ge "$GH_ATTEMPTS" ]; then
    log "::error::could not read review_gate at ${prev_sha:0:7} after $GH_ATTEMPTS attempts, so whether its verdict passed is unknown; re-run the job: $(head -n 1 "$err")"
    exit 1
  fi
  log "could not read review_gate at ${prev_sha:0:7} (attempt $attempt of $GH_ATTEMPTS), retrying in $(( GH_BACKOFF * attempt ))s: $(head -n 1 "$err")"
  sleep "$(( GH_BACKOFF * attempt ))"
  attempt=$(( attempt + 1 ))
done
[ "$gate" = success ] || fresh "review_gate at ${prev_sha:0:7}, the head the newest verdict read, concluded ${gate:-nothing}, not success"

# The job's checkout is one commit deep, and an ancestry or a merge base is read across history: a
# shallow repository is deepened whole (the checkout's blob filter keeps that to commits and trees).
deepen=""
[ "$(git rev-parse --is-shallow-repository 2>/dev/null)" != true ] || deepen=--unshallow
if ! out="$(git fetch --no-tags --quiet ${deepen:+"$deepen"} "$REMOTE" "$prev_sha" "$HEAD_SHA" "$BASE_SHA" 2>&1)"; then
  fresh "could not fetch ${prev_sha:0:7}, ${HEAD_SHA:0:7} and ${BASE_SHA:0:7}: $(head -n 1 <<<"$out")"
fi
git merge-base --is-ancestor "$prev_sha" "$HEAD_SHA" 2>/dev/null \
  || fresh "${prev_sha:0:7}, the head the newest verdict read, is not an ancestor of ${HEAD_SHA:0:7}"

commits="$(git rev-list "$HEAD_SHA" --not "$prev_sha" "$BASE_SHA" 2>/dev/null)" || fresh "git could not list the commits since ${prev_sha:0:7}"
[ -n "$commits" ] || fresh "${HEAD_SHA:0:7} adds no commit to ${prev_sha:0:7} that the base lacks"
while read -r commit; do
  parents="$(git rev-list --parents -n 1 "$commit" 2>/dev/null)" || fresh "git could not read ${commit:0:7}"
  read -r _ first second extra <<<"$parents"
  [ -n "${second:-}" ] && [ -z "${extra:-}" ] || fresh "${commit:0:7} is a commit of the PR's own, not a merge of the base"
  git merge-base --is-ancestor "$second" "$BASE_SHA" 2>/dev/null \
    || fresh "${commit:0:7} merges ${second:0:7}, which the base does not have"
  tree="$(git merge-tree --write-tree "$first" "$second" 2>/dev/null | head -n 1)" \
    || fresh "${commit:0:7} merges ${second:0:7} with a conflict, so its resolution is the PR's own"
  [ "$tree" = "$(git rev-parse "$commit^{tree}")" ] \
    || fresh "${commit:0:7} is not the tree an automatic merge of its parents makes"
done <<<"$commits"

log "${HEAD_SHA:0:7} is ${prev_sha:0:7}, whose verdict passed review_gate, with merges of the base and nothing else: the verdict is carried and the reviewer is not run"
echo "carried=true"
echo "carried_from=$prev_sha"
