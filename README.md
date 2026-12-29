# dockersand

Give your coding agent its own Git clone and kernel. Keep working in yours.

`dockersand` runs coding agents and other trusted-ish workloads in lightweight Docker sandboxes,
using gVisor as a userspace kernel. Each session gets its own persistent clone of your repository.
Comes with ready to use images for Claude Code, Codex, OpenCode and Pi,
as well as optional [integrations](./docs/integrations.md) for SSH forwarding, Docker-in-Docker, Google Cloud CLI, etc.,
to make working in a sandbox bearable.

It's like pocket sand - it certainly won't stop anyone, but it'll definitely maybe slow them down.

## Quick start

You'll need Linux and Docker, with [gVisor configured as a Docker runtime](https://gvisor.dev/docs/user_guide/quick_start/docker/).

```sh
git clone https://github.com/mmalecki/dockersand
cd dockersand
make install PREFIX=$HOME/.local # ~/.local/bin needs to be on your PATH

# For Claude, this is all you need:
docker pull ghcr.io/mmalecki/dockersand/claude
docker tag ghcr.io/mmalecki/dockersand/claude claude
```

Then, in a Git repository of yours:

```sh
dockersand run claude
```

Claude Code starts in a fresh clone of the repository, with your usual `~/.claude`. Your working copy stays as it is.
Have it commit the work and `git fetch` it from the clone (dockersand prints the command), or with `--ssh` or `--gh`,
you can have it push a branch.

There are images for `codex`, `opencode` and `pi` [as well](docs/images.md), but any Docker image will do. To have a
look around without an agent:

```sh
dockersand run -it alpine
# Go exploring - you'll find your repository, but not much else of your machine.
```

Or fire up some random Vite application you just downloaded off GitHub, without
worrying about what it'll do to your machine:

```sh
dockersand run -p 5173:5173 node:24 \
     sh -c 'npm ci && npm run dev -- --host 0.0.0.0'
```

## What it does and doesn't protect

By default, the sandbox runs on gVisor. It gets a clone of your repository, plus your Git name and email.
SSH agent, GitHub CLI, gcloud and D-Bus forwarding are all opt-in. Mind the gaps, though:

* **Network access is open** unless you use [`--egress`](docs/networking.md#egress-filtering), and that includes
  services on your host.
* **Agents get their real configuration directories**, such as `~/.claude`, read-write. The sandbox can plant code there
  (hooks, plugins, MCP servers) that runs the next time you use the agent outside of it. If you do that, review the
  changes, or [use your own hook](docs/hooks.md) to mount less.
* **Never run git in a session's directory** on the host. Its hooks and config are under the sandbox's control. Fetching
  from it is fine.
* **`--git-strategy mount` exposes your actual checkout**, `.git` included, with the same problem. It's also what you
  get outside of a Git repository.
* **`--dind` gives up gVisor** for plain `runc`, with `SYS_ADMIN` and without seccomp.
* **Credentials in [Git remote URLs](docs/sessions.md#remotes-and-identity) go into the clone**, even without
  `--gh` or `--ssh`. That includes tokens added by Git URL rewrites.
* **Forwarded credentials are usable by the sandbox**, for anything they allow. A `--gh` token stays valid after it
  quits.

## Usage

```sh
dockersand run [options] [--] <app> [app-args...]
```

runs the image tagged `<app>`, with your repository in `/home/work/repos/<repo-name>`. Everything after the app name is
passed to it.

| Option | Environment variable | Effect |
| --- | --- | --- |
| `--session <name>` | `DOCKERSAND_SESSION` | Create or resume a named [session](docs/sessions.md) |
| `--git-strategy <mode>` | `DOCKERSAND_GIT_STRATEGY` | Work in a `clone` (default), or `mount` the checkout |
| `--cp <file>` | | Copy a file from the checkout into the clone, such as an untracked `.env` |
| `--ephemeral-tmp` | `DOCKERSAND_EPHEMERAL_TMP` | Don't keep the session's `/tmp` |
| `--ssh` | `DOCKERSAND_SSH` | Forward the [SSH agent](docs/integrations.md#ssh) and `known_hosts` |
| `--gh` | `DOCKERSAND_GH` | Forward a [GitHub token](docs/integrations.md#github-cli) |
| `--gcloud` | `DOCKERSAND_GCLOUD` | Forward a [Google Cloud access token](docs/integrations.md#google-cloud) |
| `--dbus` | `DOCKERSAND_DBUS` | Forward the [session bus](docs/integrations.md#d-bus), for notifications and secrets |
| `--dind` | `DOCKERSAND_DIND` | Enable [nested Docker](docs/integrations.md#docker) |
| `--egress [<profile>]` | `DOCKERSAND_EGRESS` | [Filter network access](docs/networking.md#egress-filtering), with the `permissive` profile by default (Docker Engine 29+) |
| `-p`, `--publish <spec>` | `DOCKERSAND_PUBLISH` | [Publish a port](docs/networking.md#publishing-ports), on `127.0.0.1` by default |
| `--dns <ip>` | `DOCKERSAND_DNS` | Use [this nameserver](docs/networking.md#dns) instead of the host's |
| `--host-gateway <name>` | `DOCKERSAND_HOST_GATEWAY` | Name the host (`host.docker.internal` by default) |
| `-e`, `--env <name>[=<value>]` | | Set a variable, or forward the host's value with just a name |
| `-i`, `-t` | | Same as in `docker run`. The agents' hooks add them for you |
| `--entrypoint <path>` | `DOCKERSAND_ENTRYPOINT` | Override the image's entrypoint |

Options override the environment variables, which take `1` or `0` for the on/off ones. `DOCKERSAND_EGRESS` takes a profile too. Pass secrets as `-e NAME`, since
a `NAME=VALUE` shows up in the host's process list.

### Sessions

Every `dockersand run` in a repository gets a new session, with its own clone. Its name is printed at startup, and
can be passed to `--session` later to resume it:

```sh
dockersand run --session <name> claude
dockersand sessions list
```

Sessions are kept until you delete their directories from `~/.local/state/dockersand/sessions`. See
[Sessions](docs/sessions.md) for what's in them, and how to get work out.

### Hooks

A hook is an executable that prints extra `docker run` arguments for an app. That's how the agent images get their
configuration directories. Put your own in `~/.config/dockersand/hooks/<app>`, see [Hooks](docs/hooks.md).
Hooks can also [pass secrets](docs/hooks.md#passing-secrets) without putting them on Docker's command line.

## Installation

`sudo make install` installs into `/usr/local` instead, and `make uninstall` (with the same `PREFIX`) removes
everything. Installing again replaces all the files, so don't edit the installed ones. To run from a checkout, symlink
`bin/dockersand` into a directory on your `PATH`.

`--ssh` and `--dbus` need gVisor to allow connecting to host sockets:

```sh
sudo runsc install -- --host-uds=open
sudo systemctl reload docker
```

## Alternatives
There are scores of us, dozens even! If you are looking for agent isolation
in particular, [this gist](https://gist.github.com/wincent/2752d8d97727577050c043e4ff9e386e) has them all.

If you're looking for something even more generic than this, `wc -l bin/dockersand`
may be enlightening on the build-vs-buy conundrum.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to run the tests.
