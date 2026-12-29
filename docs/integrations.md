# Integrations

All of these are opt-in. The tools they're for come with the [`agents` image](images.md) and the ones based on it.

## SSH

`--ssh` forwards your SSH agent (if `SSH_AUTH_SOCK` is set) and mounts `~/.ssh/known_hosts` read-only. It needs gVisor
[configured with `--host-uds=open`](../README.md#installation). Your keys stay on the host, but the sandbox can use them
while it runs.

## GitHub CLI

`--gh` passes the token from `gh auth token` as `GH_TOKEN`. It has all the scopes of your host's login, and stays valid
after the sandbox quits, until you revoke it. It's read at launch, so relaunch after `gh auth switch`.

## Google Cloud

`--gcloud` passes a short-lived access token from `gcloud auth print-access-token`, and your default project. Your
refresh tokens and account name stay on the host.

The token is renewed for as long as the sandbox runs, and deleted from the host when it quits. With
`--egress agents`, you'll need [your own copy of the profile](networking.md#your-own-profiles) that allows
`.googleapis.com`.

Terraform gets the token too, but only reads it when it starts. A run that outlasts the token fails partway through, and
there might be just a few minutes left on it.

## Docker

`--dind` runs a rootless Docker daemon inside the sandbox, with Buildx and Compose. It doesn't use the host's daemon or
socket.

```sh
dockersand run --dind -it bash
# Inside the sandbox:
docker run --rm hello-world
docker compose up --build
```

This is a trade-off: nested containers don't get along with gVisor, so the sandbox uses `runc`, with `SYS_ADMIN`, the
seccomp and AppArmor profiles disabled, and `/proc` and `/sys` unmasked. The host needs to allow unprivileged user
namespaces and have `/dev/net/tun`.

Images, containers and volumes are gone when the sandbox quits. Resource limits don't work. If the daemon doesn't start,
check `/home/work/.docker/run/dockerd.log`.

## D-Bus

`--dbus` forwards your session bus, so that the sandbox can send notifications and look up secrets:

```sh
dockersand run --dbus -it bash
# Inside the sandbox:
notify-send "Agent finished" "The tests passed."
secret-tool lookup service my-project account deploy
```

That's access to everything on the bus, not just these two. It needs gVisor
[configured with `--host-uds=open`](../README.md#installation), a bus with a filesystem socket, and the same UID in the
image as on the host. The images use 1000, see [Building](images.md#building) to change it.
