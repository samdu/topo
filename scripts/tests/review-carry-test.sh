#!/usr/bin/env bash
# Holds scripts/review-carry.sh against a scratch repository and a fake `gh` answering the PR's
# comments and review_gate's check runs from fixtures. The repository is a PR whose head P was
# reviewed, a base that moved on twice after it, and heads made from P in each way that matters.
# It holds that:
#   - P with one clean merge of the base, or two, carries the newest verdict: `carried=true` and
#     `carried_from=` P;
#   - no verdict, a newest verdict with no SHA marker, one that read this very head, and one whose
#     head's newest completed review_gate is not `success` (failure, none, or a success older than
#     a failure) are each `carried=false`; a cancelled or skipped gate after a success is no
#     judgement and the success stands;
#   - a commit of the PR's own after the merge, a merge whose conflict was resolved by hand, a
#     clean merge with a change of its own folded in, a merge of a branch the base does not have,
#     and a head the verdict's head is not an ancestor of are each `carried=false`, with the reason
#     on stderr;
#   - a verdict read or a check read that fails after its retries exits 1 and prints nothing.
#
#   scripts/tests/review-carry-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../review-carry.sh"
workflow="${WORKFLOW:-$here/../../.github/workflows/pr-validate.yaml}"
. "$here/lib.sh"
command -v node >/dev/null || { echo "node is required to run post_feedback's script" >&2; exit 2; }
command -v ruby >/dev/null || { echo "ruby is required to read post_feedback's script out of the workflow" >&2; exit 2; }

work="$(mktemp -d "${TMPDIR:-/tmp}/review-carry-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# The verdicts are the comments post_feedback's own script writes, run out of the workflow, so the
# banner the carry reads is the one the formatter puts there.
ruby -ryaml -e '
  w = YAML.load_file(ARGV[0])
  step = w.fetch("jobs").fetch("post_feedback").fetch("steps").find { |s| s["name"] == "Report Codex feedback" } or abort "no step Report Codex feedback in post_feedback"
  print step.fetch("with").fetch("script")
' "$workflow" > "$work/post-feedback.js" || exit 2
{
  echo "(async () => {"
  echo "  const context = { repo: { owner: 'samdu', repo: 'topo' }, payload: { pull_request: { number: 7 } } }"
  echo "  const github = { rest: { issues: { createComment: async (c) => { process.stdout.write(c.body) } } } }"
  cat "$work/post-feedback.js"
  echo "})().catch((e) => { console.error(e); process.exit(1) })"
} > "$work/post-feedback-run.js"
posted() {  # posted <verdict json> <head sha>: the comment body post_feedback posts for that verdict
  printf '%s' "$1" > "$work/verdict.json"
  CODEX_VERDICT_PATH="$work/verdict.json" HEAD_SHA="$2" node "$work/post-feedback-run.js"
}

git_() { git -C "$work/src" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null "$@"; }
commit() {  # commit <file> <text> <message>
  printf '%s\n' "$2" > "$work/src/$1"; git_ add -A; git_ commit -qm "$3"; git_ rev-parse HEAD
}

mkdir -p "$work/src"
git -C "$work/src" init -q -b main
git_ config uploadpack.allowAnySHA1InWant true
printf 'one\ntwo\nthree\n' > "$work/src/shared.txt"
B0="$(commit base.txt base "base")"
git_ checkout -q -b pr
P="$(commit pr.txt pr "the PR")"
git_ checkout -q main
B1="$(commit main.txt main "main moves on")"
B2="$(commit main2.txt main2 "main moves on again")"

# One clean merge of the base, and a second on top of it.
git_ checkout -q -b merged "$P"; git_ merge -q --no-edit "$B1"; M1="$(git_ rev-parse HEAD)"
git_ merge -q --no-edit "$B2"; M2="$(git_ rev-parse HEAD)"
# A commit of the PR's own after the merge.
git_ checkout -q -b own "$M1"; OWN="$(commit pr.txt "pr, changed" "a fix")"
# A clean merge with a change folded into it.
git_ checkout -q -b evil "$P"; git_ merge -q --no-edit --no-commit "$B1"
printf 'smuggled\n' > "$work/src/pr.txt"; git_ add -A; git_ commit -qm "merge, and more"; EVIL="$(git_ rev-parse HEAD)"
# A merge whose conflict was resolved by hand: the base and the PR change one line.
git_ checkout -q -b base-conflict main; BC="$(commit shared.txt "one
TWO from main
three" "main edits shared")"
git_ checkout -q -b pr-conflict "$P"; PC="$(commit shared.txt "one
two from the PR
three" "the PR edits shared")"
git_ merge -q --no-edit "$BC" >/dev/null 2>&1
printf 'one\nresolved\nthree\n' > "$work/src/shared.txt"; git_ add -A; git_ commit -qm "resolved"; CONFLICT="$(git_ rev-parse HEAD)"
# A merge of a branch the base does not have.
git_ checkout -q -b side "$B0"; SIDE="$(commit side.txt side "a side branch")"
git_ checkout -q -b merged-side "$P"; git_ merge -q --no-edit "$SIDE"; MSIDE="$(git_ rev-parse HEAD)"
# A head P is not an ancestor of.
git_ checkout -q -b rewritten "$B0"; REWRITTEN="$(commit pr.txt "pr, rewritten" "rewritten")"

