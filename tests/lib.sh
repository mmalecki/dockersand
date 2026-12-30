# shellcheck shell=bash
# Shared fixture, fake docker and assertions for the launcher test suites.
# Source it right after `set -euo pipefail`.

# The checkout under test
src="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
launcher="$src/bin/dockersand"
# Directly under /tmp, as D-Bus socket paths have a short length limit
fixture="$(mktemp -d /tmp/dockersand-test.XXXXXX)"
# A suite with more to clean up redefines this
cleanup() { rm -rf "$fixture"; }
trap cleanup EXIT
mkdir -p "$fixture/bin"
export PATH="$fixture/bin:$PATH"

# The project run_sandbox launches from; suites can point it elsewhere
repo="$fixture/repo"

# Hermetic: the developer's own settings must not change what's tested
unset "${!DOCKERSAND_@}" GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG_COUNT
export GIT_CONFIG_GLOBAL="$fixture/gitconfig" GIT_CONFIG_NOSYSTEM=1
export XDG_STATE_HOME="$fixture/state" FAKE_DOCKER_ARGS_FILE="$fixture/args"
# Where the launcher looks for the user's hooks
export XDG_CONFIG_HOME="$fixture/config"
user_hooks="$XDG_CONFIG_HOME/dockersand/hooks"
mkdir -p "$user_hooks"

fail() { echo "FAIL: $*" >&2; exit 1; }

# Retries the command "$@" for up to 20 seconds, until it succeeds
wait_for() {
  local i
  for ((i = 0; i < 100; i++)); do
    "$@" && return 0
    sleep 0.2
  done
  return 1
}

# Makes $1 a git repository with one empty commit
make_repo() {
  mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" -c user.name=Fixture -c user.email=fixture@example.test \
    commit -q --allow-empty -m initial
}

# The name of the directory under sessions/ that holds checkout $1's sessions
checkout_name() {
  printf '%s-%s' "${1##*/}" "$(printf %s "$(realpath "$1")" | sha256sum | cut -c1-8)"
}

# Writes hook $1, a bash script running $2
write_hook() {
  mkdir -p "${1%/*}"
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$1"
  chmod +x "$1"
}

# A docker that captures the docker run argv, so no daemon is needed
install_fake_docker() {
  cat >"$fixture/bin/docker" <<'EOF'
#!/usr/bin/env bash
if [[ "$1 $2" == 'container ls' ]]; then
  [[ -z "${FAKE_DOCKER_LIST_FAIL:-}" ]] || exit 1
  echo "${FAKE_DOCKER_NAMES:-}"
  exit 0
fi
# A running egress proxy. Without it, starting one fails.
if [[ "$1" != run && "${FAKE_EGRESS_PROXY:-}" == 1 ]]; then
  case "$1 $3" in
    'inspect {{.State.Running}}') echo true ;;
    inspect*) echo 172.30.0.2 ;;
    cp*.conf) echo "$3" >"$FAKE_DOCKER_ARGS_FILE.profile" ;;
    create*) printf '%s\0' "$@" >"$FAKE_DOCKER_ARGS_FILE.forwarder" ;;
  esac
  exit 0
fi
if [[ "$1" == run && "$2" != -d ]]; then
  # Egress networks end in the launcher's PID, which exec keeps
  printf '%s\0' "${@/%-$$/-PID}" >"$FAKE_DOCKER_ARGS_FILE"
  printf '%s' "${GH_TOKEN-unset}" >"$FAKE_DOCKER_ARGS_FILE.gh-token"
  printf '%s' "$PATH" >"$FAKE_DOCKER_ARGS_FILE.path"
  # Stay up, as a sandbox would, until the test removes the hold file
  while [[ -n "${FAKE_DOCKER_HOLD:-}" && -e "$FAKE_DOCKER_HOLD" ]]; do sleep 0.2; done
  exit 0
fi
exit 1
EOF
  chmod +x "$fixture/bin/docker"
}

# Splits "[NAME=value...] [args...]" into env_args and cli_args. Launches are
# in mount mode unless the assignments set DOCKERSAND_GIT_STRATEGY.
split_env() {
  env_args=(DOCKERSAND_GIT_STRATEGY=mount)
  while [[ "${1:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
    env_args+=("$1")
    shift
  done
  cli_args=("$@")
}

# Launches from $repo with "[NAME=value...] [run arguments]", by default
# `test env`, and sets args to the captured docker run argv. Off a terminal,
# so hooks get DOCKERSAND_TTY=0 even when the tests run on one.
run_sandbox() {
  split_env "$@"
  (( ${#cli_args[@]} )) || cli_args=(test env)
  (cd "$repo" && env "${env_args[@]}" "$launcher" run "${cli_args[@]}") \
    </dev/null 2>"$fixture/stderr" || { cat "$fixture/stderr" >&2; fail "launcher failed: $*"; }
  mapfile -d '' -t args <"$FAKE_DOCKER_ARGS_FILE"
}

# Like run_sandbox, but expect exactly the previous launch's docker argv.
expect_same_launch() {
  cp "$FAKE_DOCKER_ARGS_FILE" "$fixture/previous-args"
  run_sandbox "$@"
  cmp -s "$fixture/previous-args" "$FAKE_DOCKER_ARGS_FILE" || fail "docker run arguments changed for: $*"
}

# Fails unless the launcher, given "[NAME=value...] [its arguments]", refuses
# without calling docker run. Its diagnostics are left in $fixture/stderr.
expect_rejected() {
  split_env "$@"
  rm -f "$FAKE_DOCKER_ARGS_FILE"
  if (cd "$repo" && env "${env_args[@]}" "$launcher" "${cli_args[@]}") </dev/null >/dev/null 2>"$fixture/stderr"; then
    fail "accepted: $*"
  fi
  [[ ! -e "$FAKE_DOCKER_ARGS_FILE" ]] || fail "docker run called for: $*"
}

assert_arg() {
  local arg
  for arg in "${args[@]}"; do
    [[ "$arg" != "$1" ]] || return 0
  done
  fail "missing argument: $1"
}

assert_no_arg() {
  local arg
  for arg in "${args[@]}"; do
    [[ "$arg" != "$1" ]] || fail "unexpected argument: $1"
  done
}

# Fails if any argument matches the glob $1
assert_no_arg_matching() {
  local arg
  for arg in "${args[@]}"; do
    # shellcheck disable=SC2053  # Unquoted on purpose: $1 is a pattern
    [[ "$arg" != $1 ]] || fail "unexpected argument matching $1: $arg"
  done
}
