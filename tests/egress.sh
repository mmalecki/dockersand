#!/usr/bin/env bash
# Only on a disposable daemon: the launcher uses fixed proxy names.
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
image="${1:?expected the image built from tests/Dockerfile}"
profiles="$XDG_CONFIG_HOME/dockersand/egress"
uplink="dockersand-test-uplink-$$"
origin="dockersand-test-origin-$$"
mkdir -p "$repo" "$profiles"
cd "$repo"

server_sandbox=""
cleanup() {
  [[ -z "$server_sandbox" ]] || { kill "$server_sandbox"; wait "$server_sandbox"; } || true
  docker rm -fv dockersand-egress-permissive dockersand-egress-agents "$origin" >/dev/null 2>&1 || true
  docker network ls -q --filter label=dockersand.proxy | xargs -r docker network rm >/dev/null || true
  docker network rm "$uplink" >/dev/null 2>&1 || true
  rm -rf "$fixture"
}

# Runs "$@" in a sandbox using $profile
client() {
  "$launcher" run --egress "$profile" "$image" "$@" </dev/null
}

request() {
  client curl -sS --max-time 5 "$@"
}

denied() {
  local status
  status="$(request -o /dev/null -w '%{http_code}' "$1")"
  [[ "$status" == 403 ]] || fail "expected Squid to deny $1, got $status"
}

unreachable() {
  client sh -ec '
    if curl --noproxy "*" --max-time 3 -s -o /dev/null "$1"; then
      echo "reachable without Squid: $1" >&2
      exit 1
    fi
  ' sh "$1"
}

test_host_inference() (
  local host url=http://host.docker.internal:9931/models profile=permissive
  host="$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' bridge)"
  mkdir "$fixture/www"
  echo 'test model' >"$fixture/www/models"
  python3 -m http.server 9931 --bind "$host" --directory "$fixture/www" &
  server=$!
  trap 'kill "$server" || true' EXIT
  wait_for curl --noproxy '*' -fs -o /dev/null "http://$host:9931/models" || fail 'host fixture did not start'
  denied "$url"

  sed 's/^# http_access allow host_services/http_access allow host_services/' \
    "$src/share/dockersand/egress/permissive.conf" >"$profiles/permissive.conf"
  [[ "$(request "$url")" == 'test model' ]] || fail 'host service unavailable through Squid'
  denied http://host.docker.internal:9932/models
  unreachable "http://$host:9931/models"
  rm "$profiles/permissive.conf"
  denied "$url"
  echo 'PASS: --egress allows host inference only through Squid and only when configured'
)

# The host's end of a sandbox's network has a link-local address. From a
# container without gVisor, as that has its own network stack.
test_network_does_not_reach_the_host() (
  local profile=permissive network addresses address
  python3 -m http.server 9932 --bind :: --directory "$fixture" >/dev/null 2>&1 &
  server=$!
  trap 'kill "$server" || true' EXIT
  client true
  network="$(docker network ls -q --filter label=dockersand.proxy=dockersand-egress-permissive)"
  addresses="$(ip -o addr show dev "dm-$network" | awk '{ sub("/.*", "", $4); print $4 }')"
  [[ -n "$addresses" ]] || fail 'the host has no address to test'
  for address in $addresses; do
    wait_for curl -gs -o /dev/null "http://[$address%25dm-$network]:9932/" || fail "host service is not listening on $address"
    if docker run --rm --network "$network" "$image" curl -gs --max-time 3 -o /dev/null "http://[$address%25eth0]:9932/"; then
      fail "host service reachable on $address"
    fi
  done
  echo "PASS: the host isn't reachable from a sandbox's network"
)

