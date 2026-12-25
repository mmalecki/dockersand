# Networking

By default, the sandbox can access the internet, your local network, and the host.

## Egress filtering

`--egress` puts the sandbox in a network with no route to the outside, except through a Squid proxy for HTTP and SSH.
Start the proxy first, from `egress-proxy` in a checkout, or a copy of `<prefix>/share/dockersand/egress-proxy`:

```sh
cd egress-proxy
docker compose up -d
dockersand run --egress <app>
```

There are two configurations, picked in `docker-compose.yml`:

* `squid.permissive.conf` (the default) allows everything except your private network and the host.
* `squid.conf` only allows major inference providers, GitHub, npm and PyPI. You'll most likely need to adjust it.

To allow access to a service on the host, such as an inference provider, uncomment the
`http_access allow host_services` rules, and set the port in `host_ports`. Your host's firewall will treat this traffic
like any other, so you may need to open up some ports.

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
