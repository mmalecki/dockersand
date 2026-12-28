# Images

| Image | Contents |
| --- | --- |
| `agents` | Base for the others: common development tools, `docker`, `gh`, `gcloud`, `terraform`, `bd` |
| `claude`, `codex`, `opencode`, `pi` | An agent each |
| `bash` | A shell in the environment the agents run in |
| `agents-browsers`, `<image>-browsers` | The same, with [browsers](#browsers) |
| `agents-hardware`, `<image>-hardware` | The same, with [CAD and electronics tools](#hardware) |
| `agents-full`, `<image>-full` | Both [browsers](#browsers) and [CAD and electronics tools](#hardware) |

They're published to `ghcr.io/mmalecki/dockersand/<image>` and rebuilt weekly for amd64 and arm64. Tag them with their
bare names, since that's what [hooks](hooks.md) go by. Pull and tag again to update:

```sh
docker pull ghcr.io/mmalecki/dockersand/codex
docker tag ghcr.io/mmalecki/dockersand/codex codex
```

Most dependencies aren't pinned due to maintenance cost. Supply your own if that's not acceptable to you,
`dockersand` will work with any Docker image.

## Building

From a checkout, `docker buildx bake` builds and tags all of them, and `docker buildx bake <image>` just the one (and
what it's based on).

You can also build them one by one, from a checkout or `<prefix>/share/dockersand`, starting with `agents`:

```sh
docker build -t agents -f dockerfiles/Dockerfile.agents .
docker build -t claude -f dockerfiles/Dockerfile.claude .
```

Pass `--build-arg BASE=<image>` to build an agent on another base. The images' user has a UID of 1000, pass
`--build-arg WORK_UID="$(id -u)"` when building `agents` to change it.

## Combining agents

To have one agent call another, build it on top of the other's image. This is Claude Code with Codex available to it:

```sh
docker build --build-arg BASE=codex -t claude-codex -f dockerfiles/Dockerfile.claude .
```

Then give it the configuration of both, in `~/.config/dockersand/hooks/claude-codex` (make it executable):

```sh
#!/usr/bin/env bash
set -e
dockersand hook claude
mkdir -p "$HOME/.codex"
printf '%s\n' --mount "type=bind,src=$HOME/.codex,dst=/home/work/.codex"
```

The sandbox can then change both agents' configuration, and use both logins.

## Browsers

The `-browsers` images, such as `claude-browsers`, add headless Chromium and Firefox, along with `chrome-devtools-mcp`
and `@mozilla/firefox-mcp` to drive them. Both are preconfigured, but you need to add the MCP servers to your agent.

The browsers keep their own sandboxes, which need user namespaces inside the container. `chrome-devtools-mcp`'s usage
statistics and CrUX lookups (which send URLs to Google) are turned off.

## Hardware

The `-hardware` images add [text-to-cad](https://github.com/earthtojake/text-to-cad)'s `cad` command, Xvfb for headless
rendering, KiCad (including `kicad-cli`, symbols and footprints) and ngspice for circuit simulation. `cad` uses a
uv-managed Python 3.14 and has automatic updates and telemetry turned off.

```sh
docker buildx bake bash-hardware
dockersand run bash-hardware -c 'kicad-cli pcb drc board.kicad_pcb'
```

## Beads

A project's [beads](https://github.com/gastownhall/beads) database isn't a part of its Git checkout, so a new session
starts without one. The images' `bd` takes care of that: it runs `bd bootstrap` before the first command in a project
with `.beads/`, and `bd dolt pull` when an agent starts. If both sides changed a memory, the remote's version wins.

This needs access to the remote, so pass `--ssh` if it's an SSH one. If the bootstrap fails, `bd` refuses to run, since
it would create an empty database that can't be merged with the remote's. A failed pull is only a warning.

`DOCKERSAND_BEADS=0`, set inside the sandbox (for example with `-e DOCKERSAND_BEADS=0`), turns both off.

If you already have an empty database in a session, move it aside and bootstrap again:

```sh
mv .beads/embeddeddolt .beads/embeddeddolt.empty && bd bootstrap
```
