#!/usr/bin/env bash
# Tests the buildbot's wrapper (`run.sh`, written out of .claude/agents/buildbot.md as the agent
# writes it): a command that is one call of validate-and-push.sh, publish-topo.sh or
# archive-upload.sh runs, so a build or a test runs only under `validate-and-push.sh --hold`, which
# holds buddybox's one validation slot for it; any other command, a bare xcodebuild or swift test,
# a chain, or a second command after a hold among them, is refused with exit 125 and nothing run.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"

doc="${DOC:-$here/../../.claude/agents/buildbot.md}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The wrapper, as the agent writes it: the lines of the BUILDBOT_RUN heredoc.
awk '/<<.BUILDBOT_RUN.$/ { on = 1; next } /^BUILDBOT_RUN$/ { done = 1; exit } on { print } END { exit !done }' "$doc" > "$work/run.sh" \
  && grep -q 'cmd.sh' "$work/run.sh" || { fail "no whole BUILDBOT_RUN heredoc in $doc"; exit 1; }

# A worktree whose scripts, and a PATH whose xcodebuild, swift and build tools, say they ran: each
# writes its name, every argument it was given in brackets, and the two variables a command here sets.
tree="$work/tree"; bin="$work/bin"; ran="$work/ran"
mkdir -p "$tree/scripts" "$bin" "$work/ota" "$work/my tree/scripts" "$work/my tree/(b)/scripts"
for f in "$tree/scripts/validate-and-push.sh" "$tree/scripts/archive-upload.sh" "$tree/scripts/build-ish.sh" \
         "$tree/scripts/fetch-phonon.sh" "$work/ota/publish-topo.sh" "$work/my tree/scripts/validate-and-push.sh" "$work/my tree/(b)/scripts/validate-and-push.sh" "$bin/xcodebuild" "$bin/swift"; do
  printf '#!/bin/sh\n{ printf %%s "%s"; printf " [%%s]" "$@"; echo " env [${TOPO_VALIDATE_SLOTS-}] [${BUILD-}]"; } >> "%s"\n' "$(basename "$f")" "$ran" > "$f"
  chmod +x "$f"
done

# runs <case> <want: run|refused> <command> [the script that ran, for run: validate-and-push.sh by default]
# A command that runs is run by the wrapper and again by bash alone in the worktree, and what the
# fakes were given must be the same both times: the wrapper hands on every argument and assignment.
runs() {
  local r="$work/run-$RANDOM$RANDOM" exit_code want=""
  if [ "$2" = run ]; then
    rm -f "$ran"; printf '%s\n' "$3" > "$work/direct.sh"
    (cd "$tree" && PATH="$bin:$PATH" PUBLISH_DIR="$work/ota" bash "$work/direct.sh" < /dev/null > /dev/null 2>&1)
    want="$(cat "$ran" 2>/dev/null)"
  fi
  mkdir "$r"; cp "$work/run.sh" "$r/run.sh"
  printf '%s\n' "$tree" > "$r/worktree"
  printf '%s\n' "$3" > "$r/cmd.sh"
  rm -f "$ran"
  PATH="$bin:$PATH" PUBLISH_DIR="$work/ota" bash "$r/run.sh" > /dev/null 2>&1
  exit_code="$(cat "$r/log.exit" 2>/dev/null || echo none)"
  case "$2" in
    run)
      if [ "$exit_code" = 0 ] && [ "$(cut -d' ' -f1 "$ran" 2>/dev/null)" = "${4:-validate-and-push.sh}" ] && [ "$(cat "$ran")" = "$want" ]; then ok "$1"
      else fail "$1: exit $exit_code, ran '$(cat "$ran" 2>/dev/null)', bash alone ran '$want', log: $(cat "$r/log" 2>/dev/null)"; fi ;;
    refused)
      if [ "$exit_code" = 125 ] && [ ! -e "$ran" ] && grep -q '^buildbot: refused' "$r/log"; then ok "$1"
      else fail "$1: exit $exit_code, ran '$(cat "$ran" 2>/dev/null)', log: $(cat "$r/log" 2>/dev/null)"; fi ;;
  esac
}