# Two sandboxes started together, with no proxy running yet
test_sessions_share_a_proxy_but_no_network() {
  local profile=permissive address network other server status
  docker rm -fv dockersand-egress-permissive >/dev/null 2>&1 || true
  "$launcher" run --egress permissive "$image" \
    sh -c 'hostname -i | tr " " "\n" | grep -F . >address; exec busybox httpd -f -p 8000' </dev/null &
  server_sandbox=$!
  request -o /dev/null http://10.0.0.1/ || fail 'concurrent launch failed'
  wait_for test -s address || fail 'first sandbox did not start'
  address="$(<address)"
  [[ "$(docker ps -q --filter name=^dockersand-egress-permissive$ | wc -l)" == 1 ]] || fail 'expected one proxy'

  network="$(docker network ls -q --filter "name=^dockersand-egress-permissive-$server_sandbox$")"
  [[ -n "$network" ]] || fail 'no network for the first sandbox'
  docker run --rm --network "$network" "$image" \
    curl -s --retry-connrefused --retry 5 --max-time 3 -o /dev/null "http://$address:8000/" ||
    fail 'the first sandbox is not listening'
  unreachable "http://$address:8000/"
  denied "http://$address:8000/"
  other="$(docker network ls -q --filter label=dockersand.proxy=dockersand-egress-permissive | grep -vx "$network")"
  if docker run --rm --user root --cap-add NET_ADMIN --network "$other" "$image" \
    sh -ec 'ip route add "$1" dev eth0; curl -s --max-time 3 -o /dev/null "http://$1:8000/"' sh "$address"; then
    fail "sandboxes' networks are connected"
  fi
  # Or one could become the IPv6 router of the proxy, and so of all the others
  [[ "$(docker exec dockersand-egress-permissive sh -c 'sort -u /proc/sys/net/ipv6/conf/eth*/accept_ra')" == 0 ]] ||
    fail 'the proxy accepts router advertisements'
  # Or they could route through the proxy, given NET_ADMIN
  [[ "$(docker exec dockersand-egress-permissive cat /proc/sys/net/ipv4/ip_forward /proc/sys/net/ipv6/conf/all/forwarding)" == $'0\n0' ]] ||
    fail 'the proxy forwards packets'

  docker stop dockersand-egress-permissive >/dev/null
  request -o /dev/null http://10.0.0.1/ || fail 'launch with a stopped proxy failed'
  server="$(docker ps -q --filter "network=$network" --filter "ancestor=$image")"
  status="$(docker exec "$server" curl -s --max-time 5 -o /dev/null -w '%{http_code}' http://10.0.0.1/ || true)"
  [[ "$status" == 403 ]] || fail "running sandbox lost the restarted proxy, got $status"

  kill "$server_sandbox"
  wait "$server_sandbox" || true
  server_sandbox=""
  request -o /dev/null http://10.0.0.1/
  # Only the last launch's is left
  [[ "$(docker network ls -q --filter label=dockersand.proxy=dockersand-egress-permissive | wc -l)" == 1 ]] ||
    fail 'networks of earlier sandboxes were not removed'
  echo "PASS: sandboxes share a proxy, and keep it over a restart, but can't reach each other, and leave no networks behind"
}

