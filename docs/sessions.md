# Sessions

In a Git repository, the sandbox works in a clone of its own, so it can't touch your working copy or `.git`. Each
`dockersand run` starts a new session with a new clone, unless you pass `--session <name>` to resume one (or to name a
new one).

The clone starts at your current HEAD, with your local branches, remote-tracking branches, tags and remotes. You can
run `git diff origin/main...HEAD` without fetching first. The clone doesn't have uncommitted changes, stashes or
untracked files. Resuming a session doesn't update its branches.

If a session is starting or running, another launch of the same name in the same checkout fails. Other sessions can
run at the same time.

The session name selects the files, not the launch options. The printed resume command repeats `-i`, `-t` and
`--egress` when in use. Pass any other options you need again.

## Getting work out

Either have the agent push a branch or open a PR (you'll need `--ssh` or `--gh` for that), or fetch from the clone. The
command is printed when the session starts:

```sh
git fetch ~/.local/state/dockersand/sessions/<checkout>/<session>/repos/<repo-name> <branch>
```

Don't run git inside of that directory, since the sandbox controls the hooks and config there.

Keep in mind that the clone only protects your working copy. With `--ssh`, the sandbox can push to your remotes.

## Copying files in

`--cp <file>` copies a file from your checkout to the same path in the clone. Repeat it for more files:

```sh
dockersand run --cp .env --cp config/local.yml claude
```

The files are copied on every launch with `--cp`, over the ones in the clone. If they're not in `.gitignore`, the agent
might commit them.

## What's kept

A session is a directory in `~/.local/state/dockersand/sessions/<checkout>`, readable only by you:

```
<session>/
  repos/   ~/repos in the sandbox: the clone, and any worktrees created next to it
  tmp/     /tmp in the sandbox
```

Everything else is gone when the sandbox quits. Sessions are never cleaned up, so delete the directories of those you
no longer need.

`--ephemeral-tmp` uses a temporary `/tmp` instead of the saved one. It can also be faster for builds that use `/tmp`
heavily, since the saved one is a mount from the host.

## Listing

`dockersand sessions list` prints each session's name, state, creation time, directory, container name and command. The
state is Docker's (`running`, `paused`), `idle` if there's no container, or `unknown` if Docker couldn't be reached.

## Remotes and identity

The clone gets all the fetch and push URLs of your remotes, with `insteadOf` and `pushInsteadOf` rules already applied,
since your gitconfig isn't mounted. If a URL contains a password or token, the clone keeps it in `.git/config` even
after you remove it on the host. Resuming a session doesn't update the URLs. Use a Git credential helper on the host
instead of putting credentials in URLs.

Commits use the name and email Git resolves in your checkout, including conditional includes and `GIT_AUTHOR_*` and
`GIT_COMMITTER_*` variables.

## Mount mode

`--git-strategy mount` works directly in your checkout, and saves no session. The sandbox can then plant hooks or config
(such as `core.fsmonitor`) in `.git` that your host's git will execute. It doesn't work in linked worktrees, since their
`.git` points outside of the mount.

If Git can't find the repository root, dockersand mounts the current directory by default unless it finds a `.git`
entry here or in a parent directory. In that case, fix the checkout or use `--git-strategy mount` explicitly.
