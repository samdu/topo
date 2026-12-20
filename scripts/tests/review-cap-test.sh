#!/usr/bin/env bash
# Holds scripts/review-cap.sh, and scripts/review-verdicts.sh under it, against the review tests'
# fake `gh` (review-doubles.sh) answering from a fixture of issue comments and the PR's labels.
# It holds that:
#   - two verdicts by github-actions[bot] carrying the codex marker is `capped=false`, and nothing
#     is posted;
#   - a comment by anyone else carrying the marker text, first line and all, is not a verdict: two
#     by the bot and one by a person is still `capped=false`;
#   - three by the bot is `capped=true`, and the cap comment is posted once, under its own marker and
#     never the codex one, at three, naming the PM's second chance;
#   - with the bot's cap comment at three already on the PR, three is `capped=true` and nothing is
#     posted, and a cap comment by anyone else does not count as said;
#   - with the `second-chance` label, three and four are `capped=false` and five is `capped=true`,
#     with a cap comment at five posted beside the one at three, saying the second chance is spent;
#     and six is capped too, so no grant reaches a sixth round;
#   - a review Codex could not finish (`<!-- agent-review: codex-incomplete -->`) is no verdict: two
#     verdicts and any number of incomplete reviews is `capped=false`; given HEAD_SHA, one incomplete
#     review of that head is `capped=false` and two are `capped=true`, with one comment posted under
#     the cap's marker naming the head (`<!-- topo-review-stalled-at: <sha> -->`) and none when the
#     bot has posted it already; incomplete reviews of other heads do not count against this one;
#   - a cap comment that cannot be posted, comments that cannot be read, and labels that cannot be
#     read after the retries each exit nonzero with no `capped` line and an `::error::` on stderr, so
#     the step fails and nothing reads the cap; a label read that fails once is tried again.
#
#   scripts/tests/review-cap-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../review-cap.sh"

work="$(mktemp -d -t review-cap-test)"
trap 'rm -rf "$work"' EXIT

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/review-doubles.sh"

MARKER='<!-- agent-review: codex -->'
CAP_MARKER='<!-- topo-review-cap -->'

fake_gh "$work/bin"

