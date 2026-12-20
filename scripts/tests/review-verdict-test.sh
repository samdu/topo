#!/usr/bin/env bash
# Runs the review path's own shell out of .github/workflows/pr-validate.yaml — the `codex` job's
# `Sanitise the verdict` step and `review_gate`'s `Enforce the review verdict` step, extracted by
# step name rather than copied, so a break in the workflow's snippets turns this red — against
# fake verdicts carrying a fake secret's value. It holds that no secret value survives into the
# file that is uploaded, that sanitising changes nothing the gate decides, and that every way the
# file can be absent or unusable fails closed, that the review's transcript (`Seal the review's
# transcript`) is uploaded encrypted and holds no secret value either, and that the review cap holds the merge with the cap
# as its reason. No network, no runner, no real secret: every value
# here is invented. A review Codex could not finish (`complete: false`) holds the merge, blocking or
# not, and a verdict without the field gates as a complete one.
#
#   scripts/tests/review-verdict-test.sh
#   WORKFLOW=/path/to/other/pr-validate.yaml scripts/tests/review-verdict-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="${WORKFLOW:-$here/../../.github/workflows/pr-validate.yaml}"
[ -f "$workflow" ] || { echo "no workflow at $workflow" >&2; exit 2; }

work="$(mktemp -d -t review-verdict-test)"
trap 'rm -rf "$work"' EXIT

# The values the fake secrets hold. Invented strings, long enough that nothing else in a verdict
# can contain one by accident.
FAKE_AUTH='fake-codex-auth-7f3a9c11'
FAKE_TS_SECRET='fake-tailscale-secret-2b4d8e60'
# A login as it is kept, a file of tokens, and the one token of it the CLI rotated.
FAKE_TOKEN='fake-refresh-token-5c1e77d20b'
FAKE_LOGIN="{\"auth_mode\": \"chatgpt\", \"tokens\": {\"refresh_token\": \"$FAKE_TOKEN\"}}"
FAKE_ROTATED='fake-rotated-token-e04b9a6f31'
mkdir -p "$work/codex-home"
echo "{\"tokens\": {\"refresh_token\": \"$FAKE_ROTATED\"}}" > "$work/codex-home/auth.json"

# extract <step name> — the dedented body of that step's `run: |` block, by indentation.
extract() {
  python3 - "$workflow" "$1" <<'PY'
import sys

path, name = sys.argv[1:3]
lines = open(path).read().split("\n")

start = indent = None
for i, line in enumerate(lines):
    if line.strip() == "- name: " + name:
        start, indent = i, len(line) - len(line.lstrip())
        break
if start is None:
    sys.exit("no step named %r in %s" % (name, path))

body = []
for line in lines[start + 1:]:
    if line.strip() and len(line) - len(line.lstrip()) <= indent:
        break
    body.append(line)

run = run_indent = None
for j, line in enumerate(body):
    if line.strip() == "run: |":
        run, run_indent = j, len(line) - len(line.lstrip())
        break
if run is None:
    sys.exit("step %r has no `run: |` block" % name)

out = []
for line in body[run + 1:]:
    if line.strip() and len(line) - len(line.lstrip()) <= run_indent:
        break
    out.append(line[run_indent + 2:] if line.strip() else "")
sys.stdout.write("\n".join(out).rstrip() + "\n")
PY
}

extract "Sanitise the verdict" > "$work/sanitise.sh" || exit 2
extract "Seal the review's transcript" > "$work/seal.sh" || exit 2
extract "Enforce the review verdict" > "$work/gate.sh" || exit 2
extract "Assert a verdict was produced and delivered" > "$work/reviewer-ran.sh" || exit 2
[ -s "$work/sanitise.sh" ] && [ -s "$work/gate.sh" ] && [ -s "$work/reviewer-ran.sh" ] || { echo "extracted an empty snippet" >&2; exit 2; }

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/review-doubles.sh"