# What runs: a validation, a hold of anything, a publish and an upload.
runs "a validation" run 'scripts/validate-and-push.sh'
runs "a validation with flags" run 'scripts/validate-and-push.sh --no-push --suites others'
runs "a validation with an assignment before it" run 'TOPO_VALIDATE_SLOTS=2 scripts/validate-and-push.sh --suites "topo_unit others"'
runs "a build and a test under one hold" run "scripts/validate-and-push.sh --hold --limit 15m -- bash -c 'scripts/build-ish.sh && xcodebuild build-for-testing -project Topo.xcodeproj -scheme Topo -destination \"generic/platform=iOS Simulator\" && xcodebuild test-without-building -destination \"platform=iOS Simulator,id=\$TOPO_HOLD_UDID\"'"
runs "a hold whose command is a script" run 'scripts/validate-and-push.sh --hold --limit 15m -- bash /tmp/hold.sh'
runs "a hold of a package's tests" run "scripts/validate-and-push.sh --hold --limit 20m -- bash -c 'cd Packages/TopoCore && swift test'"
runs "a hold continued onto a second line" run "scripts/validate-and-push.sh --hold --limit 15m \\
  -- bash -c 'xcodebuild build'"
runs "a publish" run "$work/ota/publish-topo.sh --dev 922" publish-topo.sh
runs "an upload with its build number" run 'BUILD=412 scripts/archive-upload.sh --upload --voice' archive-upload.sh
runs "a validation with its output joined" run 'scripts/validate-and-push.sh 2>&1'
runs "a validation with a comment after it" run "scripts/validate-and-push.sh # the widget's PR"
runs "a hold whose script is named in quotes" run '"scripts/validate-and-push.sh" --hold -- xcodebuild build'
runs "a publish named by a quoted absolute path" run "'$work/ota/publish-topo.sh' --dev 922" publish-topo.sh
runs "a validation named by a quoted path with a space" run "'$work/my tree/scripts/validate-and-push.sh' --hold -- xcodebuild build"
runs "a validation named in ANSI-C quotes" run "\$'scripts/validate-and-push.sh' --no-push"
runs "a validation named by a quoted path holding a parenthesis" run "'$work/my tree/(b)/scripts/validate-and-push.sh' --no-push"
runs "a publish named by a quoted path through a variable" run '"$PUBLISH_DIR/publish-topo.sh" --dev 922' publish-topo.sh

# Holds whose quoting a shell reads one way and a naive reader another, each read off a heredoc as written.
cmd() { cat; }
runs "a hold naming a test, quoted by '\\''" run "$(cmd <<'CMD'
scripts/validate-and-push.sh --hold --limit 20m -- bash -c 'xcodebuild test -destination "id=$TOPO_HOLD_UDID" -only-testing:'\''TopoTests/LeaseTests/acquireClaims()'\'''
CMD
)"
runs "a hold whose command pipes inside it" run "$(cmd <<'CMD'
scripts/validate-and-push.sh --hold -- bash -c 'xcodebuild build 2>&1 | grep -E '\''error|FAILED'\'''
CMD
)"
runs "a hold whose command has a quoted semicolon" run "$(cmd <<'CMD'
scripts/validate-and-push.sh --hold -- bash -c 'scripts/build-ish.sh && sed -i "" '\''s/a/b/; s/c/d/'\'' x && xcodebuild build'
CMD
)"
runs "a hold whose command has an apostrophe" run "$(cmd <<'CMD'
scripts/validate-and-push.sh --hold --limit 20m -- bash -c 'echo it'\''s; xcodebuild test'
CMD
)"
runs "a hold in ANSI-C quotes" run "$(cmd <<'CMD'
scripts/validate-and-push.sh --hold -- bash -c $'xcodebuild build; echo it\'s'
CMD
)"