# Where the script runs: a clone of nothing, as the review_cap job's sparse checkout has none of these.
git init -q "$work/run"
git -C "$work/run" remote add origin "$work/src"

mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
# `gh api [--paginate] <endpoint> --jq <expr>`: the PR's comments from $FAKE_COMMENTS (one JSON
# array), a commit's check runs from $FAKE_CHECKS (`{check_runs: [...]}`), the expression applied by
# jq. FAKE_GH_COMMENTS_FAIL=1 and FAKE_GH_CHECKS_FAIL=1 fail those reads.
expr="" endpoint=""
while [ "$#" -gt 0 ]; do
  case "$1" in --jq) expr="$2"; shift 2 ;; repos/*) endpoint="$1"; shift ;; *) shift ;; esac
done
case "$endpoint" in
  */comments)
    [ -z "${FAKE_GH_COMMENTS_FAIL:-}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    jq -r "$expr" <<<"$FAKE_COMMENTS" ;;
  */check-runs*)
    n=$(( $(cat "$FAKE_CHECKS_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE_CHECKS_COUNT"
    [ -z "${FAKE_GH_CHECKS_FAIL:-}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    [ "$n" -gt "${FAKE_GH_CHECKS_FAIL_TIMES:-0}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    jq -r "$expr" <<<"$FAKE_CHECKS" ;;
  *) echo "unscripted: $endpoint" >&2; exit 1 ;;
esac
SH
chmod +x "$work/bin/gh"

verdict() {  # verdict <sha or empty> [blocking] [summary]: a Codex verdict comment as post_feedback posts it
  local body
  if [ -z "$1" ]; then
    body="<!-- agent-review: codex -->"$'\n'"### Codex review"$'\n\nLooks right.'
  else
    body="$(posted "$(jq -nc --argjson b "$([ -n "${2:-}" ] && echo true || echo false)" --arg s "${3:-Looks right.}" \
      '{blocking: $b, codex_blocking: $b, summary: $s, findings: (if $b then ["Apps/Client/A.swift:1 — a finding"] else [] end)}')" "$1")" || exit 2
  fi
  jq -nc --arg b "$body" '{user: {login: "github-actions[bot]"}, body: $b}'
}
gate() {  # gate <conclusion>:<completed_at>[/<app slug>[/<PR number>]] ...
  local runs="[]" c conclusion at app pr
  for c in "$@"; do
    conclusion="${c%%:*}"
    IFS=/ read -r at app pr <<<"${c#*:}"
    runs="$(jq -c --arg c "$conclusion" --arg t "$at" --arg a "${app:-github-actions}" --argjson n "${pr:-7}" \
      '. + [{status: "completed", conclusion: $c, completed_at: $t, app: {slug: $a}, pull_requests: [{number: $n}]}]' <<<"$runs")"
  done
  jq -c '{check_runs: .}' <<<"$runs"
}

run() {  # run <head> [base]; sets out, err, code
  out="$(cd "$work/run" && PATH="$work/bin:$PATH" PR_NUMBER=7 GITHUB_REPOSITORY=samdu/topo HEAD_SHA="$1" BASE_SHA="${2:-$B2}" \
    REVIEW_GH_ATTEMPTS=2 REVIEW_GH_BACKOFF=0 "$script" 2>"$work/err")"
  code=$?
  err="$(cat "$work/err")"
}

FAKE_COMMENTS="[$(verdict "$P")]"
FAKE_CHECKS="$(gate success:2026-12-01T10:00:00Z)"
FAKE_CHECKS_COUNT="$work/checks-count"
export FAKE_COMMENTS FAKE_CHECKS FAKE_CHECKS_COUNT

run "$M1"
is "one clean merge of the base carries" "$out" "carried=true
carried_from=$P"
run "$M2"
is "two clean merges of the base carry" "$out" "carried=true
carried_from=$P"

# The conflict's base is main with the line it edits, so that its merge is a merge of the base.
for c in "own:$OWN:$B2:a commit of the PR's own" "evil:$EVIL:$B2:not the tree an automatic merge" \
         "conflict:$CONFLICT:$BC:with a conflict" "side:$MSIDE:$B2:which the base does not have" \
         "rewritten:$REWRITTEN:$B2:is not an ancestor"; do
  IFS=: read -r name head base why <<<"$c"
  run "$head" "$base"
  is "$name is not carried" "$out" "carried=false"
  case "$err" in *"$why"*) ok "$name says why" ;; *) fail "$name: stderr '$err' does not say '$why'" ;; esac
done

FAKE_COMMENTS="[]" run "$M1"; is "no verdict is not carried" "$out" "carried=false"
FAKE_COMMENTS="[$(verdict "")]" run "$M1"; is "a verdict naming no head is not carried" "$out" "carried=false"
FAKE_COMMENTS="[$(verdict "$P"),$(verdict "$M1")]" run "$M1"; is "a verdict that read this head is not carried" "$out" "carried=false"
FAKE_COMMENTS="[$(jq -nc --arg b "<!-- agent-review: codex -->"$'\n'"<!-- agent-review-sha: $P -->" '{user: {login: "samdu"}, body: $b}')]" run "$M1"
is "a verdict posted by anyone but the bot is no verdict" "$out" "carried=false"

FAKE_CHECKS="$(gate failure:2026-12-01T10:00:00Z)" run "$M1"; is "a blocking gate is not carried" "$out" "carried=false"
FAKE_COMMENTS="[$(verdict "$P"),$(verdict "$P" blocking)]" run "$M1"
is "a blocking newest verdict is not carried over an earlier gate's success" "$out" "carried=false"
case "$err" in *"is blocking"*) ok "a blocking verdict says why" ;; *) fail "a blocking verdict: stderr '$err'" ;; esac
FAKE_COMMENTS="[$(verdict "$P" "" 'The earlier **Blocking — banner'"'"'s findings are now fixed.')]" run "$M1"
is "a passing verdict quoting the banner in its prose carries" "$out" "carried=true
carried_from=$P"
FAKE_CHECKS="$(gate success:2026-12-01T10:00:00Z failure:2026-12-01T11:00:00Z/some-other-app)" run "$M1"
is "another app's check named review_gate is not the gate" "$out" "carried=true
carried_from=$P"
FAKE_CHECKS="$(gate success:2026-12-01T10:00:00Z/other-app)" run "$M1"; is "another app's success is not the gate's" "$out" "carried=false"
FAKE_CHECKS="$(gate success:2026-12-01T10:00:00Z/github-actions/9)" run "$M1"; is "another PR's gate at the head is not this PR's" "$out" "carried=false"
FAKE_CHECKS="$(gate)" run "$M1"; is "no gate is not carried" "$out" "carried=false"
FAKE_CHECKS="$(gate success:2026-12-01T10:00:00Z failure:2026-12-01T11:00:00Z)" run "$M1"
is "a success older than a failure is not carried" "$out" "carried=false"
FAKE_CHECKS="$(gate success:2026-12-01T10:00:00Z cancelled:2026-12-01T11:00:00Z skipped:2026-12-01T12:00:00Z)" run "$M1"
is "a cancelled or skipped gate after a success leaves it standing" "$out" "carried=true
carried_from=$P"

