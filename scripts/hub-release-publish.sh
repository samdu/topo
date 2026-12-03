#!/usr/bin/env bash
# Cuts a release of TopoHub from this tree and publishes it: scripts/hub-release.sh, then
# samdu/experiments' ota/publish-hub.sh over the folder it wrote. It is what the janitor runs when
# a merge to main touched what the hub is built from (docs/janitor.md), in a worktree at
# origin/main, and a person runs it the same way.
#
#   scripts/hub-release-publish.sh
#
# hub-release.sh reads its keys from the vault with `op`. Where the environment holds no
# OP_SERVICE_ACCOUNT_TOKEN (launchd's holds none), that one variable is read out of
# ~/.bash_profile.local in a subshell, so nothing else the file holds reaches this run. The
# Connect variables are dropped, so op answers as the service account, and ~/.local/shims goes
# first on PATH where it has an op: the shim keeps a headless op off the 1Password app's
# container, whose prompt would hold the run for ever. The token is this process's and its
# children's, and never its caller's.
#
# Nothing is published unless the release was cut, and HUB_PUBLISH names another publish script.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

case "${1-}" in
  "") ;;
  -h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 2 ;;
esac

if [ -z "${OP_SERVICE_ACCOUNT_TOKEN-}" ]; then
  [ -f "$HOME/.bash_profile.local" ] || { echo "no OP_SERVICE_ACCOUNT_TOKEN, and no ~/.bash_profile.local to read one from" >&2; exit 1; }
  token="$(set +eu; source "$HOME/.bash_profile.local" >/dev/null 2>&1; printf '%s' "${OP_SERVICE_ACCOUNT_TOKEN-}")"
  [ -n "$token" ] || { echo "~/.bash_profile.local sets no OP_SERVICE_ACCOUNT_TOKEN" >&2; exit 1; }
  export OP_SERVICE_ACCOUNT_TOKEN="$token"
  unset token
fi
unset OP_CONNECT_HOST OP_CONNECT_TOKEN
if [ -x "$HOME/.local/shims/op" ]; then PATH="$HOME/.local/shims:$PATH"; fi

publish="${HUB_PUBLISH:-$HOME/github/experiments/ota/publish-hub.sh}"
[ -f "$publish" ] || { echo "no publish script at $publish" >&2; exit 1; }

"$root/scripts/hub-release.sh"
bash "$publish" "$root/build/hub/release"
