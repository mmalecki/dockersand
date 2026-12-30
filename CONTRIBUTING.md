# Contributing

These tests need no Docker daemon, they run against a fake `docker`:

* `bash tests/launcher.sh` - options, hooks, Git identity and runtime selection. Needs util-linux's `script`.
* `bash tests/remotes.sh` - fetch and push URLs of clones.
* `bash tests/sessions.sh` - `dockersand sessions list`.
* `bash tests/install.sh` - `make install` and `make uninstall`.
* `bash tests/dbus.sh` - session bus selection. Needs `dbus-daemon`, and doesn't touch your desktop bus.

`bash tests/live.sh` launches real sandboxes, from a test image it builds. It needs:

* Docker with the `runsc` runtime, configured with `--host-uds=open`
* unprivileged user namespaces
* `ssh-agent`, `ssh-keygen`, `curl`, `dbus-daemon` and `dbus-send`

On a disposable Linux Docker daemon, `bash tests/live.sh --egress` also runs `tests/egress.sh`. It tests host inference,
isolation between sandboxes, and both bundled profiles against local HTTP, HTTPS and SSH servers. It needs rootful
Docker Engine 29+ and Python 3, and replaces the `dockersand-egress-permissive` and `dockersand-egress-agents` proxies.

## Images

`docker buildx bake checks` builds the images and checks that the commands in them start. CI runs it before publishing.

To test images you've built:

```sh
# Nested Docker: builds, networking and Compose
dockersand run --git-strategy mount --dind bash tests/dind.sh
# chrome-devtools-mcp driving headless Chromium, with Chromium's sandbox on
dockersand run --git-strategy mount agents-browsers bash tests/chromium.sh
# D-Bus forwarding under gVisor, on a private bus (runs on the host)
bash tests/dbus-integration.sh agents
```
