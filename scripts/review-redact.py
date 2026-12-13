#!/usr/bin/env python3
"""Takes the reviewer job's credentials out of the files it uploads, the verdict and the review's
transcript: stdin to stdout, each value as `***`.

    scripts/review-redact.py < verdict.json          one JSON document, or text that is not JSON
    scripts/review-redact.py --jsonl < rollout.jsonl one JSON record a line
    scripts/review-redact.py --masks                 no input: the login's tokens as `::add-mask::` lines

The job's log does not come through here. GitHub masks a secret in it only as the whole value it was
registered with, so `--masks` registers each token of the login on its own. A token the CLI rotates
while the review runs is not among them.

The values are read from the environment, by the names in NAMES, and from the login the CLI rotated,
`$CODEX_HOME/auth.json`, where there is one. CODEX_AUTH_JSON is a file of several tokens, so each
long string in it counts as well as the whole.

A value is looked for in decoded strings, as it is and as JSON writes it once or twice over, since a
tool's output is often JSON itself. Booleans and numbers are left as they are, so a gate decides the
same on what comes out. Surrounding whitespace is not part of what is looked for.
"""

import base64
import json
import os
import pathlib
import sys

NAMES = ("CODEX_AUTH_JSON", "TS_OAUTH_CLIENT_ID", "TS_OAUTH_SECRET", "GITHUB_TOKEN")
TOKEN_LENGTH = 20   # a shorter string in the login is a word such as its mode, not a token


def tokens(login):
    """The long strings of a login file's text; none when it is not JSON."""
    def strings(v):
        if isinstance(v, dict):
            v = list(v.values())
        if isinstance(v, list):
            return [s for item in v for s in strings(item)]
        return [v] if isinstance(v, str) and len(v) >= TOKEN_LENGTH else []
    try:
        return strings(json.loads(login))
    except ValueError:
        return []


def forms(whole_login):
    """Every spelling looked for, longest first, so one that contains another is replaced whole.
    With `whole_login`, a rotated login that is missing or unreadable ends the run."""
    values = [os.environ.get(name, "") for name in NAMES]
    values += tokens(os.environ.get("CODEX_AUTH_JSON", ""))
    if os.environ.get("GITHUB_TOKEN"):   # as the checkout keeps it in git's config
        values.append(base64.b64encode(f"x-access-token:{os.environ['GITHUB_TOKEN']}".encode()).decode())
    rotated = pathlib.Path(os.environ.get("CODEX_HOME", "")) / "auth.json"
    login = rotated.read_text(errors="replace") if rotated.is_file() else ""
    if whole_login and not tokens(login):
        sys.exit(f"no login to read at {rotated}, so what it holds cannot be taken out")
    values += [login, *tokens(login)]
    found = set()
    for value in filter(None, (v.strip() for v in values)):
        for _ in range(3):
            found.add(value)
            value = json.dumps(value)[1:-1]
    return sorted(found, key=len, reverse=True)


def clean(v, spellings):
    if isinstance(v, dict):
        return {clean(k, spellings): clean(x, spellings) for k, x in v.items()}
    if isinstance(v, list):
        return [clean(x, spellings) for x in v]
    if isinstance(v, str):
        for spelling in spellings:
            v = v.replace(spelling, "***")
    return v


def main():
    if "--masks" in sys.argv[1:]:
        found = tokens(os.environ.get("CODEX_AUTH_JSON", ""))
        if not found:
            sys.exit("CODEX_AUTH_JSON holds no token to mask")
        for token in found:
            print("::add-mask::" + token.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A"))
        return
    spellings = forms(whole_login="--jsonl" in sys.argv[1:])
    raw = sys.stdin.buffer.read().decode("utf-8", errors="replace")
    if "--jsonl" not in sys.argv[1:]:
        try:
            out = json.dumps(clean(json.loads(raw), spellings))
        except ValueError:
            out = clean(raw, spellings)
        sys.stdout.buffer.write(out.encode())
        return
    for line in raw.split("\n"):
        try:
            record = json.loads(line)
        except ValueError:
            continue   # blank, or left half written by a killed CLI
        print(json.dumps(clean(record, spellings)))


if __name__ == "__main__":
    main()
