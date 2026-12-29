# Without buddybox

What waits for buddybox, and what goes on without it, when it is busy or away. Validation's part, with Codex's transcript, the signed-in simulator and the Linux jobs, is *Without buddybox* in `docs/testing.md` (`scripts/validate-host.sh here off`, the lent laptops). This page is the builds, the releases, the janitor, and a validation begun on a laptop. Nothing here moves a key, a certificate, a profile or an Apple account to another Mac: where a step needs one that only buddybox holds, it waits for buddybox.

| What | Why it is buddybox's | Without buddybox |
|---|---|---|
| The janitor (`docs/janitor.md`) | It is buddybox's fifteen-minute job, and the only thing that merges. | Nothing merges, revalidates, sweeps or reports. A ready, green PR waits; the first pass back takes it. Running the janitor on a laptop would mean a scheduled job in a person's session, and its publish and release steps would still need buddybox's signing (below). |
| The install page: main's build (janitor step 3) and `publish-topo.sh --dev <PR>`, `--integration` and `--prototype` (`docs/install.md`) | It dev-signs with the Apple Development identity in buddybox's login keychain, from a GUI-session shell, and copies onto the `ota` pod with `kubectl`. | Waits. A laptop would need the profiles the build signs with, and fetching them there is provisioning, which is the repo owner's call. The page keeps serving the last build, and the first pass back publishes main. |
| TestFlight (`scripts/archive-upload.sh`, `docs/testflight.md`) | Its archive signs with `-allowProvisioningUpdates` and the App Store Connect key, which makes Distribution signing assets on the Mac that archives. | Waits. The key is in the vault, but running it on a laptop makes signing assets there, which is the repo owner's call. |
| The hub's release (janitor step 3, `scripts/hub-release.sh --publish`) | The Developer ID identity's private key is in `topo-release.keychain-db` on buddybox alone; the vault holds that keychain's password, not the key. The "Topo Hub Developer ID" profile is installed there too. | Waits, and nothing about it moves. The janitor releases from origin/main on its first pass back, so one release covers every hub merge made meanwhile. |
| A push to a device (`push-install.sh`, `docs/install.md`) | It installs over Wi-Fi on a device paired with buddybox. | The install page and TestFlight serve a phone without buddybox; the watch takes its app from the phone. |
| The queue pane (`zone.hexagon.topo-queue`) | It reads buddybox's validation cache. | It shows buddybox's line alone. A run started on another Mac is in that Mac's own line, seen in its log. |

## A run from a laptop

With buddybox gone, a validation is begun on thicc-boi, which reaches flat-boi and itself over ssh; flat-boi has no topo checkout and no tmux. Its job is statuses: it runs `--no-push`, so the commit is already origin's head of its branch, pushed from a checkout whose own credentials push (the engineer's, from a worktree on any Mac that has them). It runs from the laptop's validation repository, `~/Library/Caches/topo-validate/repo.git`, and never from a person's own checkout, one validation at a time across the laptops, each lent Mac unlocked with its lid open for the run's hour (`TOPO_VALIDATE_HOSTS` holds nothing awake).

`validate-and-push.sh` asks for a branch checked out and a remote named `origin` (it fetches `origin main` to choose the suites against and reads origin's head of the branch). The repository has neither, and gains neither in its config: the run names `origin` in its own environment, the bare public URL with no token, and the worktree is on a branch made for the run.

```sh
C=~/Library/Caches/topo-validate R=$C/repo.git B=<branch> SHA=<head>
export GIT_CONFIG_COUNT=2 \
  GIT_CONFIG_KEY_0=remote.origin.url GIT_CONFIG_VALUE_0=https://github.com/samdu/topo \
  GIT_CONFIG_KEY_1=remote.origin.fetch GIT_CONFIG_VALUE_1=+refs/heads/main:refs/remotes/origin/main
git -C "$R" fetch https://github.com/samdu/topo "+refs/heads/${B}:refs/heads/${B}"
git -C "$R" fetch origin
git -C "$R" worktree add "$C/orchestrate-$SHA" "$B"
[ "$(git -C "$C/orchestrate-$SHA" rev-parse HEAD)" = "$SHA" ] || echo "the branch is not at $SHA" >&2
tmux -L "validate-$SHA" new-session -d "cd '$C/orchestrate-$SHA' && TOPO_VALIDATE_HERE=off TOPO_VALIDATE_HOSTS=flat-boi scripts/validate-and-push.sh --no-push > '/tmp/orchestrate-$SHA.log' 2>&1"
```

The braces keep zsh from reading `:r` after `$B` as a modifier. The run takes as long as one on buddybox, so it goes in a tmux server of its own, started from the ssh session: it outlives the connection, ends with the run, and keeps that session's environment, the `origin` above and the `GH_TOKEN` through which `gh` posts. Its output is in `/tmp/orchestrate-<sha>.log`. `gh api user` says whether `gh` is signed in there; `gh auth status` exits 1 on a laptop whose keyring holds a stale login beside the token. With `here off` nothing runs in the run's own shell. A PR that needs `topo_ui`'s microphone part needs a lent Mac prepared for it among the hosts, which thicc-boi can be for itself: named as `TOPO_VALIDATE_HOSTS="thicc-boi flat-boi"`, it is reached over ssh and runs the part in its `topo-mic` session (`docs/simulator.md`, *A lent Mac's microphone*); with none prepared, the run exits 2 before anything runs. The logs are on thicc-boi, and the statuses name it: `thicc-boi:~/Library/Logs/topo-validate/<sha>`, or `logs on thicc-boi` where the path would take a description past GitHub's 140 characters, as it does `topo_ui`'s quiet part's.

The run leaves three refs in the repository beside the `refs/validate/<sha>` ones validation writes there: `refs/heads/<branch>`, `refs/remotes/origin/main`, and `refs/remotes/origin/HEAD`, which the fetch of `origin` sets by itself. Once it has ended, its worktree and those three go, in this order, and a step that fails stops the rest and is said, so no ref is deleted under a worktree still standing. `refs/remotes/origin/HEAD` is a symbolic ref, deleted with `--no-deref`: without it git deletes `origin/main` through it and leaves it standing, pointing at nothing. The two reads after the cleanup print nothing.

```sh
git -C "$R" worktree remove "$C/orchestrate-$SHA" \
  && git -C "$R" update-ref -d "refs/heads/$B" \
  && git -C "$R" update-ref --no-deref -d refs/remotes/origin/HEAD \
  && git -C "$R" update-ref -d refs/remotes/origin/main \
  || echo "cleanup stopped; the worktree or a ref is still there" >&2
git -C "$R" for-each-ref refs/heads refs/remotes
git -C "$R" symbolic-ref -q refs/remotes/origin/HEAD
```

