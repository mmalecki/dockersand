#!/usr/bin/env bash
# Optional live test: bash tests/dbus-integration.sh <agents-based-image>
set -euo pipefail

# shellcheck source=tests/dbus-fixture.sh
source "$(dirname "$0")/dbus-fixture.sh"

image="${1:-agents}"
export DBUS_SESSION_BUS_ADDRESS="$special_address" DOCKERSAND_DBUS=1 DOCKERSAND_GIT_STRATEGY=mount
host_id="$(dbus-send --session --print-reply --dest=org.freedesktop.DBus \
  /org/freedesktop/DBus org.freedesktop.DBus.GetId | sed -n 's/^ *string "\(.*\)"$/\1/p')"
cd "$repo"
sandbox_id="$(DOCKERSAND_ENTRYPOINT=dbus-send "$launcher" run "$image" \
  --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.GetId \
  | sed -n 's/^ *string "\(.*\)"$/\1/p')"
[[ -n "$host_id" && "$sandbox_id" == "$host_id" ]]
echo 'PASS: sandbox authenticates to the same private bus as the host'
DOCKERSAND_ENTRYPOINT=bash "$launcher" run "$image" -c 'set -e; notify-send --version; secret-tool lookup --help >/dev/null'
echo 'PASS: notification and Secret Service clients are available'
