# Networking

By default, the sandbox can access the internet, your local network, and the host.

## Egress filtering

`--egress` puts the sandbox in a network with no route to the outside, except through a Squid proxy for HTTP and SSH.
It needs Docker Engine 29 or newer.

```sh
dockersand run --egress <app>          # the permissive profile
dockersand run --egress agents <app>
```

A profile is a Squid configuration file. Two are bundled:

* `permissive` (the default) blocks the addresses in `private.acl`: the host, your local network and cloud metadata.
  Public addresses, including the host's public IP, are allowed.
* `agents` only allows major inference providers, GitHub, npm and PyPI.

Without a profile, `--egress` keeps the one in `DOCKERSAND_EGRESS`, if any. The word after it is the profile if there's
one by that name, and the app otherwise. To run an app named like a profile, such as the `agents` image, name both:
`--egress permissive agents`.

### Your own profiles

Put them in `~/.config/dockersand/egress/<profile>.conf` (or under `$XDG_CONFIG_HOME`). One named like a bundled profile
replaces it. The easiest way to start is from a copy of a bundled one:

```sh
mkdir -p ~/.config/dockersand/egress
cp <prefix>/share/dockersand/egress/agents.conf ~/.config/dockersand/egress/
```

A profile has to listen on port 3128. It can use the bundled `/etc/squid/private.acl`, but no other files.

### The proxy

The first sandbox to use a profile starts its proxy, in a container named `dockersand-<profile>`. It's shared by all
sandboxes with that profile, and keeps running after they quit. Each sandbox has its own network with the proxy, so they
can't reach each other. For that to hold through the proxy too, keep `http_access deny private` in your own profiles.

Changes to a profile apply from the next launch with it, including to the sandboxes already running. There's one proxy
per profile name on a Docker daemon, so if several users share the daemon, the profile of whoever launched last applies
to all of them.

To see what was denied, or replace the proxy with one from a newer image (sandboxes using it lose network access):

```sh
docker logs dockersand-<profile> 2>&1 | grep DENIED
docker pull ubuntu/squid && docker rm -fv dockersand-<profile>
```

### Inference on the host

In your copy of the profile, set `host_ports` to the service's port and uncomment
`http_access allow host_services host_ports`.

For example, point your client at `http://host.docker.internal:9931/v1`. The client must use the HTTP proxy.
Squid resolves the name to Docker's `host-gateway`, normally the host address on the default bridge (`docker0`).
The service must listen on that address (not just `127.0.0.1`) and the host firewall must allow the connection from the
proxy.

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
