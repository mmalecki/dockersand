# shellcheck shell=bash
# Sourced by the bundled agent hooks

# --mount is parsed as CSV: quote each field, doubling any '"'
home_mount() {
  local src="$HOME/$1" dst="/home/work/$1"
  printf '%s\n' --mount
  printf 'type=bind,"src=%s","dst=%s"\n' "${src//\"/\"\"}" "${dst//\"/\"\"}"
}

# Create and mount configuration directories relative to the user's home.
mount_dirs() {
  local dir
  for dir in "$@"; do
    mkdir -p "$HOME/$dir"
    home_mount "$dir"
  done
}

agent_stdio() {
  # With only stdin on a terminal (e.g. claude -p ... | jq), a headless
  # app shouldn't wait for keystrokes or mix terminal output into the pipe.
  if [[ "${DOCKERSAND_TTY:-}" == 1 ]]; then
    printf '%s\n' -i -t
  elif [[ ! -t 0 ]]; then
    printf '%s\n' -i
  fi
}
