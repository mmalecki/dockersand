#!/usr/bin/env bash
# Only on a disposable daemon: the launcher uses fixed proxy and network names.
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
export TEST_IMAGE="${1:?expected the image built from tests/Dockerfile}"
export COMPOSE_PROJECT_NAME="dockersand-test-$$"
export COMPOSE_FILE="$fixture/proxy/docker-compose.yml"
cp -R "$src/egress-proxy" "$fixture/proxy"
mkdir "$repo"
cd "$repo"

cleanup() {
  docker compose down
  rm -rf "$fixture"
}

client() {
  "$launcher" run --egress "$TEST_IMAGE" "$@" </dev/null
}

# Squid may not yet be listening when Compose returns.
request() {
  client curl -sS --max-time 5 --retry-connrefused --retry 5 --retry-max-time 15 "$@"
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
  local host network addresses url=http://host.docker.internal:9931/models
  host="$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' bridge)"
  mkdir "$fixture/www"
  echo 'test model' >"$fixture/www/models"
  python3 -m http.server 9931 --bind "$host" --directory "$fixture/www" &
  server=$!
  trap 'kill "$server" || true' EXIT
  wait_for curl --noproxy '*' -fs -o /dev/null "http://$host:9931/models" || fail 'host fixture did not start'
  docker compose up -d
  network="$(docker network inspect -f '{{.Id}}' dockersand-internal)"
  addresses="$(ip -o addr show dev "br-${network:0:12}")"
  [[ -z "$addresses" ]] || fail "internal bridge has host addresses: $addresses"
  denied "$url"

  sed -i 's/^# http_access allow host_services/http_access allow host_services/' "$fixture/proxy/squid.permissive.conf"
  docker compose up -d --force-recreate
  [[ "$(request "$url")" == 'test model' ]] || fail 'host service unavailable through Squid'
  denied http://host.docker.internal:9932/models
  unreachable "http://$host:9931/models"
  echo 'PASS: --egress allows host inference only through Squid and only when configured'
)

# A missing route, DNS failure or a closed port isn't a proxy denial. curl
# reports a failed CONNECT separately from the destination's HTTP response.
connect_denied() {
  local status
  status="$(request -kso /dev/null -w '%{http_connect}' "https://$1/" || true)"
  [[ "$status" == 403 ]] || fail "expected Squid to deny CONNECT to $1, got $status"
}

test_policy() {
  local config="$1"
  cp "$src/egress-proxy/$config" "$fixture/proxy/squid.permissive.conf"
  docker compose up -d --force-recreate dockersand-egress-proxy
  [[ "$(request http://github.com/marker.txt)" == 'local origin' ]] || fail "$config: HTTP"
  [[ "$(request http://v6.github.com/marker.txt)" == 'local origin' ]] || fail "$config: IPv6"
  [[ "$(request -k https://github.com/marker.txt)" == 'local origin' ]] || fail "$config: HTTPS CONNECT"
  # Keep the launcher's ProxyCommand. Only the test key and host key cache are local.
  client sh -ec '
    export GIT_SSH_COMMAND="$GIT_SSH_COMMAND -i ./client -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=./known_hosts"
    git ls-remote ssh://root@github.com/repo.git
  '
  echo "PASS: $config allows HTTP, IPv6, HTTPS and Git over SSH through Squid"

  # Even allowlisted names must not resolve to private or link-local addresses.
  denied http://private.github.com/
  denied http://internal.github.com/
  denied http://metadata.github.com/
  connect_denied private.github.com:443
  connect_denied ssh.github.com:22
  echo "PASS: $config denies private destinations, including CONNECT to allowlisted names"
}

test_host_inference
docker compose down
# Replace the uplink, not the sandbox network. Neither network has a route out.
export COMPOSE_FILE="$COMPOSE_FILE:$src/tests/egress.yml"
ssh-keygen -q -t ed25519 -N '' -f client
cp client.pub "$fixture/proxy/"
docker compose up --wait --wait-timeout 30 origin

test_policy squid.permissive.conf
[[ "$(request -k https://unlisted.test/marker.txt)" == 'local origin' ]] || fail 'unlisted public name denied'
unreachable http://192.0.2.10/marker.txt
unreachable 'http://[2001:db8:1::10]/marker.txt'
echo 'PASS: unlisted public destinations work through permissive Squid, not directly'

test_policy squid.conf
denied http://unlisted.test/
connect_denied unlisted.test:443
connect_denied v6.github.com:22
connect_denied github.com:8443
echo 'PASS: strict Squid denies unlisted destinations and CONNECT ports'
