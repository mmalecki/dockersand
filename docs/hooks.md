# Hooks

A hook is an executable named after the app, which prints additional `docker run` arguments, one per line. For
`dockersand run <app>`, the first one of these runs:

1. `~/.config/dockersand/hooks/<app>` (or under `$XDG_CONFIG_HOME`)
2. the bundled one, if the app is one of the [agent images](images.md)

If the hook fails, or isn't executable, the sandbox doesn't start. `dockersand hook <app>` prints a hook's output.

The bundled hooks mount the agent's configuration directories (such as `~/.claude`) read-write, and add `-i` and `-t` as
needed, so that both interactive use and `claude -p '...' | jq` work.

## Writing your own

Your hook replaces the bundled one. To add to it instead, call it from yours. This is
`~/.config/dockersand/hooks/claude`:

```sh
#!/usr/bin/env bash
set -e
dockersand hook claude
printf '%s\n' -e MY_VARIABLE=1
```

Hooks go by the exact image name, so `my-claude`, `claude:latest` and `ghcr.io/acme/claude` don't get the `claude` hook.
Names with a tag or a `/` never get one. For your own image, add a hook that calls the agent's, for example
`~/.config/dockersand/hooks/my-claude`:

```sh
#!/usr/bin/env bash
exec dockersand hook claude
```

A hook's stdout isn't the terminal, so check `DOCKERSAND_TTY` instead. It's `1` when dockersand runs on a terminal, and
`0` otherwise. Only print `-t` if it's `1`, or Docker will refuse to start when stdin is piped in.

## Passing secrets

`-e NAME` forwards a variable from the environment `dockersand` runs in. Exporting it in a hook won't work, since the
hook runs in a child process. To set it from the hook without putting the value on Docker's command line, append
`NAME=value` to `$DOCKERSAND_ENV_FILE`. For example, in `~/.config/dockersand/hooks/pi`:

```bash
#!/usr/bin/env bash
set -e
dockersand hook pi
key="$(pass parallel/api-key)"
printf 'PARALLEL_API_KEY=%s\n' "${key%%$'\n'*}" >>"$DOCKERSAND_ENV_FILE"
```

Docker reads one variable per line, so this takes just the first line of the `pass` entry. A failed lookup stops the
launch. Don't also print `-e PARALLEL_API_KEY`: explicit `-e` arguments take precedence over the file.

Hooks in the same launch share the file. It's unlinked before any hook runs and isn't saved with the session.
`dockersand hook pi` on its own runs the hook with the file set to `/dev/null`. The sandbox and anyone who can run
`docker inspect` on the container can still read its environment.