# What is refused: a build or a test outside a hold, however it is put.
runs "a bare build for testing, the action first" refused "xcodebuild build-for-testing -project Topo.xcodeproj -scheme Topo -derivedDataPath build/rec -destination 'generic/platform=iOS Simulator'"
runs "a bare build, the action last" refused "xcodebuild -scheme Topo -destination 'generic/platform=iOS Simulator' build"
runs "the build check as a chain" refused "scripts/build-ish.sh && scripts/fetch-phonon.sh \"\$HOME/Library/Caches/topo-validate/phonon\" && xcodebuild build-for-testing -project Topo.xcodeproj -scheme Topo"
runs "the guest's framework alone" refused 'scripts/build-ish.sh'
runs "two builds on two lines" refused "xcodebuild -project Topo.xcodeproj -scheme Topo build-for-testing
echo \"buildbot: step 1a exit \$?\"
xcodebuild -project Topo.xcodeproj -scheme TopoHub build"
runs "a package's tests" refused 'swift test --package-path Packages/TopoCore'
runs "a package's tests from its directory" refused 'cd Packages/TopoCore && swift test'
runs "a package's build" refused 'swift build --package-path Packages/TopoLink'
runs "a build chained after a hold, outside it" refused "scripts/validate-and-push.sh --hold --limit 15m -- scripts/build-ish.sh && xcodebuild build"
runs "a build after a validation" refused 'scripts/validate-and-push.sh; xcodebuild build'
runs "a build in a validation's arguments" refused 'scripts/validate-and-push.sh $(xcodebuild build)'
runs "a build in backquotes" refused 'scripts/validate-and-push.sh `xcodebuild build`'
runs "a build behind a pipe" refused 'scripts/validate-and-push.sh | xcodebuild build'
runs "a build in the background" refused 'xcodebuild build & scripts/validate-and-push.sh'
runs "a build in a subshell" refused '(xcodebuild build)'
runs "a build named like the script" refused 'xcodebuild build;/validate-and-push.sh'
runs "a build in an assignment" refused 'A=$(xcodebuild build) scripts/validate-and-push.sh'
runs "a build in a substitution inside double quotes" refused 'scripts/validate-and-push.sh "$(xcodebuild build)"'
runs "a build in backquotes inside double quotes" refused 'scripts/validate-and-push.sh "`xcodebuild build`"'
runs "a build between escaped quotes" refused "$(cmd <<'CMD'
scripts/validate-and-push.sh \' ; xcodebuild build ; echo \'
CMD
)"
runs "a build after a line ending in an escaped backslash" refused "$(cmd <<'CMD'
scripts/validate-and-push.sh foo\\
xcodebuild build
CMD
)"
runs "a build between comments holding apostrophes" refused "$(cmd <<'CMD'
# the widget's build
xcodebuild build
# and the hold's
scripts/validate-and-push.sh
CMD
)"
runs "a build in a substitution between apostrophes in double quotes" refused "$(cmd <<'CMD'
scripts/validate-and-push.sh "it's $(xcodebuild build) Sam's"
CMD
)"
runs "a build in backquotes between apostrophes in double quotes" refused "$(cmd <<'CMD'
scripts/validate-and-push.sh "it's `xcodebuild build` Sam's"
CMD
)"
runs "a build named in quotes" refused '"xcodebuild" build'
runs "a quoted assignment, which bash runs as a command" refused "'BUILD=1' scripts/archive-upload.sh"
runs "a build after an unclosed quote" refused "scripts/validate-and-push.sh 'x
xcodebuild build"

[ "$failures" -eq 0 ] || { echo "$failures case(s) failed" >&2; exit 1; }
echo "buildbot's wrapper: one call of validate-and-push.sh, publish-topo.sh or archive-upload.sh runs; a bare build or test, a chain or a second command is refused with 125 and nothing run"
