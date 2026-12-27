# shellcheck shell=bash
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

daemon_pids=()
cleanup() {
  for pid in "${daemon_pids[@]}"; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  rm -rf "$fixture"
}

start_bus() {
  local attempt pid
  dbus-daemon --session --nofork --nopidfile --address="$1" >"$fixture/daemon.log" 2>&1 &
  pid=$!
  daemon_pids+=("$pid")
  for ((attempt = 0; attempt < 40; attempt++)); do
    [[ ! -S "$2" ]] || return 0
    kill -0 "$pid" 2>/dev/null || { cat "$fixture/daemon.log" >&2; fail 'D-Bus daemon exited'; }
    sleep 0.05
  done
  cat "$fixture/daemon.log" >&2
  fail 'D-Bus daemon did not create its socket'
}

# Exercise Docker CSV parsing with a socket whose path has punctuation.
mkdir -p "$repo"
special_socket="$fixture/bus with,colon:and%quote\".sock"
special_address="unix:path=$fixture/bus%20with%2ccolon%3aand%25quote%22.sock"
start_bus "$special_address" "$special_socket"
