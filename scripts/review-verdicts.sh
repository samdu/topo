#!/usr/bin/env bash
# Prints the bodies of this PR's issue comments posted by `github-actions[bot]` that begin with a
# marker, one JSON string per line, oldest first. The marker is the first argument, and the codex
# marker (`<!-- agent-review: codex -->`) when none is given, so with no argument the lines are the
# PR's Codex verdicts: scripts/review-prompt.sh reads the round and the previous verdict off them,
# and scripts/review-cap.sh the count the cap is judged on. A comment by anyone else is never
# counted, whatever it quotes. A review Codex could not finish begins
# `<!-- agent-review: codex-incomplete -->`, which the codex marker is not a prefix of, so it is
# none of these lines; scripts/review-cap.sh asks for those by that marker.
#
#   PR_NUMBER=143 GITHUB_REPOSITORY=samdu/topo scripts/review-verdicts.sh [marker]
#
# Read through `gh api` by scripts/review-lib.sh's `review_gh`, tried REVIEW_GH_ATTEMPTS times (4)
# with a linear backoff of REVIEW_GH_BACKOFF seconds (5, then 10, then 15). A `gh` that still fails
# exits 1 with an `::error::` and prints nothing, because a guessed count is a review under the
# wrong rule.
set -euo pipefail

: "${PR_NUMBER:?PR_NUMBER is the pull request number}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is owner/repo}"
MARKER="${1:-<!-- agent-review: codex -->}"
. "$(dirname "${BASH_SOURCE[0]}")/review-lib.sh"

log() { echo "review-verdicts: $*" >&2; }

review_gh "this PR's comments" "the review count" api --paginate "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" \
  --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"$MARKER\"))) | .body | @json"
