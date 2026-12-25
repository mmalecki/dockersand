# dockersand

`dockersand` wraps Docker and gVisor, creating lightweight sandboxes
for your trusted-ish workloads, such as well-meaning LLM agents.
It prevents them from accessing files outside the current project,
devices and (optionally) network resources, while providing enough
integrations around commonly used tooling (SSH, gcloud, Docker-in-Docker), that
working in a Docker container doesn't feel frustrating.

It's like pocket sand - it certainly won't stop anyone, but it'll definitely maybe slow them down.

## Installation

Prerequisites: [gVisor installed and configured as a Docker runtime](https://gvisor.dev/docs/user_guide/quick_start/docker/).
If you would like to use SSH forwarding, configure runsc with `--host-uds=open`, and pass `--ssh` when running.
Session D-Bus forwarding also requires `--host-uds=open`.

From a checkout, install into `~/.local`, without root:

```sh
make install PREFIX=$HOME/.local
```

or into `/usr/local`:

```sh
sudo make install
```

That installs `dockersand` in `<prefix>/bin`, which needs to be on your `PATH`, its bundled hooks in
`<prefix>/libexec/dockersand/hooks`, and the example Dockerfiles and the egress proxy setup in `<prefix>/share/dockersand`.
`make uninstall`, with the same `PREFIX`, removes them. `DESTDIR` stages an install, for packaging. Installing again
replaces all of it: keep your own hooks in `~/.config/dockersand/hooks`, and copy `egress-proxy` elsewhere before
changing its configuration.

To run dockersand straight from a checkout instead, symlink `bin/dockersand` into a directory on your `PATH`:

```sh
ln -s "$PWD/bin/dockersand" "$HOME/.local/bin/"
```

Either way, dockersand finds its other files relative to where `bin/dockersand` really is, following symlinks.

You will also need the images you would like to use. The example `Dockerfile`s in `dockerfiles/` are `claude`, `codex`,
`opencode`, `pi`, `all-agents`, `bash`, and a base image for them all: `agents`. `agents-browsers` adds Chromium and
Firefox to `agents` (see [Browsers](#browsers)), and each of the others has a `-browsers` image on it, such as
`claude-browsers`.

They're all published to the GitHub Container Registry, as `ghcr.io/mmalecki/dockersand/<image>`, and rebuilt weekly.
Pull the ones you'd like, and tag them with their bare names, which their hooks go by (see
[Per-app hooks](#per-app-hooks)):

```sh
docker pull ghcr.io/mmalecki/dockersand/claude
docker tag ghcr.io/mmalecki/dockersand/claude claude
```

Pull and tag again to update. The published images are for amd64 only, and their user's UID is 1000, which
[D-Bus forwarding](#session-d-bus-forwarding) needs to match yours.

To build them instead, `docker buildx bake` builds and tags them all from a checkout, under the same bare names.
`docker buildx bake <image>` builds one, along with the images it builds on. Or, from a checkout or
`<prefix>/share/dockersand`, build them one at a time:

```sh
docker build -t agents -f dockerfiles/Dockerfile.agents .
docker build -t bash -f dockerfiles/Dockerfile.bash .
docker build -t claude -f dockerfiles/Dockerfile.claude .
docker build -t codex -f dockerfiles/Dockerfile.codex .
docker build -t opencode -f dockerfiles/Dockerfile.opencode .
docker build -t pi -f dockerfiles/Dockerfile.pi .
docker build -t all-agents -f dockerfiles/Dockerfile.all-agents .
docker build -t agents-browsers -f dockerfiles/Dockerfile.browsers .
```

The derived images build on `agents` by default. Pass `--build-arg BASE=<image>` to build on another image instead,
such as `agents-browsers`.

`dockersand` is not prescriptive - it'll work with any Docker image you supply it.
Please note: the images do no dependency pinning due to maintenance cost. Supply your own images if that's not acceptable to you.

## Usage

```sh
dockersand run [options] [--] <app> [app-args...]
```

launches a Docker container from an image tagged `<app>`, mounting the repository (or directory, if
outside a git repo) you are in at `/home/work/repos/<repo-name>` (where `repo-name` is the name of the top-level repository directory).
If you are in a repository subdirectory, it drops you into the same one in the sandbox as well.

Options go before the app name. Arguments after the app name pass through unchanged.
Each option overrides its environment variable, where it has one. The on/off variables take `1` or `true` for on,
and `0`, `false` or nothing for off; any other value is an error, rather than a launch without what you asked for.

| Option | Environment variable | Effect |
| --- | --- | --- |
| `--session <name>` | `DOCKERSAND_SESSION=<name>` | Create or resume a named clone session |
| `--git-strategy <mode>` | `DOCKERSAND_GIT_STRATEGY=<mode>` | Select `clone` or `mount` |
| `--cp <file>` | — | Copy a file from the checkout to the same path in the clone |
| `--entrypoint <path>` | `DOCKERSAND_ENTRYPOINT=<path>` | Override the image entrypoint |
| `--host-gateway <name>` | `DOCKERSAND_HOST_GATEWAY=<name>` | Name the host; `''` disables the mapping |
| `-p`, `--publish <spec>` | `DOCKERSAND_PUBLISH='<spec> ...'` | Publish a port, on `127.0.0.1` by default |
| `--dns <ip>` | `DOCKERSAND_DNS='<ip> ...'` | Use this nameserver instead of the host's |
| `-e`, `--env <name>[=<value>]` | — | Set a variable in the sandbox; a bare name forwards the host's value |
| `-i`, `--interactive` | — | Keep stdin open, as with `docker run -i` |
| `-t`, `--tty` | — | Allocate a terminal, as with `docker run -t`; `-it` gives both |
| `--dind` | `DOCKERSAND_DIND=1` | Enable nested Docker |
| `--dbus` | `DOCKERSAND_DBUS=1` | Forward the host session bus |
| `--gcloud` | `DOCKERSAND_GCLOUD=1` | Forward a Google Cloud access token |
| `--gh` | `DOCKERSAND_GH=1` | Forward a GitHub token |
| `--ssh` | `DOCKERSAND_SSH=1` | Forward the SSH agent and known_hosts |
| `--egress` | `DOCKERSAND_EGRESS=1` | Enable allowlisted egress |
| `--ephemeral-tmp` | `DOCKERSAND_EPHEMERAL_TMP=1` | Don't keep a clone session's `/tmp` |

For example: `dockersand run --session feature --ssh --gh codex`.

`-e` and `--env` repeat, like `docker run -e`, and override variables that dockersand or a per-app hook set, such as
`GIT_AUTHOR_NAME`. A `NAME=VALUE` value is visible on the host in `docker run`'s arguments, so pass secrets as a bare
name: `-e NAME` forwards `NAME` from your environment without putting its value on the command line.

Like `docker run`, the sandbox gets your stdin only with `-i`, and a terminal only with `-t`. The bundled hooks for
`claude`, `codex`, `opencode` and `pi` add both when you run them on a terminal. Otherwise they pass on stdin only
if it's piped in. That way their headless modes, such as `claude -p '...' | jq`, get clean output, without carriage
returns or stderr mixed in, and don't wait for input from your keyboard.

The easiest way to explore the environment (without building anything) is running `dockersand run -it alpine`.
With the `bash` image, running `dockersand run -it bash` will get you the same environment the agent images run in.

### Per-app hooks

Per-app hooks are executables named after the app. They are used to pass additional arguments to Docker, allowing
mounting application-specific configuration directories (such as `~/.config/opencode`). A hook prints one argument per
line.

For an app, dockersand runs the first of these that exists:

1. `~/.config/dockersand/hooks/<app>` (or under `$XDG_CONFIG_HOME`, if set): your own hooks
2. `<prefix>/libexec/dockersand/hooks/<app>`, or `libexec/dockersand/hooks` in a checkout: the bundled hooks,
   for `claude`, `codex`, `opencode`, `pi` and `all-agents`, and their `-chromium` images

So a hook of yours replaces the bundled one of the same name, and only one hook runs. If it fails, or isn't
executable, so does the launch.

Hooks go by the exact name you run, and only names without a tag or a `/` get one: `claude` gets the `claude` hook,
but `claude:latest`, `ghcr.io/acme/claude` and images you build on `claude`, such as `my-claude`, get no hook.

`dockersand hook <app>` prints what the app's hook does, which is also how a hook calls another, as the bundled
`all-agents` does. To give an image of your own an app's hook, add a hook named after the image that calls it. For
example, `~/.config/dockersand/hooks/my-claude`:

```sh
#!/usr/bin/env bash
exec dockersand hook claude
```

That runs your `claude` hook if you have one, and the bundled one otherwise. From your own hook for the same app,
`dockersand hook <app>` is the bundled hook, so your hook can add to it rather than replace it. For example,
`~/.config/dockersand/hooks/claude`:

```sh
#!/usr/bin/env bash
set -e
dockersand hook claude
printf '%s\n' -e MY_VARIABLE=1
```

In a hook, `dockersand` is the launcher that ran it, even if your `PATH` has another first.

dockersand captures a hook's stdout, so the hook can't check whether dockersand's is a terminal. Instead, it runs with
`DOCKERSAND_TTY=1` when dockersand's stdin and stdout are a terminal, and `DOCKERSAND_TTY=0` otherwise. A hook for
an interactive app prints `-t` only when `DOCKERSAND_TTY=1`: Docker refuses to start with `-i` and `-t` when stdin
isn't a terminal, and `-t` gives piped output carriage returns, with stderr mixed in. The bundled hooks print `-i`
then too, or when their own stdin isn't a terminal, which they can check.

The bundled hooks mount these directories read-write, so the sandbox can
plant code that runs on the host the next time you use that app outside the sandbox (e.g. hooks in `~/.claude/settings.json`,
plugins in `~/.config/opencode`, or MCP server commands in `~/.codex/config.toml`). Unlike `.git`, this isn't limited
to one repository. If you also run these apps unsandboxed, review changes to their configuration, or replace the hooks
with your own that mount only what the app needs.

### Git strategy

`--git-strategy` selects what the sandbox works in: `clone` (the default) or `mount`.

With `clone`, the sandbox works in a separate clone, so it doesn't see uncommitted changes and can't modify your
`.git`. The clone holds what your branches and tags reach: not stashes, nor files you staged but never committed. Each `dockersand run` is a new session with its own clone, kept at `~/.local/state/dockersand/sessions/<checkout>/<session>/repos/<repo-name>`,
so sandboxes started from the same checkout don't share anything. The clone starts on your current branch, has
your remotes, and is independent of the working copy. Bring the work back from your sandbox:

    git fetch ~/.local/state/dockersand/sessions/<checkout>/<session>/repos/<repo-name> <branch>

`--cp <file>` copies a file from your checkout to the same path in the clone, for files the clone lacks, such as an
untracked `.env`. Like `cp`, it takes the path from the directory you're in. Repeat it for more files. It takes only
files in the checkout, and a link is copied as the file it leads to. Each launch with `--cp` copies the file again,
over the clone's, and the copy stays in the session. `--cp` doesn't check `.gitignore`: a file the clone doesn't
ignore shows up there as a change, which the sandbox could commit. Mount mode has your files already, so there `--cp`
only checks them. The sandbox could leave links in the clone that lead anywhere on the host, so `--cp` replaces a
link in the file's place, and refuses to copy through a linked directory.

New clones preserve all fetch and push URLs for each remote, including separate push destinations.
Host `insteadOf` and `pushInsteadOf` rules are resolved when the session is created, so the URLs work without
mounting your gitconfig. Resuming a session keeps its existing remote configuration.

The session name is random and printed at startup. Use `--session <name>` to resume a session, or to give a new one
a memorable name:

    dockersand run --session <session> <app> [args...]

A session runs in at most one sandbox at a time: its container is named after it, and Docker refuses to start a
second one.

Everything a session keeps is in its session directory, `~/.local/state/dockersand/sessions/<checkout>/<session>`,
which only you can read on the host:

    <session>/
      repos/   the sandbox's ~/repos: the clone, and anything next to it
      tmp/     the sandbox's /tmp

Anything created next to the clone, such as a `git worktree add ../<branch>`, persists with the session. Branches
committed in those worktrees live in the clone, so the same `git fetch` brings them back.

`/tmp` persists too, so scratch files agents keep there survive resuming the session. That includes whatever
the sandbox's tools left there, such as stale lock files. `--ephemeral-tmp` gives a launch a fresh, temporary `/tmp`
instead; the saved one is left alone, and comes back the next time the session is resumed without the flag.
Mount mode has no session, so its `/tmp` is always temporary.

Under gVisor, the persistent `/tmp` is a host bind mount, which is slower than the sandbox's own temporary
storage. Builds that work in `/tmp` heavily may run faster with `--ephemeral-tmp`.

Never run git anywhere under `~/.local/state/dockersand/sessions` on the host: hooks and config there are under the
sandbox's control. Sessions accumulate, each a full clone: delete a session's directory to drop it, or
`<checkout>` to drop all of a checkout's sessions.

This works best with workflows which end in PRs/branches being pushed to the target repository by the agent,
and is suitable for running potentially destructive actions on the sandboxed repository. Note that it only
protects your working copy: the clone keeps your remotes, so with `--ssh` the sandbox can still push to them.

Use `--git-strategy mount` to work directly in the checkout, including its `.git`. That means the sandbox can
plant hooks or config (e.g. `core.fsmonitor`) that your host git later executes. It also doesn't work from
linked git worktrees, whose `.git` points outside the mount. Outside a git repository the default is to mount
the directory (equivalent to `mount`).

### Listing sessions

```sh
dockersand sessions list
```

Lists clone sessions, one per row: session ID, state, creation time, host session directory (the clone, any
sibling worktrees and `/tmp`), container name and command.

The creation time is the birth time of the session directory, or `—` on filesystems that don't record one.

The state comes from Docker (`running`, `paused`, etc.), or is `idle` for a session without a container. The
container name is what `docker exec`, `docker logs`, etc. take. If Docker can't be queried, affected sessions show
`unknown` and the command fails.

Mount-mode sandboxes have no saved session and are not listed. Listing runs nothing inside the sandbox, and no hooks.

### Git identity

The sandbox receives `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_COMMITTER_NAME`, and `GIT_COMMITTER_EMAIL`
from the identity Git resolves in your host checkout. This respects repository-specific config, conditional
includes, and explicit `GIT_AUTHOR_*` / `GIT_COMMITTER_*` environment overrides. Author and committer identities
are resolved separately. The host's gitconfig is not mounted, and commit timestamps are not forwarded.

### Docker inside the sandbox

The `agents` base image includes Docker Engine, Buildx, Compose, and rootless Docker tooling. Opt-in is
required due to security concessions this makes - it uses the `runc` runtime instead of `runsc`, enables
`SYS_ADMIN`, disables the outer seccomp/AppArmor profiles and proc/sys mount restrictions, and permits
setuid UID/GID mapping helpers. It trades gVisor isolation for nested-container support; ordinary launches
retain `runsc` and `no-new-privileges`. The host must support unprivileged user namespaces and provide
`/dev/net/tun`, which is passed through for userspace networking.

```sh
dockersand run --dind -it bash
# Inside the sandbox:
docker run --rm hello-world
docker build -t my-solution .
docker compose up --build
```

The nested daemon starts on the first Docker command and runs as `work`, using a private Unix socket.
It uses the `vfs` storage driver for compatibility with nested filesystems. Images, containers and volumes
last for the sandbox's lifetime; Docker does not use the host daemon or its socket. Publish nested ports
with `docker run -p` to reach them from the agent inside the sandbox. Rootless cgroup resource limits are
unavailable without a user systemd session. Startup logs are at `/home/work/.docker/run/dockerd.log`.

### Entrypoint override

`--entrypoint` overrides the image's default entrypoint. Any `[args...]` are passed to the new entrypoint:

```sh
dockersand run -it --entrypoint /bin/bash <app> -l
```

This is useful when debugging per-app hooks, environment setup, etc.

### SSH forwarding

`--ssh` forwards the SSH agent into the sandbox. If `SSH_AUTH_SOCK` is present, it is passed in,
alongside a `.ssh/known_hosts` mount. This requires that gVisor is configured with the `--host-uds=open` flag.
The `known_hosts` mount is only added with `--ssh`, since `known_hosts` lists every host you've SSHed to.
Without `SSH_AUTH_SOCK`, no agent socket is forwarded, and no error is raised.

```sh
dockersand run --ssh <app> [args...]
```

### Egress filtering

`--egress` enables egress filtering by creating the sandbox in a network with no route to the outside, except
through a Squid HTTP + SSH proxy. A running egress proxy (with an example Docker Compose setup in [`egress-proxy`](./egress-proxy/))
is required:

```sh
cd egress-proxy
docker compose up -d
dockersand run --egress <app> [args...]
```

The `squid.permissive.conf` file in that directory is the default - it enables access to everything except your private
network and the host.
`squid.conf`, on the other hand, only enables traffic to major inference providers, GitHub, npm and PyPI. It will most
likely require adjustment to fit your specific use-case.

It is also possible to allow access to an inference provider running on the host, as `host.docker.internal`, by
uncommenting `http_access allow host_services` rules in configuration, but
keep in mind that your host's firewall will treat this traffic like any other,
so you may need to open up some ports.

### gcloud

The `agents` base image includes the Google Cloud CLI. `--gcloud` authenticates it with an access token
from the host's `gcloud auth print-access-token`, and to pass in the host's default project as `CLOUDSDK_CORE_PROJECT`.
`~/.config/gcloud` is not mounted, so the sandbox never sees your refresh tokens or account name. The launch fails if
the host has no `gcloud` or can't print a token.

```sh
dockersand run --gcloud <app> [args...]
```

While the sandbox runs, a background process on the host asks gcloud for the token every 2 minutes. Usually that returns
gcloud's cached token, which it renews once under ~4 minutes of its hour remain. The process stops and deletes the
token as soon as the sandbox quits. A failed refresh, such as one made before the network is back after a suspend, is
retried every 30 seconds; gcloud in the sandbox keeps its current token meanwhile, and loses access only if that
expires first. Tokens are kept in `$XDG_RUNTIME_DIR/dockersand` (or `~/.local/state/dockersand`). With
`--egress`, `squid.conf` also needs to allow `.googleapis.com`.

Terraform gets the token as `GOOGLE_OAUTH_ACCESS_TOKEN`, through a wrapper that reads it fresh on every run, so it
never sits in the sandbox's environment. The provider doesn't refresh it, so a run that outlasts the token (they can
have as little as a few minutes left) fails partway through.

### GitHub CLI

The `agents` base image includes the GitHub CLI. `--gh` passes the host's token, from `gh auth token`,
into the sandbox as `GH_TOKEN`. `~/.config/gh` is not mounted. The launch fails if the host has no `gh` or isn't
logged in.

```sh
dockersand run --gh <app> [args...]
```

The token is read once, at launch, so changes to the host's login, such as `gh auth switch`, reach the sandbox on its
next launch. It carries every scope of your host login, and the sandbox can read it, so it stays usable after the
sandbox quits, until you revoke it.

### Beads

The `agents` base image includes [beads](https://github.com/gastownhall/beads) (`bd`). A project's beads database
isn't part of its git checkout, so a new clone session starts without one. Its history lives on the remote, under
`refs/dolt/data`, and the image's `bd` runs `bd bootstrap` to fetch it before its first command in a project that has
`.beads/` but no database. That needs the remote to be reachable, which for an SSH remote means `--ssh`.

If bootstrap fails, `bd` refuses to run rather than let `bd prime` (which agents' session hooks run) create an empty
database, whose history the remote's can't be merged into.

Beads doesn't pull on its own, so `bd` also runs `bd dolt pull` when an agent session starts (on `bd prime` and
`bd codex-hook SessionStart`), so that a resumed session doesn't work from old memories. A failed pull, such as
without `--ssh`, only leaves the session with the database it had. Pulls don't stop for memories both sides changed:
the remote's version wins, and beads prints a notice.

`DOCKERSAND_BEADS=0` turns off both the bootstrap and the pull.

A session that already has an empty database can move it aside and bootstrap again (make sure it holds nothing you
want to keep first):

```sh
mv .beads/embeddeddolt .beads/embeddeddolt.empty && bd bootstrap
```

### Browsers

The `agents-browsers` image adds Debian's Chromium and Firefox (`firefox-esr`) to `agents`. It configures
`chrome-devtools-mcp` in `~/.config/cd4a/config.json` to launch Chromium headless, so that MCP server needs no
arguments, and installs `@mozilla/firefox-mcp` (from [mozilla/firefox-mcp](https://github.com/mozilla/firefox-mcp)) to
drive Firefox headless via `FIREFOX_HEADLESS=true`, with `firefox-geckodriver` for its WebDriver sessions. The browsers
keep their own sandboxes, which need user namespaces inside the container. To give an agent a browser, run its
`-browsers` image, such as `claude-browsers`, which is the agent's image built on `agents-browsers`:

```sh
docker build -t agents-browsers -f dockerfiles/Dockerfile.browsers .
docker build --build-arg BASE=agents-browsers -t claude-browsers -f dockerfiles/Dockerfile.claude .
```

The image turns off `chrome-devtools-mcp`'s usage statistics, and its CrUX lookups, which send the URLs of performance
traces to Google.

### Session D-Bus forwarding

`--dbus` lets the sandbox use your host session bus:

```sh
dockersand run --dbus -it bash
# Inside an agents-based image:
notify-send "Agent finished" "The tests passed."
secret-tool lookup service my-project account deploy
```

The launcher mounts the socket from `DBUS_SESSION_BUS_ADDRESS` (or, if that's unset, `$XDG_RUNTIME_DIR/bus` or
`/run/user/$(id -u)/bus`) into the sandbox. Only filesystem sockets can be mounted: an address with only abstract
sockets or other transports is an error, rather than falling back to a different bus.

This requires runsc's `--host-uds=open`. The image's user must have the same numeric UID as your host user
for D-Bus authentication. The base image defaults to UID 1000; rebuild it for a different user with
`docker build --build-arg WORK_UID="$(id -u)" -t agents -f dockerfiles/Dockerfile.agents .`,
then rebuild the derived images. The base image includes `dbus-send`, `notify-send`, and `secret-tool`.
Notifications require a host notification service, and secret lookups require a host Secret Service such
as GNOME Keyring or KeePassXC; locked secrets may prompt on the host desktop.

Forwarding gives the sandbox access to all your session bus services, including notifications and secrets.
The system bus and the rest of the runtime directory are not forwarded.

### Host gateway

Without egress filtering, the host is reachable from the sandbox as `host.docker.internal`, for example to use an
inference provider running on the host. `--host-gateway` changes the name; set it empty to omit it:

```sh
dockersand run --host-gateway host.internal <app> [args...]
dockersand run --host-gateway '' <app> [args...]
```

Omitting the name doesn't block access to the host: the sandbox can still reach it by the gateway IP. Only egress
filtering does that. With `--egress`, this option is ignored, as the sandbox reaches the host through
the proxy (see below).

### DNS

`--dns` sets the sandbox's nameserver, like `docker run --dns`. Repeat it for more nameservers:

```sh
dockersand run --dns 1.1.1.1 --dns 8.8.8.8 <app> [args...]
```

`DOCKERSAND_DNS` takes space-separated addresses. Any `--dns` replaces them all, and `--dns ''` goes back to Docker's
default. It doesn't work with `--egress`, where the proxy resolves names.

### Publishing ports

`-p` publishes a sandbox port on the host, taking `docker run -p` specs. Repeat it for more ports:

```sh
dockersand run -p 3000 -p 8080:80 <app> [args...]
```

Unlike `docker run`, ports bind to `127.0.0.1` unless the spec names a host address, so they aren't
reachable from your network. Name one to change that, e.g. `-p 0.0.0.0:8080:80` or `-p '[::1]:8080:80'`.
A spec without a host port, like `3000`, gets a random one; `docker port <container>` shows it.

`DOCKERSAND_PUBLISH` takes space-separated specs. Any `-p` replaces them all. Publishing doesn't work with
`--egress`, since the sandbox's network has no route to the host.

## Alternatives
There are scores of us, dozens even! If you are looking for agent isolation
in particular, [this gist](https://gist.github.com/wincent/2752d8d97727577050c043e4ff9e386e) has them all.

If you're looking for something even more generic than this, `wc -l bin/dockersand`
may be enlightening on the build-vs-buy conundrum.

## Tests

Run `bash tests/launcher.sh` to check Git identity resolution and runtime selection without a Docker daemon. It needs
util-linux's `script`, to run the launcher on a terminal.
Run `bash tests/remotes.sh` to check clone fetch/push URLs, host URL rewrites, and pushes to multiple local destinations.
Run `bash tests/sessions.sh` to check session discovery, live status, and Docker failure handling using a mock Docker command.
Run `bash tests/install.sh` to check `make install` and `make uninstall` with `PREFIX` and `DESTDIR`, and that the
installed launcher runs the hooks installed with it.
Run `bash tests/live.sh` to launch real sandboxes from a test image it builds from `tests/Dockerfile`: it checks what
the mount and clone strategies expose, sessions, published ports, nameservers, SSH forwarding, D-Bus forwarding and
nested Docker (with the two tests below), and that the sandbox runs on gVisor. It needs Docker with the `runsc`
runtime, configured with `--host-uds=open`, unprivileged user namespaces, and the host's `ssh-agent`, `ssh-keygen`,
`curl`, `dbus-daemon` and `dbus-send`.
Run `docker buildx bake checks` to build the images and check that the commands in them start, as the published
images are before they're published.
To check your own images, after rebuilding them, test nested builds, networking and Compose with:

```sh
dockersand run --git-strategy mount --dind bash tests/dind.sh
```

Check that `chrome-devtools-mcp` drives headless Chromium with its sandbox on:

```sh
dockersand run --git-strategy mount agents-browsers bash tests/chromium.sh
```

Run `bash tests/dbus.sh` to check session-bus selection, address parsing, and opt-in behavior. The test uses
a private D-Bus daemon and a mock Docker command; it needs `dbus-daemon` and does not access your desktop bus.
For a live gVisor test of the rebuilt images, run `bash tests/dbus-integration.sh agents` on the host.
It verifies D-Bus authentication against its own private bus and checks the notification and secret clients.