FAKE_GH_COMMENTS_FAIL=1 run "$M1"
is "a verdict read that fails exits 1" "$code" 1
is "a verdict read that fails prints nothing" "$out" ""
rm -f "$FAKE_CHECKS_COUNT"; FAKE_GH_CHECKS_FAIL_TIMES=1 run "$M1"
is "a check read that fails once and then answers carries" "$out" "carried=true
carried_from=$P"
is "a check read that fails once is asked twice" "$(cat "$FAKE_CHECKS_COUNT")" 2
rm -f "$FAKE_CHECKS_COUNT"; FAKE_GH_CHECKS_FAIL=1 run "$M1"
is "a check read that fails is asked REVIEW_GH_ATTEMPTS times" "$(cat "$FAKE_CHECKS_COUNT")" 2
is "a check read that fails exits 1" "$code" 1
is "a check read that fails prints nothing" "$out" ""
case "$err" in *"::error::"*) ok "a check read that fails says so as an error" ;; *) fail "no ::error:: in '$err'" ;; esac

# A remote git cannot fetch from is no carry, said, and no failure of the step: in a clone that
# has none of the commits yet, since git asks no remote for commits it already has.
git init -q "$work/run-empty"
out="$(cd "$work/run-empty" && PATH="$work/bin:$PATH" PR_NUMBER=7 GITHUB_REPOSITORY=samdu/topo HEAD_SHA="$M1" BASE_SHA="$B2" \
  REVIEW_REMOTE="$work/nowhere" REVIEW_GH_ATTEMPTS=2 REVIEW_GH_BACKOFF=0 "$script" 2>"$work/err")"
code=$?; err="$(cat "$work/err")"
is "an unreachable remote exits 0" "$code" 0
is "an unreachable remote is not carried" "$out" "carried=false"
case "$err" in *"could not fetch"*) ok "an unreachable remote says so" ;; *) fail "an unreachable remote: stderr '$err'" ;; esac

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "all passed"