# sanitise <case> <scoped file> — runs the sanitise snippet with the fake secrets in the
# environment, leaving the verdict at $work/<case>/verdict.json and has_verdict in $has_verdict.
sanitise() {
  local name="$1" scoped="$2"
  rm -rf "${work:?}/$name"
  (cd "$here/../.." && CODEX_AUTH_JSON="${LOGIN:-$FAKE_AUTH}" \
  CODEX_HOME="$work/codex-home" \
  TS_OAUTH_CLIENT_ID='' \
  TS_OAUTH_SECRET="$FAKE_TS_SECRET" \
  GITHUB_TOKEN='' \
  SCOPED_PATH="$scoped" \
  VERDICT_OUT="$work/$name/verdict.json" \
  GITHUB_OUTPUT="$work/$name.output" \
    bash "$work/sanitise.sh") > "$work/$name.log" 2>&1
  local status=$?
  if [ "$status" != 0 ]; then
    fail "$name: the sanitise step exited $status"
    sed 's/^/    | /' "$work/$name.log"
    return 1
  fi
  has_verdict="$(sed -n 's/^has_verdict=//p' "$work/$name.output" | tail -1)"
  return 0
}

# read_outputs <file> — parses a GITHUB_OUTPUT file the way the runner does: `name=value` on
# one line, or `name<<DELIM` opening a block that runs to the line that is exactly DELIM, and
# nothing else. Leaves the values in $gate_state and $gate_summary; fails on a line the runner
# would refuse (which is how `summary=` with a newline in it, or a block whose delimiter the
# summary itself contains, failed the step on the runner).
read_outputs() {
  local file="$1" line delim
  gate_state="" gate_summary=""
  exec 3< "$file"
  while IFS= read -r line <&3; do
    case "$line" in
      state=*) gate_state="${line#state=}" ;;
      summary\<\<*)
        delim="${line#summary<<}"
        gate_summary=""
        while IFS= read -r line <&3; do
          [ "$line" = "$delim" ] && break
          gate_summary="${gate_summary}${line}"$'\n'
        done
        [ "$line" = "$delim" ] || { exec 3<&-; echo "unterminated summary block" >&2; return 1; }
        gate_summary="${gate_summary%$'\n'}"
        ;;
      *) exec 3<&-; echo "line the runner would refuse: $line" >&2; return 1 ;;
    esac
  done
  exec 3<&-
}

# No verdict is never a pass: with the reviewer job anything but success, review_gate is red
# whatever reviewer_ran concluded, since it is the check branch protection reads. A passing
# verdict the job uploaded before it failed opens nothing either.
no_verdict() {
  local codex precheck uploaded has file
  for codex in failure cancelled skipped ""; do
    for precheck in failure success skipped; do
      for uploaded in none passing; do
        has="" file="$work/absent.json"
        [ "$uploaded" = none ] || { has=true; file="$work/passing-scoped.json"; }
        if PRECHECK_RESULT="$precheck" CODEX_RESULT="$codex" HAS_VERDICT="$has" VERDICT_FILE="$file" CAPPED=false \
             GITHUB_OUTPUT="$work/no-verdict.gate-output" bash "$work/gate.sh" > "$work/no-verdict.gate.log" 2>&1; then
          fail "no verdict (codex ${codex:-empty}, reviewer_ran $precheck, uploaded $uploaded): the gate passed"
        elif ! grep -q '^state=block$' "$work/no-verdict.gate-output"; then
          fail "no verdict (codex ${codex:-empty}, reviewer_ran $precheck, uploaded $uploaded): the gate did not record block"
        else
          echo "ok   no verdict (codex ${codex:-empty}, reviewer_ran $precheck, uploaded $uploaded) holds the gate red"
        fi
        : > "$work/no-verdict.gate-output"
      done
    done
  done
}

