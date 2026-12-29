#!/usr/bin/env bash
# The App Store Connect API key, read into `key_id`, `issuer` and `private_key`, each empty where
# nothing gave it. Sourced, from the repository's scripts: scripts/archive-upload.sh, which signs
# and uploads with it, and scripts/check-app-ids.sh, which only reads.
#
# From the environment, the login keychain or 1Password, in that order, and in whatever shape it
# was kept (scripts/asc-pem.sh). Over ssh the keychain answers nothing and exits 0, so an empty
# answer is what sends the read on to the item `Topo App Store Connect` in the Homelab vault, asked
# only with a service account in the environment or dotfiles' with-secrets installed (a
# SCOPED_SECRETS host such as buddybox, whose op shim loads the token from its file), through
# dotfiles' op shim where there is one: run headless, the real op can stop on a consent prompt for
# the 1Password app's container that nobody sees, and the shim keeps it off that container
# (dotfiles shims/op). Nothing here writes it anywhere.
asc_op() { if [ -x "$HOME/.local/shims/op" ]; then printf '%s' "$HOME/.local/shims/op"; else printf op; fi; }
asc_part() { # asc_part <the environment's value> <keychain service> <1Password field>
  local got="$1"
  [ -n "$got" ] || got="$(security find-generic-password -s "$2" -w 2>/dev/null || true)"
  if [ -z "$got" ] && { [ -n "${OP_SERVICE_ACCOUNT_TOKEN:-}" ] || [ -x "$HOME/.local/shims/with-secrets" ]; }; then
    got="$("$(asc_op)" read "op://Homelab/Topo App Store Connect/$3" 2>/dev/null || true)"
  fi
  printf '%s' "$got"
}
key_id="$(asc_part "${ASC_KEY_ID:-}" topo-asc-key-id key_id)"
issuer="$(asc_part "${ASC_ISSUER_ID:-}" topo-asc-issuer-id issuer_id)"
private_key="$(asc_part "${ASC_PRIVATE_KEY:-}" topo-asc-private-key private_key)"
