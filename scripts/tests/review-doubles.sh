# What the review scripts' tests share, sourced by a path relative to the test itself:
#   . "$(dirname "${BASH_SOURCE[0]}")/review-doubles.sh"
# It is not a test: the suite runs each test it names as `scripts/tests/<name>-test.sh`, which this is
# not. The functions write under `$work`, the test's scratch directory, and read the workflow at
# `$workflow`.

# step_value <job> <step name> <key>... — the value at <key>... in that step of the workflow's job,
# fetched key by key, so a step, a job or a key the workflow no longer has is an error on stderr
# and a nonzero exit rather than an empty string.
step_value() {
  ruby -ryaml -e '
    w = YAML.load_file(ARGV.shift)
    job, name, *keys = ARGV
    step = w.fetch("jobs").fetch(job).fetch("steps").find { |s| s["name"] == name } or abort "no step #{name} in #{job}"
    print keys.reduce(step) { |v, k| v.fetch(k) }
  ' "$workflow" "$@"
}

# post_feedback_runner — writes $work/post-feedback-run.js: post_feedback's `Report Codex feedback`
# script, run out of the workflow under node with a fake GitHub client that prints the comment it
# would post. Fails, saying why, when node is missing or the script cannot be read out of the
# workflow or is empty.
post_feedback_runner() {
  command -v node >/dev/null || { echo "node is required to run post_feedback's script" >&2; return 1; }
  step_value post_feedback "Report Codex feedback" with script > "$work/post-feedback.js" || return 1
  [ -s "$work/post-feedback.js" ] || { echo "extracted an empty post_feedback script" >&2; return 1; }
  {
    echo "(async () => {"
    echo "  const context = { repo: { owner: 'samdu', repo: 'topo' }, payload: { pull_request: { number: 7 } } }"
    echo "  const github = { rest: { issues: { createComment: async (c) => { process.stdout.write(c.body) } } } }"
    cat "$work/post-feedback.js"
    echo "})().catch((e) => { console.error(e); process.exit(1) })"
  } > "$work/post-feedback-run.js"
}

# posted <verdict json> <head sha> — the comment body post_feedback posts for that verdict.
posted() {
  printf '%s' "$1" > "$work/verdict.json"
  CODEX_VERDICT_PATH="$work/verdict.json" HEAD_SHA="$2" node "$work/post-feedback-run.js"
}

# comment <login> <body> — one issue comment as the API returns it (every user typed a Bot; the scripts
# read the login alone).
comment() { jq -nc --arg login "$1" --arg body "$2" '{id: 1, user: {login: $login, type: "Bot"}, body: $body}'; }

# fake_gh <dir> — writes the fake `gh` the review scripts are run against as <dir>/gh.
fake_gh() {
  mkdir -p "$1"
  cat > "$1/gh" <<'SH'
#!/usr/bin/env bash
# Answers `gh api` from fixtures, logging every call to $FAKE_GH_LOG when it is set:
#   - `api --method POST … -f body=<text>` appends the body to $FAKE_GH_POSTS as one JSON string;
#     FAKE_GH_POST_FAIL=1 fails it.
#   - `[--paginate] <repo>/issues/<n>/comments --jq <expr>` answers from $FAKE_GH_PAGES, a file of one
#     JSON array per page, applying the expression to each page as gh does. FAKE_GH_FAIL=1 fails
#     every such read, FAKE_GH_FAIL_TIMES=<n> those among the first n calls in $FAKE_GH_LOG, and is
#     refused without that log.
#   - `<repo>/issues/<n> --jq <expr>` answers an issue whose labels are $FAKE_GH_LABELS, comma-separated
#     names. FAKE_GH_LABELS_FAIL=1 fails every one, FAKE_GH_LABELS_FAIL_ONCE=<file> the first (it
#     makes the file).
#   - `<repo>/commits/<sha>/check-runs… --jq <expr>` answers from $FAKE_CHECKS (`{check_runs: [...]}`),
#     counting its calls in $FAKE_CHECKS_COUNT. FAKE_GH_CHECKS_FAIL=1 fails every one,
#     FAKE_GH_CHECKS_FAIL_TIMES=<n> the first n.
#   - anything else is unscripted, and fails.
[ -z "${FAKE_GH_LOG:-}" ] || printf '%s\n' "$*" >> "$FAKE_GH_LOG"
if [ "${2:-}" = --method ]; then
  [ -z "${FAKE_GH_POST_FAIL:-}" ] || { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
  while [ "$#" -gt 0 ]; do
    case "$1" in -f) jq -nc --arg b "${2#body=}" '$b' >> "$FAKE_GH_POSTS"; shift 2 ;; *) shift ;; esac
  done
  echo '{"id": 99}'
  exit 0
fi
expr="" endpoint=""
while [ "$#" -gt 0 ]; do
  case "$1" in --jq) expr="$2"; shift 2 ;; repos/*) endpoint="$1"; shift ;; *) shift ;; esac
done
case "$endpoint" in
  repos/*/issues/*/comments)
    [ -z "${FAKE_GH_FAIL_TIMES:-}" ] || [ -n "${FAKE_GH_LOG:-}" ] || { echo "fake gh: FAKE_GH_FAIL_TIMES needs FAKE_GH_LOG" >&2; exit 64; }
    if [ -n "${FAKE_GH_FAIL:-}" ] || { [ -n "${FAKE_GH_FAIL_TIMES:-}" ] && [ "$(wc -l < "$FAKE_GH_LOG")" -le "$FAKE_GH_FAIL_TIMES" ]; }; then
      echo "HTTP 502: Bad Gateway" >&2; exit 1
    fi
    jq -r "$expr" < "$FAKE_GH_PAGES" ;;
  repos/*/issues/*)
    [ -z "${FAKE_GH_LABELS_FAIL:-}" ] || { echo "HTTP 504: Gateway Timeout" >&2; exit 1; }
    if [ -n "${FAKE_GH_LABELS_FAIL_ONCE:-}" ] && [ ! -e "$FAKE_GH_LABELS_FAIL_ONCE" ]; then
      : > "$FAKE_GH_LABELS_FAIL_ONCE"; echo "HTTP 502: Bad Gateway" >&2; exit 1
    fi
    jq -nc --arg l "${FAKE_GH_LABELS:-}" '{number: 7, labels: ($l | split(",") | map(select(. != "")) | map({name: .}))}' \
      | jq -r "$expr" ;;
  repos/*/commits/*/check-runs*)
    n=$(( $(cat "$FAKE_CHECKS_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE_CHECKS_COUNT"
    [ -z "${FAKE_GH_CHECKS_FAIL:-}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    [ "$n" -gt "${FAKE_GH_CHECKS_FAIL_TIMES:-0}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    jq -r "$expr" <<<"$FAKE_CHECKS" ;;
  *) echo "unscripted: $endpoint" >&2; exit 1 ;;
esac
SH
  chmod +x "$1/gh"
}