test_published_port() {
  local profile=permissive network address
  "$launcher" run --egress permissive -p 18000:8000 -p 18001-18002:8001-8002/tcp "$image" \
    sh -c 'echo published >marker.txt; exec busybox httpd -f -p 8002' </dev/null &
  server_sandbox=$!
  network="dockersand-egress-permissive-$server_sandbox"
  wait_for curl --noproxy '*' -fs -o /dev/null http://127.0.0.1:18002/marker.txt || fail 'published port is not reachable'
  [[ "$(docker port "$network" 8002)" == 127.0.0.1:18002 ]] || fail 'published beyond loopback'

  # The other sandbox can't get in through the forwarder, on either network
  for address in $(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$network"); do
    unreachable "http://$address:8002/marker.txt"
    denied "http://$address:8002/marker.txt"
  done
  [[ "$(docker exec "$network" cat /proc/sys/net/ipv4/ip_forward /proc/sys/net/ipv6/conf/all/forwarding)" == $'0\n0' ]] ||
    fail 'the forwarder forwards packets'
  if "$launcher" run --egress permissive -p 18000:8000 "$image" true </dev/null 2>"$fixture/stderr"; then
    fail 'launched with a taken port'
  fi
  grep -Fq 'port is already allocated' "$fixture/stderr" || fail 'missing taken port diagnostic'
  if "$launcher" run --egress permissive -p 8000 localhost:1/missing </dev/null 2>/dev/null; then
    fail 'launched a missing image'
  fi

  kill "$server_sandbox"
  wait "$server_sandbox" || true
  server_sandbox=""
  # shellcheck disable=SC2016  # Expanded by the inner shell
  wait_for sh -c '[ -z "$(docker ps -aq --filter ancestor=alpine/socat)" ]' || fail 'a forwarder was left behind'
  echo 'PASS: -p works with --egress, for the host only, until the sandbox quits'
}

test_broken_profile_is_not_loaded() {
  local profile=permissive attempt
  docker rm -fv dockersand-egress-permissive >/dev/null
  echo bogus >"$profiles/permissive.conf"
  for attempt in 1 2; do
    if request http://10.0.0.1/ 2>"$fixture/stderr"; then fail "launched with a broken profile ($attempt)"; fi
    grep -Fq "unable to load $profiles/permissive.conf" "$fixture/stderr" || fail 'missing profile diagnostic'
  done
  rm "$profiles/permissive.conf"
  denied http://10.0.0.1/
  echo bogus >"$profiles/permissive.conf"
  if client true 2>/dev/null; then fail 'reloaded a broken profile'; fi
  rm "$profiles/permissive.conf"
  denied http://10.0.0.1/
  echo "PASS: a broken profile fails the launch, and doesn't replace the one in use"
}

# Documentation addresses stand in for public IPv4 and IPv6 destinations
start_origin() {
  docker network create --internal --ipv6 --subnet 192.0.2.0/24 --subnet 2001:db8:1::/64 "$uplink" >/dev/null
  ssh-keygen -q -t ed25519 -N '' -f client
  docker run -d --name "$origin" --user root --network "$uplink" --ip 192.0.2.10 --ip6 2001:db8:1::10 \
    -e "CLIENT_KEY=$(<client.pub)" "$image" sh -ec '
      mkdir -p /run/sshd /root/.ssh /www
      echo "$CLIENT_KEY" >/root/.ssh/authorized_keys
      ssh-keygen -A
      git init -q --bare /repo.git
      /usr/sbin/sshd
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
        -subj /CN=github.com -keyout /key -out /cert
      cd /www
      echo "local origin" >marker.txt
      busybox httpd -p 80
      exec openssl s_server -accept 443 -cert /cert -key /key -quiet -WWW
    ' >/dev/null
  wait_for docker exec "$origin" sh -c 'nc -z 127.0.0.1 22 && nc -z 127.0.0.1 80 && nc -z 127.0.0.1 443' ||
    fail 'origin did not start'
}

# Swaps the uplink of $profile's proxy for the origin's network, with no way out
use_origin() {
  local proxy="dockersand-egress-$profile"
  client true
  docker network disconnect bridge "$proxy"
  docker network connect "$uplink" "$proxy"
  docker exec -i "$proxy" sh -c 'cat >>/etc/hosts && squid -k reconfigure -f /etc/squid/profile.conf 2>/dev/null' <<'HOSTS'
192.0.2.10 github.com unlisted.test
2001:db8:1::10 v6.github.com
10.1.2.3 private.github.com
10.1.2.4 ssh.github.com
fd00::123 internal.github.com
169.254.42.42 metadata.github.com
HOSTS
}

# A missing route, DNS failure or a closed port isn't a proxy denial. curl
# reports a failed CONNECT separately from the destination's HTTP response.
connect_denied() {
  local status
  status="$(request -kso /dev/null -w '%{http_connect}' "https://$1/" || true)"
  [[ "$status" == 403 ]] || fail "expected Squid to deny CONNECT to $1, got $status"
}

test_policy() {
  use_origin
  [[ "$(request http://github.com/marker.txt)" == 'local origin' ]] || fail "$profile: HTTP"
  [[ "$(request http://v6.github.com/marker.txt)" == 'local origin' ]] || fail "$profile: IPv6"
  [[ "$(request -k https://github.com/marker.txt)" == 'local origin' ]] || fail "$profile: HTTPS CONNECT"
  # Keep the launcher's ProxyCommand. Only the test key and host key cache are local.
  client sh -ec '
    export GIT_SSH_COMMAND="$GIT_SSH_COMMAND -i ./client -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=./known_hosts.$1"
    git ls-remote ssh://root@github.com/repo.git
  ' sh "$profile"
  echo "PASS: $profile allows HTTP, IPv6, HTTPS and Git over SSH through Squid"

  # Even allowlisted names must not resolve to private or link-local addresses.
  denied http://private.github.com/
  denied http://internal.github.com/
  denied http://metadata.github.com/
  connect_denied private.github.com:443
  connect_denied ssh.github.com:22
  echo "PASS: $profile denies private destinations, including CONNECT to allowlisted names"
}

test_permissive_policy() {
  local profile=permissive
  test_policy
  [[ "$(request -k https://unlisted.test/marker.txt)" == 'local origin' ]] || fail 'unlisted public name denied'
  unreachable http://192.0.2.10/marker.txt
  unreachable 'http://[2001:db8:1::10]/marker.txt'
  echo 'PASS: unlisted public destinations work through permissive, not directly'
}

test_agents_policy() {
  local profile=agents
  test_policy
  denied http://unlisted.test/
  connect_denied unlisted.test:443
  connect_denied v6.github.com:22
  connect_denied github.com:8443
  echo 'PASS: agents denies unlisted destinations and CONNECT ports'
}

test_host_inference
test_network_does_not_reach_the_host
test_sessions_share_a_proxy_but_no_network
test_published_port
test_broken_profile_is_not_loaded
start_origin
# Each has its own proxy
test_permissive_policy &
permissive=$!
test_agents_policy &
agents=$!
wait "$permissive"
wait "$agents"
