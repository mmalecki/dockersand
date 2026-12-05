#!/usr/bin/env bash
set -euo pipefail

bd=/usr/local/libexec/beads/bd

# A fresh clone has the project's tracked .beads/, but not its database, which
# lives on the remote under refs/dolt/data. Left alone, the first bd prime (run
# by the agents' SessionStart hooks) creates an empty database instead, with
# history unrelated to the remote's, which bd dolt pull can't merge and bd
# bootstrap then reports as already set up. Bootstrap from the remote first.

# Skipped for commands that set up the database themselves, and inside
# bootstrap, whose git hooks may call bd again.
case "${1:-}" in
  init | bootstrap | help | version | completion | -h | --help | -V | --version) exec "$bd" "$@" ;;
esac
[[ -z "${DOCKERSAND_BEADS_BOOTSTRAP:-}" ]] || exec "$bd" "$@"

beads_dir="${BEADS_DIR:-}"
if [[ -z "$beads_dir" ]]; then
  dir="$PWD"
  while [[ ! -d "$dir/.beads" && "$dir" != / ]]; do dir="${dir%/*}"; dir="${dir:-/}"; done
  beads_dir="$dir/.beads"
fi
# Only the embedded mode, the default, keeps its database in .beads. A
# worktree's .beads redirects to the main checkout's, which bd resolves.
if [[ ! -f "$beads_dir/metadata.json" || -e "$beads_dir/redirect" || -e "$beads_dir/embeddeddolt" ]] \
  || [[ "$(jq -r '.dolt_mode // "embedded"' "$beads_dir/metadata.json" 2>/dev/null)" != embedded ]]; then
  exec "$bd" "$@"
fi

# Agents' hooks and their own bd calls can start at once, so one bootstraps
# while the others wait for it. .beads/.gitignore ignores *.lock.
exec {lock}>"$beads_dir/dockersand-bootstrap.lock"
flock "$lock"
if [[ ! -e "$beads_dir/embeddeddolt" ]]; then
  echo "dockersand: no beads database in $beads_dir yet, running bd bootstrap" >&2
  # To stderr: hooks like bd prime --hook-json answer on stdout
  if ! DOCKERSAND_BEADS_BOOTSTRAP=1 "$bd" bootstrap --yes >&2; then
    cat >&2 <<EOF
dockersand: bd bootstrap failed, so this bd command didn't run, to keep it from
creating an empty database that the remote's history can't be merged into. If
the remote needs SSH, run the sandbox with --ssh. To skip this check, run
DOCKERSAND_BEADS_BOOTSTRAP=0 bd $*
EOF
    exit 1
  fi
fi
exec {lock}>&-
exec "$bd" "$@"
