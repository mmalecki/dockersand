# Networking

By default, the sandbox can access the internet, your local network, and the host.

## Egress filtering

`--egress` puts the sandbox in a network with no route to the outside, except through a Squid proxy for HTTP and SSH.
It needs Docker Engine 28 or newer for [isolated gateway mode](https://docs.docker.com/engine/network/port-publishing/#gateway-modes).
The internal bridge has no host address on either IPv4 or IPv6. Sandboxes on it can still reach each other.

Start the proxy from `egress-proxy` in a checkout, or a copy of `<prefix>/share/dockersand/egress-proxy`:

```sh
(cd egress-proxy && docker compose up -d)
dockersand run --egress <app>
```

**Upgrading an existing proxy:** Stop all sandboxes using `--egress`, update your copy of `docker-compose.yml`,
then run `docker compose down && docker compose up -d` from its directory. Restarting Squid alone doesn't replace
the old network. The launcher doesn't check the bridge settings, so an old network can still expose host services.

There are two configurations, picked in `docker-compose.yml`:

* `squid.permissive.conf` (the default) blocks the addresses in `private.acl`. Public addresses, including the host's
  public IP, are allowed.
* `squid.conf` only allows major inference providers, GitHub, npm and PyPI. You'll most likely need to adjust it.

### Inference on the host

In the active Squid configuration, set `host_ports` to the service's port and uncomment
`http_access allow host_services host_ports`. Run `docker compose up -d --force-recreate` to apply the change.

For example, point your client at `http://host.docker.internal:9931/v1`. The client must use the HTTP proxy.
Squid resolves the name to Docker's `host-gateway`, normally the host address on the default bridge (`docker0`),
not the gateway of `dockersand-egress`. The service must listen on that address (not just `127.0.0.1`) and the host
firewall must allow the connection from the proxy.

## Accessing the host

Without `--egress`, the host is available as `host.docker.internal`. `--host-gateway <name>` changes the name, and
`--host-gateway ''` removes it, but the host is still reachable by its IP.

## DNS

`--dns <ip>` sets the nameserver, like in `docker run`. Repeat it for more, or pass `--dns ''` to go back to Docker's
default. It doesn't work with `--egress`, where the proxy resolves names.

## Publishing ports

`-p` takes the same specs as `docker run`, and can be repeated:

```sh
dockersand run -p 3000 -p 8080:80 <app>
```

Unlike in `docker run`, ports are only published on `127.0.0.1`, unless you name another address
(`-p 0.0.0.0:8080:80`). A spec with just the sandbox's port gets a random one on the host, which
`docker port <container>` shows. Publishing doesn't work with `--egress`.

`DOCKERSAND_PUBLISH` and `DOCKERSAND_DNS` take multiple values separated by spaces. Options replace them rather than add
to them.