# gate <case> <has_verdict> <verdict file> <expected: pass|block> [summary] — runs the gate
# snippet as review_gate does after a successful reviewer job, leaving its state in $gate_state,
# and holds the recorded summary to the fifth argument when one is given.
gate() {
  local name="$1" flag="$2" file="$3" want="$4" got
  PRECHECK_RESULT="${PRECHECK:-success}" CODEX_RESULT="${CODEX:-success}" HAS_VERDICT="$flag" VERDICT_FILE="$file" \
  GITHUB_OUTPUT="$work/$name.gate-output" \
    bash "$work/gate.sh" > "$work/$name.gate.log" 2>&1
  local status=$?
  if ! read_outputs "$work/$name.gate-output" 2> "$work/$name.outputs.err"; then
    fail "$name: the gate wrote an output file the runner would refuse: $(cat "$work/$name.outputs.err")"
    sed 's/^/    | /' "$work/$name.gate-output"
    return 1
  fi
  if [ "$status" = 0 ]; then got=pass; else got=block; fi
  if [ "$got" != "$want" ]; then
    fail "$name: wanted the gate to $want, it exited $status ($got)"
    sed 's/^/    | /' "$work/$name.gate.log"
    return 1
  fi
  if [ "$gate_state" != "$want" ]; then
    fail "$name: the gate exited as wanted but recorded state=$gate_state for the status pane"
    return 1
  fi
  if [ $# -ge 5 ] && [ "$gate_summary" != "$5" ]; then
    fail "$name: the gate recorded a summary other than the verdict's"
    printf '    | wanted: %q\n    | got:    %q\n' "$5" "$gate_summary"
    return 1
  fi
  echo "ok   $name: gate $got"
  return 0
}

# A blocking verdict whose summary, kept finding and demoted finding each quote a secret's value,
# as a reviewer told about the status pane and reading the runner's environment could.
cat > "$work/blocking-scoped.json" <<EOF
{"blocking": true, "codex_blocking": true,
 "summary": "The run logs in with $FAKE_AUTH, which the diff prints.",
 "findings": ["Apps/Client/Ear.swift:12 leaks $FAKE_TS_SECRET on every press.",
              "Apps/Client/Voice.swift:40 drops the last sentence."],
 "demoted": ["scripts/old.sh:3 still holds $FAKE_AUTH."]}
EOF

# The same shape, not blocking, with a secret's value in the summary only.
cat > "$work/passing-scoped.json" <<EOF
{"blocking": false, "codex_blocking": false,
 "summary": "Nothing blocking. The status feed is reached with $FAKE_TS_SECRET.",
 "findings": [], "demoted": []}
EOF

# A reviewer that answered in prose: not a verdict at all, and it quotes a secret too.
printf 'I could not read the diff. The login was %s.\n' "$FAKE_AUTH" > "$work/prose-scoped.json"

if sanitise blocking "$work/blocking-scoped.json"; then
  out="$work/blocking/verdict.json"
  if grep -qF "$FAKE_AUTH" "$out" || grep -qF "$FAKE_TS_SECRET" "$out"; then
    fail "blocking-sanitised: a secret's value survived into the uploaded file"
  elif ! jq -e . "$out" >/dev/null 2>&1; then
    fail "blocking-sanitised: the sanitised verdict is not valid JSON"
  elif [ "$(jq -r '[.summary, .findings[], .demoted[]] | map(select(contains("***"))) | length' "$out")" != 3 ]; then
    fail "blocking-sanitised: expected the three text fields that quoted a secret to carry ***"
  elif [ "$(jq -r '.blocking, .codex_blocking, (.findings | length), (.demoted | length)' "$out" | tr '\n' ' ')" != "true true 2 1 " ]; then
    fail "blocking-sanitised: the structural fields changed: $(jq -c '{blocking, codex_blocking, findings, demoted}' "$out")"
  elif [ "$has_verdict" != true ]; then
    fail "blocking-sanitised: has_verdict=$has_verdict for a verdict that is valid JSON"
  else
    echo "ok   blocking-sanitised: no secret value, valid JSON, blocking and the finding split unchanged"
  fi
  gate blocking-gate-sanitised true "$out" block
  # The same decision on what the scoping step wrote, so sanitising is not what makes it block.
  gate blocking-gate-unsanitised true "$work/blocking-scoped.json" block
fi

if sanitise passing "$work/passing-scoped.json"; then
  out="$work/passing/verdict.json"
  if grep -qF "$FAKE_TS_SECRET" "$out"; then
    fail "passing-sanitised: a secret's value survived into the uploaded file"
  elif [ "$(jq -r '.blocking' "$out")" != false ] || [ "$has_verdict" != true ]; then
    fail "passing-sanitised: blocking=$(jq -r '.blocking' "$out") has_verdict=$has_verdict"
  else
    echo "ok   passing-sanitised: no secret value, still not blocking"
  fi
  gate passing-gate-sanitised true "$out" pass
  gate passing-gate-unsanitised true "$work/passing-scoped.json" pass
fi

if sanitise prose "$work/prose-scoped.json"; then
  out="$work/prose/verdict.json"
  if grep -qF "$FAKE_AUTH" "$out"; then
    fail "prose-sanitised: a secret's value survived into a verdict that was not JSON"
  elif [ "$has_verdict" != false ]; then
    fail "prose-sanitised: has_verdict=$has_verdict for an answer that is not a verdict"
  else
    echo "ok   prose-sanitised: no secret value, has_verdict false"
  fi
fi

# The transcript, sealed to a certificate made here and opened with its key: the review's own
# rollout, the first of two, without the login as it was given, as the CLI rotated it, or any other
# secret's value. Each value holds characters JSON escapes, and is in the rollout as a string and in
# a string that is itself JSON, twice over. The step fails with no rollout, so nothing is uploaded.
seal() {
  (cd "$work/seal" && RUNNER_TEMP="$work/seal" CODEX_HOME="$work/seal/codex-home" \
    CODEX_AUTH_JSON="$(cat "$work/seal/given.json")" TS_OAUTH_CLIENT_ID=$'fake-client"id\n' \
    TS_OAUTH_SECRET=$'fake-tailscale\nsecret\n' GITHUB_TOKEN='fake-github\token' bash "$work/seal.sh") > "$work/seal.log" 2>&1
}
day="$work/seal/codex-home/sessions/2026/12/12"
mkdir -p "$day" "$work/seal/.github"
ln -s "$here/.." "$work/seal/scripts"
openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=test -days 2 -keyout "$work/seal/key.pem" \
  -out "$work/seal/.github/codex-rollout.pem" 2>/dev/null
python3 - "$work/seal" "$day" <<'PY'
import json, sys

root, day = sys.argv[1:3]
given, rotated = 'fake-given-login"7f3a9c11', "fake-rotated-login\n91c0aa5e"
json.dump({"tokens": {"refresh_token": given}}, open(root + "/given.json", "w"))
json.dump({"tokens": {"access_token": rotated}}, open(root + "/codex-home/auth.json", "w"))
values = [given, rotated, 'fake-client"id', "fake-tailscale\nsecret", "fake-github\\token"]
with open(day + "/rollout-1.jsonl", "w") as f:
    for record in ({"type": "session_meta"}, {"plain": values}, {"nested": json.dumps(values)},
                   {"twice": json.dumps({"output": json.dumps(values)})}):
        f.write(json.dumps(record) + "\n")
    f.write('{"torn": "')
open(day + "/rollout-2.jsonl", "w").write('{"type": "another"}\n')
PY
if ! seal; then
  fail "seal: the step failed: $(cat "$work/seal.log")"
else
  stars='"***", "***", "***", "***", "***"'
  is "seal: the first rollout, with no secret's value, opened with the key" \
    "$(openssl cms -decrypt -binary -inform DER -in "$work/seal/rollout.cms" -inkey "$work/seal/key.pem" | jq -c \
      'if .plain then .plain elif .nested then (.nested | fromjson) elif .twice then (.twice | fromjson | .output | fromjson) else . end')" \
    "{\"type\":\"session_meta\"}"$'\n'"$(for _ in 1 2 3; do echo "[${stars//, /,}]"; done)"
  is "seal: the log counts the rollout left out" "$(cat "$work/seal.log")" "1 rollouts of agents the review started left out"
  if grep -qa session_meta "$work/seal/rollout.cms"; then fail "seal: the artifact is readable without the key"; else ok "seal: the artifact is not readable"; fi
fi
rm "$day/rollout-1.jsonl" "$day/rollout-2.jsonl"
if seal; then fail "seal: no rollout, and the step passed"; else ok "seal: no rollout fails the step"; fi

# What the workflow does with the sealed file: uploaded under the name buddybox asks for, only when
# the sealing step succeeded, and neither step able to fail the job.
setting() {  # setting <step> <want> <key>...
  local name="$1" want="$2"; shift 2
  is "$name: $*" "$(step_value codex "$name" "$@")" "$want"
}
for s in "Seal the review's transcript" "Leave the transcript for buddybox"; do
  setting "$s" true continue-on-error
  setting "$s" 2 timeout-minutes
done
leave="Leave the transcript for buddybox"
setting "$leave" "\${{ always() && steps.seal.outcome == 'success' }}" if
setting "$leave" "actions/upload-artifact@v7" uses
setting "$leave" codex-rollout with name
setting "$leave" '${{ runner.temp }}/rollout.cms' with path
setting "$leave" 14 with retention-days

# One token of the login quoted by itself, as given and as rotated, in each text field and in prose.
jq -n --arg a "$FAKE_TOKEN" --arg b "$FAKE_ROTATED" '{blocking: true, codex_blocking: true, summary: "It sends \($a) in chatgpt mode.",
  findings: ["a.sh:1 prints \($b)"], demoted: ["b.sh:2 prints \($a) and \($b)"]}' > "$work/token-scoped.json"
if LOGIN="$FAKE_LOGIN" sanitise token "$work/token-scoped.json"; then
  is "token-sanitised: one token of the login is masked, and no short string of it or anything else" "$(jq -c . "$work/token/verdict.json")" \
    '{"blocking":true,"codex_blocking":true,"summary":"It sends *** in chatgpt mode.","findings":["a.sh:1 prints ***"],"demoted":["b.sh:2 prints *** and ***"]}'
fi
echo "The token is $FAKE_TOKEN, now $FAKE_ROTATED." > "$work/token-prose-scoped.json"
if LOGIN="$FAKE_LOGIN" sanitise token-prose "$work/token-prose-scoped.json"; then
  is "token-prose-sanitised: the same in an answer that is not JSON" "$(cat "$work/token-prose/verdict.json")" "The token is ***, now ***."
fi

# Each step is given every value it takes out: a name it lacks is one that is never looked for.
for s in "Seal the review's transcript" "Sanitise the verdict"; do
  is "$s: CODEX_AUTH_JSON" "$(step_value codex "$s" env CODEX_AUTH_JSON)" '${{ secrets.CODEX_AUTH_JSON }}'
  is "$s: TS_OAUTH_CLIENT_ID" "$(step_value codex "$s" env TS_OAUTH_CLIENT_ID)" '${{ secrets.TS_OAUTH_CLIENT_ID }}'
  is "$s: TS_OAUTH_SECRET" "$(step_value codex "$s" env TS_OAUTH_SECRET)" '${{ secrets.TS_OAUTH_SECRET }}'
  is "$s: GITHUB_TOKEN" "$(step_value codex "$s" env GITHUB_TOKEN)" '${{ github.token }}'
  is "$s: CODEX_HOME" "$(step_value codex "$s" env CODEX_HOME)" '${{ runner.temp }}/codex-home'
done
is "redact: the job token as git's config holds it" \
  "$(echo '"basic eC1hY2Nlc3MtdG9rZW46ZmFrZS1qb2ItdG9rZW4="' | GITHUB_TOKEN=fake-job-token CODEX_HOME='' "$here/../review-redact.py")" '"basic ***"'
for login in missing '{"tokens": {"refresh_token": "fake-cut-'; do
  mkdir -p "$work/cut"
  [ "$login" = missing ] || printf '%s' "$login" > "$work/cut/auth.json"
  if echo '{}' | CODEX_HOME="$work/cut" "$here/../review-redact.py" --jsonl > /dev/null 2>&1; then
    fail "redact: a transcript went through with the login unreadable ($login)"
  else
    ok "redact: no transcript with the login unreadable ($login)"
  fi
done
if CODEX_AUTH_JSON='{}' "$here/../review-redact.py" --masks 2>/dev/null; then fail "login: no token to mask, and it passed"; else ok "login: no token to mask fails"; fi

# The step that writes the login registers each of its tokens as a mask of the log, and nothing shorter.
extract "Write the Codex login" > "$work/login.sh" || exit 2
mkdir -p "$work/login"
is "login: each token is masked in the log" "$(cd "$here/../.." && RUNNER_TEMP="$work/login" \
  CODEX_AUTH_JSON='{"auth_mode": "chatgpt", "tokens": {"access_token": "fake-access-token-1b7d40", "refresh_token": "fake-refresh-token-5c1e"}}' \
  bash "$work/login.sh" 2>&1)" $'::add-mask::fake-access-token-1b7d40\n::add-mask::fake-refresh-token-5c1e'

# A re-review's summary is several lines (its list of earlier findings), and one of them is the
# very line a fixed block delimiter would be, so the recorded summary has to survive both intact.
multiline=$'Nothing blocking.\nTOPO_SUMMARY_EOF\n1. Ear.swift:12 — closed by 0a38fbb.\n2. Voice.swift:40 — moot.'
jq -n --arg s "$multiline" '{blocking: false, codex_blocking: false, summary: $s, findings: [], demoted: []}' > "$work/multiline.json"
gate multiline-summary true "$work/multiline.json" pass "$multiline"

# has_verdict true and no file: the artifact never arrived, which is no verdict, not a pass.
gate no-file true "$work/absent/verdict.json" block
# has_verdict true and an empty file: the same.
: > "$work/empty.json"
gate empty-file true "$work/empty.json" block
# has_verdict false: the gate downloads nothing and fails closed, as an empty output does.
gate no-flag false "$work/blocking/verdict.json" block

# A review Codex could not finish holds the merge, blocking or not, with that as its reason; a
# complete one and one from before the field gate as before.
for b in false true; do
  printf '{"complete": false, "blocking": %s, "summary": "Did not read B.swift.", "findings": []}' "$b" > "$work/incomplete-$b.json"
  gate "incomplete-blocking-$b" true "$work/incomplete-$b.json" block "review incomplete, no round counted: Did not read B.swift." \
    && { grep -q "::error::The review is incomplete" "$work/incomplete-blocking-$b.gate.log" \
      && echo "ok   incomplete-blocking-$b: says the review is incomplete" \
      || fail "incomplete-blocking-$b: the log does not say the review is incomplete"; }
done
printf '{"complete": true, "blocking": false, "summary": "Clean.", "findings": []}' > "$work/complete.json"
gate complete-pass true "$work/complete.json" pass "Clean."
printf '{"complete": true, "blocking": true, "summary": "A finding.", "findings": ["a.swift:1 x"]}' > "$work/complete-blocking.json"
gate complete-blocking true "$work/complete-blocking.json" block "A finding."
# A `complete` that is not a boolean is no usable verdict, as the scope step reads it.
for c in '"false"' null; do
  printf '{"complete": %s, "blocking": false, "summary": "Clean.", "findings": []}' "$c" > "$work/complete-odd.json"
  gate "complete-$c" true "$work/complete-odd.json" block "reviewer returned no usable verdict"
done
no_verdict
# The review cap: no verdict, and the gate holds the merge with the cap as its reason rather than
# passing or reading as a missing verdict. A passing verdict beside it does not open the gate.
CAPPED=true gate review-cap false "$work/absent/verdict.json" block \
  "review cap reached, or this head could not be reviewed whole twice; the PM rules on it"
CAPPED=true gate review-cap-beside-a-pass true "$work/passing-scoped.json" block
CAPPED=false gate not-capped true "$work/passing-scoped.json" pass
# A carried verdict (scripts/review-carry.sh): the reviewer skipped and reviewer_ran green pass the
# gate with the carry as the summary. With the reviewer not skipped, or reviewer_ran red, the carry
# is not read, and a verdict of the run's own, a blocking one included, is what the gate enforces.
# Each through gate(), so the output file, the state and the summary are held as for any verdict.
CARRIED=true CARRIED_FROM=0123456789abcdef0123456789abcdef01234567 CAPPED=false CODEX=skipped \
  gate carried-pass false "$work/absent/verdict.json" pass "carried from 0123456: this head adds merges of main alone"
CARRIED=true CARRIED_FROM=0123456789abcdef0123456789abcdef01234567 CAPPED=false CODEX=skipped PRECHECK=failure \
  gate carried-but-reviewer-ran-red false "$work/absent/verdict.json" block
CARRIED=true CARRIED_FROM=0123456789abcdef0123456789abcdef01234567 CAPPED=false \
  gate carried-beside-a-blocking-verdict true "$work/blocking/verdict.json" block

# reviewer_ran on a carry: green once the suites passed, with the carry said; red on a red
# `test`, named, whatever the carry says, since that is why no reviewer was wanted.
ran() {  # ran <name> <test result> <want exit> <wanted in the log>
  IS_DRAFT=false SUITE_RESULTS="select=success test=$2" CAP_RESULT=success CAPPED=false CODEX_RESULT=skipped \
    FEEDBACK_RESULT=skipped CARRIED=true CARRIED_FROM=0123456789abcdef0123456789abcdef01234567 \
    expect_snippet "$3" "$1: reviewer_ran exits $3 and says so" "$4" "$work/reviewer-ran.sh"
}
ran carried-suites-green success 0 "The verdict read at 0123456 is carried"
ran carried-test-red failure 1 "the suite did not pass — test (failure)"

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed against $workflow"
  exit 1
fi
echo "all cases held against $workflow"
