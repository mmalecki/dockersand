#!/usr/bin/env bash
set -euo pipefail

bd=/usr/local/libexec/beads/bd

# Keeps the sandbox's beads database in step with the remote's, which lives
# under refs/dolt/data, where beads itself doesn't:
# * A fresh clone has the project's tracked .beads/, but not its database. Left
#   alone, the first bd prime (run by the agents' session start hooks) creates
#   an empty one instead, with history unrelated to the remote's, which bd dolt
#   pull can't merge and bd bootstrap then reports as already set up. Bootstrap
#   from the remote first.
# * Nothing pulls when a session starts, so a resumed one would work from
#   memories as old as its last pull, and its edits to them would lose to the
#   remote's on the next pull. Pull then, best-effort.

case "${1:-}" in
  init | bootstrap | help | version | completion | -h | --help | -V | --version) exec "$bd" "$@" ;;
esac
# Set for the wrapper's own bd calls, whose git hooks may call bd again
[[ -z "${DOCKERSAND_BEADS:-}" ]] || exec "$bd" "$@"

session_start=0
case "${1:-} ${2:-}" in
  "prime "* | "codex-hook SessionStart") session_start=1 ;;
esac

beads_dir="${BEADS_DIR:-}"
if [[ -z "$beads_dir" ]]; then
  dir="$PWD"
  while [[ ! -d "$dir/.beads" && "$dir" != / ]]; do dir="${dir%/*}"; dir="${dir:-/}"; done
  beads_dir="$dir/.beads"
fi
# Only the embedded mode, the default, keeps its database in .beads. A
# worktree's .beads redirects to the main checkout's, which bd resolves.
if [[ ! -f "$beads_dir/metadata.json" || -e "$beads_dir/redirect" ]] \
  || [[ "$(jq -r '.dolt_mode // "embedded"' "$beads_dir/metadata.json" 2>/dev/null)" != embedded ]]; then
  exec "$bd" "$@"
fi
if [[ -e "$beads_dir/embeddeddolt" ]] && (( ! session_start )); then
  exec "$bd" "$@"
fi

# Agents' hooks and their own bd calls can start at once, so one bootstraps or
# pulls while the others wait for it. .beads/.gitignore ignores *.lock.
exec {lock}>"$beads_dir/dockersand.lock"
flock "$lock"
# To stderr, from /dev/null: hooks like bd prime --hook-json answer on stdout,
# and read their input from stdin
if [[ ! -e "$beads_dir/embeddeddolt" ]]; then
  echo "dockersand: no beads database in $beads_dir yet, running bd bootstrap" >&2
  if ! DOCKERSAND_BEADS=0 "$bd" bootstrap --yes </dev/null >&2; then
    cat >&2 <<EOF
dockersand: bd bootstrap failed, so this bd command didn't run, to keep it from
creating an empty database that the remote's history can't be merged into. If
the remote needs SSH, run the sandbox with --ssh. To skip this check, run
DOCKERSAND_BEADS=0 bd $*
EOF
    exit 1
  fi
elif ! DOCKERSAND_BEADS=0 timeout 60 "$bd" dolt pull </dev/null >&2; then
  echo "dockersand: bd dolt pull failed, carrying on with the local beads database" >&2
fi
exec {lock}>&-
exec "$bd" "$@"