# verdict <round> — the bot's codex verdict for that round.
verdict() { comment 'github-actions[bot]' "$MARKER
<!-- agent-review-sha: $(printf '%040d' "$1") -->
### Codex review

Round $1."; }

# page <file> <comment json>... — one page of comments.
page() { local f="$1"; shift; { echo "["; local first=1 c; for c in "$@"; do [ "$first" = 1 ] || echo ","; first=0; echo "$c"; done; echo "]"; } > "$f"; }

# run <case> <pages> [VAR=value ...] — stdout, stderr, status and posts land in $work/<case>.*.
run() {
  local name="$1" pages="$2"; shift 2
  : > "$work/$name.posts"
  env PATH="$work/bin:$PATH" FAKE_GH_PAGES="$pages" FAKE_GH_POSTS="$work/$name.posts" \
    PR_NUMBER=7 GITHUB_REPOSITORY=samdu/topo REVIEW_GH_BACKOFF=0 "$@" \
    "$script" > "$work/$name.out" 2> "$work/$name.err"
  echo "$?" > "$work/$name.status"
}

# expect <case> <capped> <posts> — exited 0, printed exactly `capped=<capped>`, posted <posts> times.
expect() {
  local name="$1" capped="$2" posts="$3" got
  got="$(grep -c . "$work/$name.posts")"
  if [ "$(cat "$work/$name.status")" != 0 ]; then
    fail "$name: exited $(cat "$work/$name.status"): $(cat "$work/$name.err")"
  elif [ "$(cat "$work/$name.out")" != "capped=$capped" ]; then
    fail "$name: printed '$(cat "$work/$name.out")', not capped=$capped"
  elif [ "$got" != "$posts" ]; then
    fail "$name: posted $got cap comments, not $posts"
  else
    ok "$name: capped=$capped, $posts cap comment(s) posted"
  fi
}

# expect_error <case> <pattern> — exited nonzero, printed nothing, said why.
expect_error() {
  local name="$1" pattern="$2"
  if [ "$(cat "$work/$name.status")" = 0 ]; then
    fail "$name: exited 0"
  elif [ -s "$work/$name.out" ]; then
    fail "$name: printed '$(cat "$work/$name.out")' on a failure"
  elif ! grep -q -- "::error::.*$pattern" "$work/$name.err"; then
    fail "$name: stderr does not say why: $(cat "$work/$name.err")"
  else
    ok "$name: failed with no capped line, and said why"
  fi
}

# verdicts <file> <n> [comment json]... — a page of verdicts 1..n, then the comments given.
verdicts() { local f="$1" n="$2" i; shift 2; local all=(); for i in $(seq 1 "$n"); do all+=("$(verdict "$i")"); done; page "$f" "${all[@]}" "$@"; }
capsaid() { comment 'github-actions[bot]' "$CAP_MARKER
<!-- topo-review-cap-at: $1 -->
### Review cap reached"; }

verdicts "$work/two.json" 2
run two "$work/two.json"
expect two false 0

verdicts "$work/two-and-a-person.json" 2 "$(comment samdu "$MARKER
Quoting the marker by hand.")"
run two-and-a-person "$work/two-and-a-person.json"
expect two-and-a-person false 0

page "$work/three.json" "$(verdict 1)" "$(comment samdu "Pushed the fixes.")" "$(verdict 2)" "$(verdict 3)"
run three "$work/three.json"
expect three true 1
posted="$(jq -r . "$work/three.posts" 2>/dev/null)"
if [ "$(head -n 1 <<<"$posted")" = "$CAP_MARKER" ] && [ "$(sed -n 2p <<<"$posted")" = "<!-- topo-review-cap-at: 3 -->" ] \
  && ! grep -qF -- "$MARKER" <<<"$posted" && grep -q "3 Codex verdicts, and the cap is 3" <<<"$posted" \
  && grep -q "second-chance" <<<"$posted"; then
  ok "three: the cap comment opens with its own marker and the cap it was posted at, never the codex one, and names the count and the PM's ruling"
else
  fail "three: the cap comment is not as it should be: $posted"
fi

verdicts "$work/three-said.json" 3 "$(capsaid 3)"
run three-said "$work/three-said.json"
expect three-said true 0

verdicts "$work/three-said-by-a-person.json" 3 "$(comment samdu "$CAP_MARKER
<!-- topo-review-cap-at: 3 -->
not the bot")"
run three-said-by-a-person "$work/three-said-by-a-person.json"
expect three-said-by-a-person true 1

run granted-three "$work/three-said.json" FAKE_GH_LABELS=automerge,second-chance
expect granted-three false 0

verdicts "$work/granted-four.json" 4 "$(capsaid 3)"
run granted-four "$work/granted-four.json" FAKE_GH_LABELS=second-chance
expect granted-four false 0

verdicts "$work/granted-five.json" 5 "$(capsaid 3)"
run granted-five "$work/granted-five.json" FAKE_GH_LABELS=second-chance
expect granted-five true 1
posted="$(jq -r . "$work/granted-five.posts" 2>/dev/null)"
if [ "$(sed -n 2p <<<"$posted")" = "<!-- topo-review-cap-at: 5 -->" ] && grep -q "the cap is 5" <<<"$posted" \
  && grep -q "second chance is spent" <<<"$posted"; then
  ok "granted-five: the cap comment is posted again at five, and says the second chance is spent"
else
  fail "granted-five: the cap comment is not as it should be: $posted"
fi

verdicts "$work/granted-five-said.json" 5 "$(capsaid 3)" "$(capsaid 5)"
run granted-five-said "$work/granted-five-said.json" FAKE_GH_LABELS=second-chance
expect granted-five-said true 0

verdicts "$work/granted-six.json" 6 "$(capsaid 3)" "$(capsaid 5)"
run granted-six "$work/granted-six.json" FAKE_GH_LABELS=second-chance
expect granted-six true 0

run ungranted-five "$work/granted-five-said.json" FAKE_GH_LABELS=automerge
expect ungranted-five true 0

# incomplete <sha digit> — the bot's incomplete review of that head.
INCOMPLETE='<!-- agent-review: codex-incomplete -->'
incomplete() { comment 'github-actions[bot]' "$INCOMPLETE
<!-- agent-review-sha: $(printf '%040d' "$1") -->
### Codex review incomplete"; }
H="$(printf '%040d' 9)"

verdicts "$work/two-and-incompletes.json" 2 "$(incomplete 3)" "$(incomplete 4)" "$(incomplete 5)"
run two-and-incompletes "$work/two-and-incompletes.json"
expect two-and-incompletes false 0

verdicts "$work/stall-one.json" 2 "$(incomplete 9)" "$(incomplete 8)"
run stall-one "$work/stall-one.json" HEAD_SHA="$H"
expect stall-one false 0

verdicts "$work/stall-two.json" 1 "$(incomplete 9)" "$(incomplete 8)" "$(incomplete 9)"
run stall-two "$work/stall-two.json" HEAD_SHA="$H"
expect stall-two true 1
posted="$(jq -r . "$work/stall-two.posts" 2>/dev/null)"
if [ "$(head -n 1 <<<"$posted")" = "$CAP_MARKER" ] && [ "$(sed -n 2p <<<"$posted")" = "<!-- topo-review-stalled-at: $H -->" ] \
  && ! grep -qF -- "$MARKER" <<<"$posted" && grep -q "could not finish a review of 0000000 2 times" <<<"$posted" \
  && grep -q "No round was counted" <<<"$posted"; then
  ok "stall-two: the notice opens with the cap's marker and the head, never the codex one, and says no round was counted"
else
  fail "stall-two: the notice is not as it should be: $posted"
fi

verdicts "$work/stall-said.json" 1 "$(incomplete 9)" "$(incomplete 9)" "$(comment 'github-actions[bot]' "$CAP_MARKER
<!-- topo-review-stalled-at: $H -->
### Codex could not finish this head")"
run stall-said "$work/stall-said.json" HEAD_SHA="$H"
expect stall-said true 0

run stall-other-head "$work/stall-two.json" HEAD_SHA="$(printf '%040d' 8)"
expect stall-other-head false 0

run stall-no-head "$work/stall-two.json"
expect stall-no-head false 0

run post-fails "$work/three.json" FAKE_GH_POST_FAIL=1
expect_error post-fails "could not post the review-cap comment.*HTTP 403"

run read-fails "$work/three.json" FAKE_GH_FAIL=1
expect_error read-fails "could not read this PR's comments after 4 attempts.*HTTP 502"

run labels-fail "$work/two.json" FAKE_GH_LABELS_FAIL=1
expect_error labels-fail "could not read this PR's labels after 4 attempts.*HTTP 504"

run labels-retried "$work/granted-four.json" FAKE_GH_LABELS=second-chance FAKE_GH_LABELS_FAIL_ONCE="$work/labels-once"
expect labels-retried false 0

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
