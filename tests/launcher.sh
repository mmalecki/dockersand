#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

export FAKE_GCLOUD_TOKEN_FILE="$fixture/gcloud-token"
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE EMAIL
unset GH_TOKEN XDG_RUNTIME_DIR

install_fake_docker
cat >"$fixture/bin/gcloud" <<'EOF'
#!/usr/bin/env bash
[[ -z "${FAKE_GCLOUD_FAIL:-}" && ! -e "$FAKE_GCLOUD_TOKEN_FILE.fail" ]] || exit 1
case "$*" in
  "auth print-access-token") cat "$FAKE_GCLOUD_TOKEN_FILE" 2>/dev/null || echo fake-token ;;
  "config get project") echo fake-project ;;
  *) exit 1 ;;
esac
EOF
cat >"$fixture/bin/gh" <<'EOF'
#!/usr/bin/env bash
[[ -z "${FAKE_GH_FAIL:-}" && "$*" == "auth token" ]] || exit 1
echo gho_fake
EOF
chmod +x "$fixture/bin/gcloud" "$fixture/bin/gh"
make_repo "$repo"
checkout_name="$(checkout_name "$repo")"

assert_identity() {
  assert_arg "GIT_AUTHOR_NAME=$1"
  assert_arg "GIT_AUTHOR_EMAIL=$2"
  assert_arg "GIT_COMMITTER_NAME=${3:-$1}"
  assert_arg "GIT_COMMITTER_EMAIL=${4:-$2}"
}

# Sets values to each value of docker run option $1, in order
option_values() {
  local i
  values=()
  for i in "${!args[@]}"; do
    [[ "${args[$i]}" != "$1" ]] || values+=("${args[$((i + 1))]}")
  done
}

# The token directory, from the gcloud --mount value in args
gcloud_token_dir() {
  local arg
  token_dir=""
  for arg in "${args[@]}"; do
    [[ "$arg" != *'","dst=/run/secrets/gcloud",readonly' ]] || token_dir="${arg#type=bind,\"src=}"
  done
  token_dir="${token_dir%\",\"dst=/run/secrets/gcloud\",readonly}"
}

# The tests below run in the order they're called at the end of this file,
# and some build on Git config, sessions or launches left by earlier ones.

test_repository_identity_without_global_config() {
  git -C "$repo" config user.name 'Repository Only'
  git -C "$repo" config user.email repository@example.test
  run_sandbox
  assert_identity 'Repository Only' repository@example.test
  assert_no_arg --label
  echo 'PASS: repository-only identity without global config'
  git -C "$repo" config --remove-section user
}

test_global_identity_and_default_isolation() {
  git config --global user.name 'Global Name'
  git config --global user.email global@example.test
  run_sandbox
  assert_identity 'Global Name' global@example.test
  assert_arg --runtime=runsc
  assert_arg --init
  assert_arg no-new-privileges
  assert_no_arg SYS_ADMIN
  assert_no_arg DOCKERSAND_DIND=1
  echo 'PASS: global identity and default isolation'
}

test_repository_identity_overrides_global() {
  git -C "$repo" config user.name 'Local Name'
  git -C "$repo" config user.email local@example.test
  run_sandbox
  assert_identity 'Local Name' local@example.test
  echo 'PASS: repository config overrides global identity'
}

test_clone_session() {
  local session_dir="$XDG_STATE_HOME/dockersand/sessions/$checkout_name/identity"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=identity
  assert_identity 'Local Name' local@example.test
  assert_arg io.dockersand.session=identity
  assert_arg "io.dockersand.directory=$session_dir"
  echo 'PASS: clone strategy uses the host checkout identity'

  assert_arg "type=bind,\"src=$session_dir/repos\",\"dst=/home/work/repos\""
  assert_arg "type=bind,\"src=$session_dir/tmp\",\"dst=/tmp\""
  [[ -d "$session_dir/repos/$(basename "$repo")/.git" ]] || fail 'clone is not under the session repos directory'
  [[ "$(stat -c %a "$session_dir")" == 700 ]] || fail 'session directory is not private'
  [[ "$(stat -c %a "$session_dir/tmp")" == 1777 ]] || fail 'session tmp is not 1777'
  echo 'PASS: clone sessions keep repos and /tmp under one private session directory'

  cp "$FAKE_DOCKER_ARGS_FILE" "$fixture/persistent-tmp-args"
  touch "$session_dir/tmp/scratch"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=identity DOCKERSAND_EPHEMERAL_TMP=1
  assert_no_arg "type=bind,\"src=$session_dir/tmp\",\"dst=/tmp\""
  assert_arg "type=bind,\"src=$session_dir/repos\",\"dst=/home/work/repos\""
  # Empty selects the default strategy
  expect_same_launch DOCKERSAND_GIT_STRATEGY= DOCKERSAND_EPHEMERAL_TMP=0 --session identity --ephemeral-tmp test env
  [[ -e "$session_dir/tmp/scratch" ]] || fail 'an ephemeral run removed the saved /tmp'
  run_sandbox
  assert_no_arg_matching '*"dst=/tmp"*'
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=identity DOCKERSAND_EPHEMERAL_TMP=0
  cmp -s "$fixture/persistent-tmp-args" "$FAKE_DOCKER_ARGS_FILE" || fail 'resuming changed the session /tmp mount'
  echo 'PASS: --ephemeral-tmp opts out of the session /tmp, which mount mode never has'

  expect_same_launch DOCKERSAND_SESSION=ignored --session identity --git-strategy clone -- test env
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=identity run --egress permissive test
  [[ -d "$session_dir/repos/$(basename "$repo")/.git" ]] || fail 'failed launch removed a session it resumed'
  echo 'PASS: --session overrides the environment and resumes the same clone'
}

# A local clone would copy the whole object store
test_clone_holds_only_committed_history() {
  local staged stashed detached clone
  echo staged-only >"$repo/staged"
  git -C "$repo" add staged
  staged="$(git -C "$repo" rev-parse :staged)"
  git -C "$repo" rm -q --cached staged
  git -C "$repo" add staged
  git -C "$repo" stash -q
  stashed="$(git -C "$repo" rev-parse 'stash@{0}')"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=objects
  clone="$XDG_STATE_HOME/dockersand/sessions/$checkout_name/objects/repos/$(basename "$repo")"
  [[ "$(git -C "$clone" rev-parse HEAD)" == "$(git -C "$repo" rev-parse HEAD)" ]] || fail 'clone is not at the checkout HEAD'
  ! git -C "$clone" cat-file -e "$staged" 2>/dev/null || fail 'clone holds a blob that was only staged'
  ! git -C "$clone" cat-file -e "$stashed" 2>/dev/null || fail 'clone holds a stash'
  git -C "$repo" stash drop -q

  # A detached HEAD that no branch reaches, in a linked worktree
  git -C "$repo" worktree add -q --detach "$fixture/detached"
  git -C "$fixture/detached" commit -q --allow-empty -m 'Detached only'
  detached="$(git -C "$fixture/detached" rev-parse HEAD)"
  (repo="$fixture/detached"; run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=detached)
  clone="$(echo "$XDG_STATE_HOME"/dockersand/sessions/detached-*/detached/repos/detached)"
  [[ "$(git -C "$clone" rev-parse HEAD)" == "$detached" ]] || fail 'clone is not at the detached HEAD'
  if git -C "$clone" symbolic-ref -q HEAD; then fail 'clone is not detached'; fi
  git -C "$repo" worktree remove --force "$fixture/detached"
  echo 'PASS: clones hold committed history only, including a detached worktree HEAD'
}

# Launches like run_sandbox, from the repo's subdirectory $1
run_sandbox_in() {
  local repo="$repo/$1"
  shift
  run_sandbox "$@"
}

# Fails unless the clone's file $1 is a regular file holding $2
assert_copied() {
  [[ -f "$clone/$1" && ! -L "$clone/$1" && "$(<"$clone/$1")" == "$2" ]] || fail "$1 not copied into the clone"
}

test_copy_files_into_clone() {
  local work_dir clone
  mkdir -p "$repo/tracked" "$repo/untracked/deeper"
  touch "$repo/tracked/committed"
  git -C "$repo" add tracked/committed
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.test commit -q -m 'Tracked directory'
  echo root >"$repo/.env"
  echo tracked >"$repo/tracked/.env"
  echo deeper >"$repo/untracked/deeper/.env"
  echo linked >"$fixture/link-target"
  ln -s "$fixture/link-target" "$repo/linked.env"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone --session copies --cp .env --cp tracked/.env --cp linked.env test env
  clone="$XDG_STATE_HOME/dockersand/sessions/$checkout_name/copies/repos/$(basename "$repo")"
  assert_copied .env root
  assert_copied tracked/.env tracked
  # A link is copied as its target, under its own name
  assert_copied linked.env linked

  # From the subdirectory, and again on resuming: each launch copies anew
  echo changed >"$repo/.env"
  echo changed >"$repo/tracked/.env"
  run_sandbox_in tracked DOCKERSAND_GIT_STRATEGY=clone --session copies --cp .env --cp ../.env test env
  assert_copied .env changed
  assert_copied tracked/.env changed

  # An untracked directory the clone lacks, which --cp makes, so the sandbox
  # starts in it
  work_dir="/home/work/repos/$(basename "$repo")/untracked/deeper"
  run_sandbox_in untracked/deeper DOCKERSAND_GIT_STRATEGY=clone --session copies --cp "$repo/untracked/deeper/.env" test env
  assert_copied untracked/deeper/.env deeper
  assert_arg "$work_dir/"
  echo 'PASS: --cp copies files to their paths in the clone, from the current directory, on every launch'

  local -a resume=(DOCKERSAND_GIT_STRATEGY=clone run --session copies --cp .env)
  echo saved >"$clone/.env"
  expect_rejected "${resume[@]}" --egress permissive test
  assert_copied .env saved
  expect_rejected FAKE_GH_FAIL=1 "${resume[@]}" --gh test
  assert_copied .env saved
  expect_rejected FAKE_DOCKER_LIST_FAIL=1 "${resume[@]}" test
  assert_copied .env saved
  # A container can outlive the launcher holding the session lock.
  expect_rejected "FAKE_DOCKER_NAMES=dockersand-$checkout_name-copies" "${resume[@]}" test
  assert_copied .env saved
  echo 'PASS: failed launch checks leave files in a resumed session alone'

  # Links the sandbox could leave in the clone, leading to $fixture/victim
  mkdir "$fixture/victim"
  ln -sfn "$fixture/victim/.env" "$clone/.env"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone --session copies --cp .env test env
  assert_copied .env changed
  ln -sfn "$fixture/victim" "$clone/.env"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone --session copies --cp .env test env
  assert_copied .env changed

  echo saved >"$clone/.env"
  rm "$clone/tracked/.env"
  mkdir "$clone/tracked/.env"
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --session copies --cp .env --cp tracked/.env test env
  assert_copied .env saved
  rm -r "$clone/tracked"
  ln -s "$fixture/victim" "$clone/tracked"
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --session copies --cp .env --cp tracked/.env test env
  assert_copied .env saved
  grep -Fq 'refusing to copy tracked/.env' "$fixture/stderr" || fail 'missing diagnostic for a linked directory'
  # A directory to make, under a link
  rm -r "$clone/untracked"
  ln -s "$fixture/victim" "$clone/untracked"
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --session copies --cp untracked/deeper/.env test env

  # The clone itself, swapped for a link
  mv "$clone" "$clone.moved"
  ln -s "$fixture/victim" "$clone"
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --session copies --cp .env test env
  [[ -z "$(ls -A "$fixture/victim")" ]] || fail "--cp wrote through a link: $(ls -A "$fixture/victim")"
  echo 'PASS: --cp replaces a link in the place of the file, and refuses links on the way to it'
}

test_invalid_copies_rejected() {
  local path
  for path in missing tracked tracked/ . ../link-target "$fixture/link-target"; do
    expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=badcopy run --cp "$path" test env
    grep -Fq "invalid file to copy: $path" "$fixture/stderr" || fail "missing diagnostic for --cp $path"
  done
  [[ ! -e "$XDG_STATE_HOME/dockersand/sessions/$checkout_name/badcopy" ]] ||
    fail 'invalid file to copy left a session behind'
  # In mount mode too, though there's nothing to copy
  expect_rejected run --cp missing test env
  echo 'PASS: files that are missing, not files, or outside the repo are rejected'
}

# Like --ephemeral-tmp: mount mode has what it asks for already
test_cp_does_nothing_in_mount_mode() {
  run_sandbox
  expect_same_launch --cp .env --cp tracked/.env test env
  echo 'PASS: --cp launches mount mode as it would without it'
}

# Without -i, a shell resumed with the hint would get no input
test_resume_hint_repeats_stdin_and_tty() {
  local spec argv
  for spec in ':' '-i:-i ' '-t -i:-it ' '--tty:-t ' '-ti:-it ' '--egress agents -it -e TOKEN=secret:-it --egress agents '; do
    read -ra argv <<<"${spec%%:*}"
    run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=hint FAKE_EGRESS_PROXY=1 "${argv[@]}" test env
    grep -Fqx "session hint, resume with: dockersand run --session hint ${spec#*:}test" "$fixture/stderr" ||
      fail "wrong resume hint for '${spec%%:*}': $(head -1 "$fixture/stderr")"
  done
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone FAKE_EGRESS_PROXY=1 DOCKERSAND_EGRESS=permissive --session hint test
  grep -Fqx 'session hint, resume with: dockersand run --session hint --egress permissive test' "$fixture/stderr" ||
    fail 'wrong resume hint for DOCKERSAND_EGRESS=permissive'
  echo 'PASS: the resume hint repeats -i, -t and --egress'
}

test_invalid_sessions_rejected() {
  local options argv
  for options in '--session' '--session --ssh test' '--session -it test' '--session ../escape test' '--session . test' '--session .. test'; do
    read -ra argv <<<"$options"
    expect_rejected DOCKERSAND_GIT_STRATEGY=clone run "${argv[@]}"
  done
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --session '' test
  # --session couldn't resume it
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=-it run test
  grep -Fq 'invalid DOCKERSAND_SESSION: -it' "$fixture/stderr" || fail 'missing diagnostic for a session starting with -'
  expect_rejected run --session identity test
  grep -Fq 'DOCKERSAND_SESSION needs DOCKERSAND_GIT_STRATEGY=clone' "$fixture/stderr" || fail 'missing session strategy diagnostic'
  echo 'PASS: invalid session names, missing values and mount strategy are rejected'
}

test_valued_switches_need_values() {
  local option suffix argv
  for option in --session --git-strategy --cp --entrypoint --host-gateway -p --publish --dns -e --env; do
    for suffix in '' '--ssh test' '-it test'; do
      read -ra argv <<<"$suffix"
      expect_rejected run "$option" "${argv[@]}"
      grep -Fq -- "$option requires a value" "$fixture/stderr" || fail "missing diagnostic for $option"
    done
  done
  expect_rejected run --git-strategy invalid test
  echo 'PASS: valued switches reject missing arguments and invalid git strategies'
}

test_entrypoint_and_host_gateway_switches() {
  run_sandbox DOCKERSAND_ENTRYPOINT='/path with spaces/bash' DOCKERSAND_HOST_GATEWAY=host.internal
  assert_arg --entrypoint
  assert_arg '/path with spaces/bash'
  assert_arg host.internal:host-gateway
  expect_same_launch DOCKERSAND_ENTRYPOINT=ignored DOCKERSAND_HOST_GATEWAY=ignored \
    --git-strategy mount --entrypoint '/path with spaces/bash' --host-gateway host.internal test env
  run_sandbox DOCKERSAND_ENTRYPOINT=ignored DOCKERSAND_HOST_GATEWAY=ignored --entrypoint '' --host-gateway '' test env
  assert_no_arg --entrypoint
  assert_no_arg --add-host
  echo 'PASS: entrypoint and host gateway switches override environment values, including empty values'
}

# Like docker run: no stdin or terminal unless asked for
test_stdin_and_tty_only_on_request() {
  local spec want flag argv
  for spec in ':' '-i:-i' '--interactive:-i' '-t:-t' '--tty:-t' '-it:-i -t' '-ti:-i -t' '-t -i:-i -t'; do
    read -ra argv <<<"${spec%%:*}"
    want=" ${spec#*:} "
    run_sandbox "${argv[@]}" test env
    for flag in -i -t; do
      if [[ "$want" == *" $flag "* ]]; then assert_arg "$flag"; else assert_no_arg "$flag"; fi
    done
  done
  echo 'PASS: -i, -t and -it add stdin and a terminal only when given'
}

test_published_ports_default_to_loopback() {
  local expected
  run_sandbox
  option_values -p
  (( ! ${#values[@]} )) || fail 'ports published without DOCKERSAND_PUBLISH'
  run_sandbox DOCKERSAND_PUBLISH='80 8080:80 8000-8010:8000-8010/udp 0.0.0.0:9090:90 [::1]:9091:91/tcp 127.0.0.2::92'
  option_values -p
  expected=(127.0.0.1::80 127.0.0.1:8080:80 127.0.0.1:8000-8010:8000-8010/udp 0.0.0.0:9090:90 '[::1]:9091:91/tcp' 127.0.0.2::92)
  [[ "${values[*]}" == "${expected[*]}" ]] || fail "unexpected published ports: ${values[*]}"
  echo 'PASS: published ports default to loopback and keep explicit host addresses'
}

test_publish_switches_override_environment() {
  run_sandbox DOCKERSAND_PUBLISH=ignored -p 80 --publish 8080:80 test env
  option_values -p
  [[ "${values[*]}" == '127.0.0.1::80 127.0.0.1:8080:80' ]] || fail "-p did not replace the environment: ${values[*]}"
  echo 'PASS: -p and --publish repeat and override DOCKERSAND_PUBLISH'
}

test_invalid_ports_rejected() {
  local options argv
  for options in '-p' '--publish' '-p --ssh test' '-p -1 test' '-p 80:80:80:80 test' '-p host:80:80 test' '-p 80/icmp test' '-p :80 test'; do
    read -ra argv <<<"$options"
    expect_rejected run "${argv[@]}"
  done
  expect_rejected run -p '80 81' test
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=badport run -p bad test
  [[ ! -e "$XDG_STATE_HOME/dockersand/sessions/$checkout_name/badport" ]] ||
    fail 'invalid port left a session behind'
  expect_rejected FAKE_EGRESS_PROXY=1 run --egress permissive -p 53/udp test
  grep -Fq 'only TCP works with DOCKERSAND_EGRESS' "$fixture/stderr" || fail 'missing egress diagnostic'
  echo 'PASS: invalid ports, and UDP ones with egress filtering, are rejected'
}

test_forwarder_publishes_ports_with_egress() {
  run_sandbox FAKE_EGRESS_PROXY=1 --egress permissive -p 80 -p 8000-8001:3000-3001/tcp test env
  assert_no_arg -p
  assert_arg --network-alias
  mapfile -d '' -t args <"$FAKE_DOCKER_ARGS_FILE.forwarder"
  option_values -p
  [[ "${values[*]}" == '127.0.0.1::80 127.0.0.1:8000-8001:3000-3001/tcp' ]] || fail "unexpected published ports: ${values[*]}"
  [[ "${args[*]: -3}" == '80 3000 3001' ]] || fail "unexpected forwarded ports: ${args[*]: -3}"
  echo 'PASS: with egress filtering, a forwarder publishes the ports'
}

test_dns_switch_overrides_environment() {
  run_sandbox
  assert_no_arg --dns
  run_sandbox DOCKERSAND_DNS='192.0.2.1 2001:db8::1'
  option_values --dns
  [[ "${values[*]}" == '192.0.2.1 2001:db8::1' ]] || fail "unexpected nameservers: ${values[*]}"
  expect_same_launch DOCKERSAND_DNS=ignored --dns 192.0.2.1 --dns=2001:db8::1 test env
  run_sandbox DOCKERSAND_DNS=192.0.2.1 --dns '' test env
  assert_no_arg --dns
  echo 'PASS: --dns repeats and overrides DOCKERSAND_DNS, including with an empty value'
}

test_invalid_nameservers_rejected() {
  local server
  for server in dns.example.test 192.0.2 192.0.2.1:53 '192.0.2.1 192.0.2.2' -1; do
    expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=baddns run "--dns=$server" test
  done
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=baddns DOCKERSAND_DNS=bad run test
  grep -Fq 'invalid nameserver: bad' "$fixture/stderr" || fail 'missing nameserver diagnostic'
  [[ ! -e "$XDG_STATE_HOME/dockersand/sessions/$checkout_name/baddns" ]] ||
    fail 'invalid nameserver left a session behind'
  expect_rejected FAKE_EGRESS_PROXY=1 run --egress permissive --dns 192.0.2.1 test
  grep -Fq "DOCKERSAND_DNS doesn't work with DOCKERSAND_EGRESS" "$fixture/stderr" || fail 'missing egress diagnostic'
  echo 'PASS: invalid nameservers and --dns with egress filtering are rejected'
}

# Fails unless the last launch loaded the profile at $1
assert_profile() {
  [[ "$(<"$FAKE_DOCKER_ARGS_FILE.profile")" == "$1" ]] ||
    fail "expected profile $1, got $(<"$FAKE_DOCKER_ARGS_FILE.profile")"
}

test_egress_switch_uses_the_proxy() {
  run_sandbox DOCKERSAND_EGRESS=permissive FAKE_EGRESS_PROXY=1
  assert_arg dockersand-permissive-PID
  assert_profile "$src/share/dockersand/egress/permissive.conf"
  assert_arg HTTP_PROXY=http://172.30.0.2:3128
  assert_no_arg --add-host
  expect_same_launch FAKE_EGRESS_PROXY=1 --egress permissive test env
  expect_rejected run --egress permissive test
  grep -Fq 'unable to start dockersand-permissive' "$fixture/stderr" || fail 'missing proxy diagnostic'
  echo 'PASS: --egress matches DOCKERSAND_EGRESS and requires the proxy to start'
}

test_egress_profiles() {
  local user="$XDG_CONFIG_HOME/dockersand/egress" profile
  run_sandbox FAKE_EGRESS_PROXY=1 --egress agents test env
  assert_arg dockersand-agents-PID
  assert_profile "$src/share/dockersand/egress/agents.conf"
  expect_same_launch FAKE_EGRESS_PROXY=1 DOCKERSAND_EGRESS=agents
  expect_same_launch FAKE_EGRESS_PROXY=1 DOCKERSAND_EGRESS=permissive --egress agents test env

  mkdir -p "$user"
  touch "$user/agents.conf" "$user/mine.conf"
  run_sandbox FAKE_EGRESS_PROXY=1 --egress agents test env
  assert_profile "$user/agents.conf"
  run_sandbox FAKE_EGRESS_PROXY=1 --egress mine test env
  assert_arg dockersand-mine-PID
  rm -r "$user"
  # The bundled profile could be looser than the one this hides
  ln -s "$fixture/gone" "$user"
  expect_rejected FAKE_EGRESS_PROXY=1 run --egress agents test
  grep -Fq "cannot search $user" "$fixture/stderr" || fail 'missing profile directory diagnostic'
  rm "$user"

  for profile in mine ../agents agents.conf 1 0; do
    expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=badegress "DOCKERSAND_EGRESS=$profile" FAKE_EGRESS_PROXY=1 run test
    grep -Fq "invalid DOCKERSAND_EGRESS: no profile named $profile" "$fixture/stderr" || fail "missing diagnostic for profile $profile"
  done
  # The app isn't taken for a missing profile, or an empty one for no filtering
  expect_rejected FAKE_EGRESS_PROXY=1 run --egress test env
  grep -Fq 'no profile named test' "$fixture/stderr" || fail 'missing diagnostic for a missing profile'
  expect_rejected FAKE_EGRESS_PROXY=1 run --egress '' test
  expect_rejected FAKE_EGRESS_PROXY=1 run --egress -it test
  [[ ! -e "$XDG_STATE_HOME/dockersand/sessions/$checkout_name/badegress" ]] || fail 'invalid profile left a session behind'
  echo 'PASS: egress profiles come from the user, then the bundled ones, and must exist'
}

test_concurrent_session_launches() {
  local sessions="$XDG_STATE_HOME/dockersand/sessions/$checkout_name"
  local dir="$sessions/shared" pid
  write_hook "$user_hooks/hold" '
    touch "$FAKE_DOCKER_ARGS_FILE.ready"
    while [[ -e "$FAKE_DOCKER_ARGS_FILE.ready" ]]; do sleep 0.1; done
    exit 1'
  (cd "$repo" && "$launcher" run --session shared hold) 2>"$fixture/first" &
  pid=$!
  wait_for test -e "$FAKE_DOCKER_ARGS_FILE.ready" || fail 'first launch never reached its hook'
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --session shared test
  grep -Fq 'session shared is already running' "$fixture/stderr" || fail 'missing contention diagnostic'
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone --session independent test
  touch "$sessions/independent/tmp/scratch"
  rm "$FAKE_DOCKER_ARGS_FILE.ready"
  if wait "$pid"; then fail 'failing hook succeeded'; fi
  [[ ! -e "$dir" ]] || fail 'failed launch left its session behind'
  [[ -f "$sessions/independent/tmp/scratch" ]] || fail 'failed launch removed a sibling session'

  rm -f "$FAKE_DOCKER_ARGS_FILE"
  touch "$fixture/hold"
  (cd "$repo" && FAKE_DOCKER_HOLD="$fixture/hold" "$launcher" run --session shared --gcloud test) 2>"$fixture/second" &
  pid=$!
  wait_for test -s "$FAKE_DOCKER_ARGS_FILE" || fail 'retry never reached Docker'
  touch "$dir/repos/repo/work" "$dir/tmp/scratch"
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --session shared test
  rm "$fixture/hold"
  wait "$pid"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone --session shared test
  [[ -f "$dir/repos/repo/work" && -f "$dir/tmp/scratch" ]] || fail 'lost clone or scratch files'
  echo 'PASS: only one launch per session through setup, cleanup and docker run'
}

test_failed_launch_removes_only_its_new_session() {
  local sessions="$XDG_STATE_HOME/dockersand/sessions"
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=failed run --egress permissive test
  [[ ! -e "$sessions/$checkout_name/failed" ]] || fail 'failed launch left its new session behind'
  # The only session of a checkout takes the checkout's directory with it
  make_repo "$fixture/lonely"
  (repo="$fixture/lonely"; expect_rejected DOCKERSAND_GIT_STRATEGY=clone run --egress permissive test)
  [[ -z "$(find "$sessions" -maxdepth 1 -name 'lonely-*')" ]] || fail 'failed launch left an empty checkout directory'
  [[ -z "$(find "$XDG_STATE_HOME/dockersand" -maxdepth 1 -name 'clone.tmp.*')" ]] || fail 'failed launch left a temporary clone'
  echo 'PASS: a failed launch removes the session it created, and no other'
}

test_opt_in_values() {
  local var value
  run_sandbox DOCKERSAND_DIND=1
  expect_same_launch DOCKERSAND_DIND=true
  run_sandbox DOCKERSAND_EGRESS=
  for value in '' 0 false; do
    expect_same_launch "DOCKERSAND_DIND=$value" "DOCKERSAND_SSH=$value"
  done
  for var in DIND DBUS GCLOUD GH SSH EPHEMERAL_TMP; do
    for value in yes TRUE 2 ' 1'; do
      expect_rejected "DOCKERSAND_$var=$value" run test env
      grep -Fq "invalid DOCKERSAND_$var" "$fixture/stderr" || fail "missing diagnostic for DOCKERSAND_$var=$value"
    done
  done
  echo 'PASS: opt-ins take 1/true and 0/false/empty, and reject anything else'
}

test_run_passes_subcommand_names_through() {
  local image
  for image in sessions run; do
    run_sandbox "$image" sessions list
    [[ "${args[-3]}" == "$image" && "${args[-2]}" == sessions && "${args[-1]}" == list ]] ||
      fail "subcommand names were not passed through for image $image"
  done
  run_sandbox -- test -- --flag
  [[ "${args[-3]}" == test && "${args[-2]}" == -- && "${args[-1]}" == --flag ]] ||
    fail 'run -- did not pass the app and its arguments through'
  echo 'PASS: run passes subcommand names through as images and arguments, with an optional --'
}

test_bare_apps_and_unknown_subcommands_print_usage() {
  local arguments argv help
  for arguments in '' test '--sessions list' '-- test' 'run' 'run --' 'run --dind' 'run --dind --'; do
    read -ra argv <<<"$arguments"
    expect_rejected "${argv[@]}"
    grep -Fq 'usage: dockersand run [options] [--] <app>' "$fixture/stderr" || fail "missing usage for: $arguments"
  done
  for help in -h --help; do
    "$launcher" "$help" >"$fixture/stdout" || fail "$help failed"
    grep -Fq 'usage: dockersand run [options] [--] <app>' "$fixture/stdout" || fail "$help did not print usage"
  done
  echo 'PASS: bare apps and unknown subcommands print usage without launching'
}

# With a /, the hook's name would be a path, here into a subdirectory of the
# user's hooks, or of the project
test_tagged_and_registry_path_images_get_no_hook() {
  local hook image
  for hook in "$user_hooks/test:latest" "$user_hooks/ghcr.io/acme/tool" \
    "$repo/ghcr.io/acme/tool"; do
    write_hook "$hook" "touch '$fixture/hook-marker'"
  done
  for image in test:latest ghcr.io/acme/tool; do
    rm -f "$FAKE_DOCKER_ARGS_FILE"
    run_sandbox "$image"
    [[ ! -e "$fixture/hook-marker" ]] || fail "a hook ran for $image"
    [[ -s "$FAKE_DOCKER_ARGS_FILE" ]] || fail "docker run not called for $image"
  done
  rm -rf "$user_hooks/test:latest" "$user_hooks/ghcr.io" "$repo/ghcr.io"
  echo 'PASS: images with a tag or a registry path get no hook'
}

test_user_hooks_run_for_bare_apps() {
  write_hook "$user_hooks/test" 'printf "%s\n" -e HOOK_RAN=1'
  run_sandbox
  rm "$user_hooks/test"
  assert_arg HOOK_RAN=1
  # Without XDG_CONFIG_HOME, from ~/.config
  write_hook "$fixture/fallback-home/.config/dockersand/hooks/test" 'printf "%s\n" -e HOOK_RAN=2'
  run_sandbox XDG_CONFIG_HOME= "HOME=$fixture/fallback-home"
  rm "$fixture/fallback-home/.config/dockersand/hooks/test"
  assert_arg HOOK_RAN=2
  echo 'PASS: user hooks run for bare app names, from $XDG_CONFIG_HOME/dockersand/hooks or ~/.config/dockersand/hooks'
}

test_path_hooks_do_not_run() {
  write_hook "$fixture/bin/pathapp" 'printf "%s\n" -e HOOK_RAN=1'
  run_sandbox pathapp
  assert_no_arg HOOK_RAN=1
  # The same hook among the user's runs
  mv "$fixture/bin/pathapp" "$user_hooks/"
  run_sandbox pathapp
  rm "$user_hooks/pathapp"
  assert_arg HOOK_RAN=1
  echo 'PASS: executables on PATH named after the app do not run as hooks'
}

# The bundled hooks create the directories they mount, so these launches get
# a HOME of the fixture's
test_user_hooks_replace_bundled_ones() {
  mkdir -p "$fixture/hook-home"
  write_hook "$user_hooks/claude" 'printf "%s\n" -e USER_HOOK=1'
  run_sandbox "HOME=$fixture/hook-home" claude
  rm "$user_hooks/claude"
  assert_arg USER_HOOK=1
  assert_no_arg_matching '*"dst=/home/work/.claude"*'
  run_sandbox "HOME=$fixture/hook-home" claude
  assert_arg "type=bind,\"src=$fixture/hook-home/.claude\",\"dst=/home/work/.claude\""
  assert_no_arg USER_HOOK=1
  echo 'PASS: a user hook replaces the bundled hook of the same name'
}

test_hook_env_file() {
  local out
  write_hook "$user_hooks/test" 'set -eu
    printf "%s\n" --label from-hook
    [[ "$DOCKERSAND_ENV_FILE" == /dev/null || "$(stat -Lc %h "$DOCKERSAND_ENV_FILE")" == 0 ]]
    printf "%s\n" TOKEN=fake-secret >>"$DOCKERSAND_ENV_FILE"'
  out="$(DOCKERSAND_HOOK=other DOCKERSAND_ENV_FILE="$fixture/caller" "$launcher" hook test)"
  [[ "$out" == $'--label\nfrom-hook' ]] || fail 'hook inspection printed more than the arguments'
  run_sandbox "DOCKERSAND_ENV_FILE=$fixture/caller"
  [[ ! -e "$fixture/caller" ]] || fail "hook wrote to the caller's file"
  assert_arg from-hook
  assert_arg --env-file
  assert_no_arg_matching '*fake-secret*'
  ! grep -q fake-secret "$fixture/stderr" || fail 'hook secret in launcher diagnostics'

  rm "$user_hooks/test"
  run_sandbox
  assert_no_arg --env-file
  echo 'PASS: hook secrets stay out of argv and hook output, and the file is unlinked before use'
}

# With `dockersand hook <app>`, which is this launcher whatever PATH has
test_hooks_call_other_hooks() {
  local name
  write_hook "$user_hooks/my-claude" 'exec dockersand hook claude'
  write_hook "$fixture/bin/dockersand" 'printf "%s\n" -e PATH_LAUNCHER=1'
  run_sandbox "HOME=$fixture/hook-home" my-claude
  assert_arg "type=bind,\"src=$fixture/hook-home/.claude\",\"dst=/home/work/.claude\""
  assert_no_arg PATH_LAUNCHER=1
  # Only the hook gets the launcher's directory on its PATH
  [[ "$(<"$FAKE_DOCKER_ARGS_FILE.path")" == "$PATH" ]] || fail "Docker's PATH differs from the launcher's"
  rm "$fixture/bin/dockersand"
  # With this launcher on PATH already, the hook's PATH is left as it is
  ln -sr "$src/bin/dockersand" "$fixture/bin/dockersand"
  write_hook "$user_hooks/test" 'printf "%s\n" -e "HOOK_PATH=$PATH"'
  run_sandbox
  rm "$fixture/bin/dockersand" "$user_hooks/test"
  assert_arg "HOOK_PATH=$PATH"
  # A hook the user replaced is replaced for the hooks that call it too
  write_hook "$user_hooks/claude" 'printf "%s\n" -e USER_HOOK=1'
  run_sandbox "HOME=$fixture/hook-home" my-claude
  assert_arg USER_HOOK=1
  assert_no_arg_matching '*"dst=/home/work/.claude"*'
  # From the user's hook for the same app, it is the bundled hook: the user's
  # adds to it. Also when another hook called the user's.
  write_hook "$user_hooks/claude" 'dockersand hook claude; printf "%s\n" -e USER_HOOK=1'
  for name in claude my-claude; do
    run_sandbox "HOME=$fixture/hook-home" "$name"
    assert_arg USER_HOOK=1
    assert_arg "type=bind,\"src=$fixture/hook-home/.claude\",\"dst=/home/work/.claude\""
  done
  # A caller's DOCKERSAND_HOOK doesn't make run pass over user hooks
  run_sandbox "HOME=$fixture/hook-home" DOCKERSAND_HOOK=claude claude
  assert_arg USER_HOOK=1
  rm "$user_hooks/my-claude" "$user_hooks/claude"
  echo "PASS: hooks call other hooks, the user's first, and a user hook can add to the bundled one of its name"
}

# As published, and built by docker-bake.hcl
test_image_variants_get_their_apps_hooks() {
  local app dir variant
  for app in claude:.claude codex:.codex opencode:.config/opencode pi:.pi; do
    dir="${app#*:}" app="${app%%:*}"
    for variant in browsers hardware full; do
      run_sandbox "HOME=$fixture/hook-home" "$app-$variant"
      assert_arg "type=bind,\"src=$fixture/hook-home/$dir\",\"dst=/home/work/$dir\""
    done
  done
  echo 'PASS: image variants get the bundled hook of their app'
}

# Rather than the bundled hook in its place, which could mount more
test_hooks_that_cannot_run_fail_the_launch() {
  write_hook "$user_hooks/claude" 'printf "%s\n" -e USER_HOOK=1'
  chmod -x "$user_hooks/claude"
  expect_rejected "HOME=$fixture/hook-home" run claude
  write_hook "$user_hooks/claude" 'printf "%s\n" -e USER_HOOK=1
    echo PARTIAL=1 >>"$DOCKERSAND_ENV_FILE"
    exit 3'
  expect_rejected "HOME=$fixture/hook-home" run claude
  # Also one that another hook calls
  expect_rejected "HOME=$fixture/hook-home" run claude-browsers
  rm "$user_hooks/claude"
  ln -s "$fixture/custom" "$user_hooks/claude"
  expect_rejected "HOME=$fixture/hook-home" run claude
  write_hook "$fixture/custom" 'printf "%s\n" -e USER_HOOK=1'
  run_sandbox "HOME=$fixture/hook-home" claude
  assert_arg USER_HOOK=1
  rm "$user_hooks/claude"
  mkdir "$user_hooks/claude"
  expect_rejected "HOME=$fixture/hook-home" run claude
  rmdir "$user_hooks/claude"
  mkdir -p "$fixture/broken/dockersand"
  ln -s "$fixture/missing" "$fixture/broken/dockersand/hooks"
  expect_rejected "HOME=$fixture/hook-home" "XDG_CONFIG_HOME=$fixture/broken" run claude
  echo 'PASS: an unusable or failing user hook stops the launch instead of running the bundled hook'
}

test_relative_xdg_paths_are_ignored() {
  local state="$fixture/fallback-home/.local/state/dockersand" token_dir
  write_hook "$repo/dockersand/hooks/test" 'printf "%s\n" -e HOOK_RAN=1'
  write_hook "$fixture/fallback-home/.config/dockersand/hooks/test" 'printf "%s\n" -e HOOK_RAN=2'
  run_sandbox XDG_CONFIG_HOME=. XDG_STATE_HOME=state XDG_RUNTIME_DIR=runtime "HOME=$fixture/fallback-home" \
    DOCKERSAND_GIT_STRATEGY=clone --session xdg --gcloud test
  rm -r "$repo/dockersand" "$fixture/fallback-home/.config/dockersand/hooks/test"
  assert_no_arg HOOK_RAN=1
  assert_arg HOOK_RAN=2
  assert_arg "io.dockersand.directory=$state/sessions/$checkout_name/xdg"
  gcloud_token_dir
  [[ "$token_dir" == "$state"/gcloud.* ]] || fail "wrong token directory: $token_dir"
  [[ ! -e "$repo/state" && ! -e "$repo/runtime" ]] || fail 'XDG files created in the checkout'
  echo 'PASS: relative XDG paths are ignored for hooks, sessions and tokens'
}

# What a hook prints, for checking one; the terminal state can be given
test_hook_command_prints_a_hooks_arguments() {
  local out
  write_hook "$user_hooks/test" 'printf "%s\n" -e "HOOK_TTY=$DOCKERSAND_TTY"'
  out="$("$launcher" hook test </dev/null)" || fail 'dockersand hook failed'
  [[ "$out" == $'-e\nHOOK_TTY=0' ]] || fail "dockersand hook printed: $out"
  out="$(DOCKERSAND_TTY=1 "$launcher" hook test </dev/null)"
  [[ "$out" == $'-e\nHOOK_TTY=1' ]] || fail "dockersand hook ignored DOCKERSAND_TTY: $out"
  rm "$user_hooks/test"
  out="$("$launcher" hook test </dev/null)" || fail 'dockersand hook failed for an app without a hook'
  [[ -z "$out" ]] || fail "dockersand hook printed for an app without a hook: $out"
  out="$("$launcher" hook ../hooks/claude </dev/null)" || fail 'dockersand hook failed for a path'
  [[ -z "$out" ]] || fail 'dockersand hook ran a hook by path'
  expect_rejected hook
  expect_rejected hook claude codex
  echo 'PASS: dockersand hook prints what the hook for an app does'
}

# As when bin/dockersand is linked into a directory on PATH
test_bundled_hooks_found_through_a_symlink() {
  local launcher=dockersand
  ln -sr "$src/bin/dockersand" "$fixture/bin/dockersand"
  run_sandbox "HOME=$fixture/hook-home" claude
  rm "$fixture/bin/dockersand"
  assert_arg "type=bind,\"src=$fixture/hook-home/.claude\",\"dst=/home/work/.claude\""
  echo 'PASS: the launcher finds the bundled hooks when run through a symlink'
}

# Runs bash command $1 on a terminal, from $repo in mount mode, and sets args
# to the captured docker run argv. $1 launches with "$LAUNCHER", and sends
# its stderr to "$ERR".
on_terminal() {
  rm -f "$FAKE_DOCKER_ARGS_FILE"
  # script runs $1 with $SHELL -c: bash, not whatever the developer's is
  (cd "$repo" && DOCKERSAND_GIT_STRATEGY=mount LAUNCHER="$launcher" ERR="$fixture/stderr" SHELL="$BASH" \
    script -qec "set -o pipefail; $1" /dev/null) </dev/null >/dev/null ||
    { cat "$fixture/stderr" >&2; fail "launcher failed on a terminal: $1"; }
  mapfile -d '' -t args <"$FAKE_DOCKER_ARGS_FILE"
}

# Hooks can't check stdout, as the launcher captures theirs, so they're told
test_hooks_learn_whether_on_a_terminal() {
  write_hook "$user_hooks/test" 'printf "%s\n" -e "HOOK_TTY=$DOCKERSAND_TTY"'
  # The launcher's own check, not an inherited value
  run_sandbox DOCKERSAND_TTY=1
  assert_arg HOOK_TTY=0
  on_terminal '"$LAUNCHER" run test env 2>"$ERR"'
  assert_arg HOOK_TTY=1
  # The hook decides; the launcher adds neither by itself
  assert_no_arg -i
  assert_no_arg -t
  # A terminal needs both stdin and stdout on it, as for claude -p ... | jq
  on_terminal '"$LAUNCHER" run test env 2>"$ERR" | cat'
  assert_arg HOOK_TTY=0
  on_terminal ': | "$LAUNCHER" run test env 2>"$ERR"'
  assert_arg HOOK_TTY=0
  rm "$user_hooks/test"
  echo 'PASS: hooks get DOCKERSAND_TTY=1 when stdin and stdout are a terminal, 0 otherwise, and the launcher adds no -i or -t'
}

# Fails unless bundled hook $1, with a fresh HOME holding CSV metacharacters,
# creates and mounts exactly the paths $2..., in order, then prints only the -i
# for stdin off a terminal
check_agent_mounts() {
  local hook="$1" home="$fixture/$1 home:,\"" path out
  local -a expected=()
  shift
  mkdir -p "$home"
  out="$(HOME="$home" DOCKERSAND_TTY=0 "$src/libexec/dockersand/hooks/$hook" </dev/null)"
  for path in "$@"; do
    if [[ "$path" == .claude.json ]]; then
      [[ -f "$home/$path" ]] || fail "$hook did not create file $path"
    else
      [[ -d "$home/$path" ]] || fail "$hook did not create directory $path"
    fi
    expected+=(--mount "type=bind,\"src=${home//\"/\"\"}/$path\",\"dst=/home/work/$path\"")
  done
  [[ "$out" == "$(printf '%s\n' "${expected[@]}" -i)" ]] || fail "unexpected $hook arguments: $out"
}

test_agent_hooks_mount_their_config() {
  check_agent_mounts claude .claude.json .claude .agents
  check_agent_mounts codex .codex .agents
  check_agent_mounts opencode .config/opencode .local/share/opencode .local/state/opencode
  check_agent_mounts pi .pi .agents
  echo 'PASS: bundled agent hooks create and mount their configuration, quoted'
}

test_agent_hooks_follow_stdin_and_terminal() {
  local hook HOME="$fixture/hook-home"
  mkdir -p "$HOME"
  for hook in claude codex opencode pi; do
    APP="$hook" on_terminal '"$LAUNCHER" run "$APP" 2>"$ERR"'
    assert_arg -i
    assert_arg -t
    # Only stdin is a terminal, as with claude -p ... | jq.
    APP="$hook" on_terminal '"$LAUNCHER" run "$APP" 2>"$ERR" | cat'
    assert_no_arg -i
    assert_no_arg -t
  done
  echo 'PASS: bundled agent hooks print -i and -t on a terminal, and otherwise -i only for stdin off one'
}

test_option_like_app_names_rejected() {
  local bad argv
  for bad in "--privileged alpine" "-- --privileged alpine" "--dind --privileged alpine" "-- --dind alpine"; do
    read -ra argv <<<"$bad"
    expect_rejected run "${argv[@]}"
  done
  echo 'PASS: option-like app names are rejected'
}

test_environment_identity_without_timestamps() {
  run_sandbox 'GIT_AUTHOR_NAME=Env Author' GIT_AUTHOR_EMAIL=author@example.test \
    'GIT_COMMITTER_NAME=Env Committer' GIT_COMMITTER_EMAIL=committer@example.test \
    GIT_AUTHOR_DATE='2020-01-01T00:00:00Z' GIT_COMMITTER_DATE='2020-01-01T00:00:00Z'
  assert_identity 'Env Author' author@example.test 'Env Committer' committer@example.test
  assert_no_arg_matching 'GIT_AUTHOR_DATE=*'
  assert_no_arg_matching 'GIT_COMMITTER_DATE=*'
  echo 'PASS: separate environment overrides without timestamps'
}

test_partial_environment_identity_falls_back_to_config() {
  run_sandbox 'GIT_AUTHOR_NAME=Author Only'
  assert_identity 'Author Only' local@example.test 'Local Name' local@example.test
  echo 'PASS: partial environment override falls back to config'
}

test_author_and_committer_config() {
  git -C "$repo" config author.name 'Configured Author'
  git -C "$repo" config author.email configured-author@example.test
  git -C "$repo" config committer.name 'Configured Committer'
  git -C "$repo" config committer.email configured-committer@example.test
  run_sandbox
  assert_identity 'Configured Author' configured-author@example.test \
    'Configured Committer' configured-committer@example.test
  echo 'PASS: author and committer config'
  git -C "$repo" config --remove-section author
  git -C "$repo" config --remove-section committer
  git -C "$repo" config --remove-section user
}

test_conditional_include_identity() {
  git config --file "$fixture/included" user.name 'Conditional Name'
  git config --file "$fixture/included" user.email conditional@example.test
  git config --global "includeIf.gitdir:$repo/.git.path" "$fixture/included"
  run_sandbox
  assert_identity 'Conditional Name' conditional@example.test
  echo 'PASS: conditional include'
}

# Later tests launch from the worktree
test_linked_worktree_identity() {
  git -C "$repo" worktree add -q "$fixture/worktree" -b linked
  git config --global "includeIf.gitdir:$repo/.git/worktrees/.path" "$fixture/included"
  repo="$fixture/worktree"
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=worktree
  assert_identity 'Conditional Name' conditional@example.test
  echo 'PASS: conditional identity from a linked worktree'
}

test_dind_permissions() {
  local setting options argv
  run_sandbox DOCKERSAND_DIND=1
  assert_arg --runtime=runc
  assert_arg --init
  assert_arg SYS_ADMIN
  assert_arg seccomp=unconfined
  assert_arg apparmor=unconfined
  assert_arg systempaths=unconfined
  assert_arg /dev/net/tun
  assert_arg DOCKERSAND_DIND=1
  assert_no_arg --runtime=runsc
  assert_no_arg no-new-privileges
  assert_no_arg --privileged
  echo 'PASS: opt-in rootless Docker permissions'
  for setting in '' 0 1; do
    for options in '--dind' '--dind --' '--dind --dind'; do
      read -ra argv <<<"$options"
      expect_same_launch "DOCKERSAND_DIND=$setting" "${argv[@]}" test env
    done
  done
  echo 'PASS: --dind matches the environment opt-in and overrides DOCKERSAND_DIND=0'
}

test_switches_after_app_pass_through() {
  local app_args i
  app_args=(--dind --dbus --gcloud --gh --ssh --egress --ephemeral-tmp --session 'two words' --git-strategy mount --cp .env --entrypoint /bin/bash --host-gateway '' -p 80 -e FOO=bar -i -t -it)
  run_sandbox test "${app_args[@]}"
  assert_arg --runtime=runsc
  assert_no_arg DOCKERSAND_DIND=1
  [[ "${args[$(( ${#args[@]} - ${#app_args[@]} - 1 ))]}" == test ]] || fail 'app was not preserved'
  for i in "${!app_args[@]}"; do
    [[ "${args[$(( ${#args[@]} - ${#app_args[@]} + i ))]}" == "${app_args[$i]}" ]] ||
      fail 'app arguments were not preserved'
  done
  # Docker's own arguments, before the app's
  args=("${args[@]:0:${#args[@]} - ${#app_args[@]}}")
  assert_no_arg FOO=bar
  assert_no_arg -i
  assert_no_arg -t
  echo 'PASS: switches after the app are passed through without enabling integrations'
}

test_gcloud_token_lifecycle() {
  local sandbox token_dir
  run_sandbox
  assert_no_arg_matching 'CLOUDSDK_*'
  assert_no_arg_matching '*/run/secrets/gcloud*'

  rm -f "$FAKE_DOCKER_ARGS_FILE"
  touch "$fixture/hold"
  (cd "$repo" && DOCKERSAND_GIT_STRATEGY=mount DOCKERSAND_GCLOUD=0 FAKE_DOCKER_HOLD="$fixture/hold" \
    "$launcher" run --gcloud test env) 2>"$fixture/stderr" &
  sandbox=$!
  wait_for test -s "$FAKE_DOCKER_ARGS_FILE" || { cat "$fixture/stderr" >&2; fail 'launcher did not start'; }
  mapfile -d '' -t args <"$FAKE_DOCKER_ARGS_FILE"
  assert_arg CLOUDSDK_AUTH_ACCESS_TOKEN_FILE=/run/secrets/gcloud/token
  assert_arg CLOUDSDK_CORE_PROJECT=fake-project
  gcloud_token_dir
  [[ -n "$token_dir" && "$(cat "$token_dir/token")" == fake-token ]] || fail 'token not mounted'
  [[ "$(stat -c %a "$(dirname "$token_dir")")" == 700 ]] || fail 'token directory not private'
  assert_arg "type=bind,\"src=$token_dir\",\"dst=/run/secrets/gcloud\",readonly"
  echo 'PASS: opt-in gcloud token forwarding'

  echo refreshed >"$FAKE_GCLOUD_TOKEN_FILE"
  touch -d '3 minutes ago' "$token_dir/token"
  wait_for grep -qx refreshed "$token_dir/token" || fail 'token not refreshed'
  echo 'PASS: gcloud token refreshes while the sandbox runs'

  touch "$FAKE_GCLOUD_TOKEN_FILE.fail"
  echo retried >"$FAKE_GCLOUD_TOKEN_FILE"
  touch -d '3 minutes ago' "$token_dir/token"
  # Long enough for the refresher to try, and fail
  sleep 7
  [[ "$(cat "$token_dir/token" 2>/dev/null)" == refreshed ]] || fail 'failed refresh removed the token'
  [[ ! -e "$token_dir/token.tmp" ]] || fail 'failed refresh left a partial token'
  rm "$FAKE_GCLOUD_TOKEN_FILE.fail"
  wait_for grep -qx retried "$token_dir/token" || wait_for grep -qx retried "$token_dir/token" ||
    fail 'refresh not retried'
  echo 'PASS: a failed gcloud refresh keeps the token, and is retried'

  rm "$fixture/hold"
  wait "$sandbox" || fail 'launcher failed'
  wait_for test ! -e "$token_dir" || fail 'token left behind after the sandbox quit'
  echo 'PASS: gcloud token deleted when the sandbox quits'
}

# The launcher's parent execs sleep, which never reaps it, so the exited
# docker run stays a zombie
test_gcloud_token_deleted_when_unreaped() {
  local parent token_dir
  rm -f "$FAKE_DOCKER_ARGS_FILE"
  touch "$fixture/hold"
  (cd "$repo" && DOCKERSAND_GIT_STRATEGY=mount DOCKERSAND_GCLOUD=1 FAKE_DOCKER_HOLD="$fixture/hold" \
    exec bash -c '"$0" run test env & exec sleep 60' "$launcher") 2>"$fixture/stderr" &
  parent=$!
  wait_for test -s "$FAKE_DOCKER_ARGS_FILE" || { cat "$fixture/stderr" >&2; fail 'launcher did not start'; }
  mapfile -d '' -t args <"$FAKE_DOCKER_ARGS_FILE"
  gcloud_token_dir
  [[ -n "$token_dir" ]] || fail 'token not mounted'
  rm "$fixture/hold"
  wait_for test ! -e "$token_dir" || fail 'token left behind while the sandbox is a zombie'
  kill "$parent"
  wait "$parent" 2>/dev/null || true
  echo 'PASS: gcloud token deleted when the sandbox quits unreaped'
}

test_gcloud_token_failure_prevents_launch() {
  local dir
  expect_rejected DOCKERSAND_GCLOUD=1 FAKE_GCLOUD_FAIL=1 run test env
  for dir in "$XDG_STATE_HOME"/dockersand/gcloud.*; do
    [[ ! -e "$dir" ]] || fail "token directory left behind: $dir"
  done
  echo 'PASS: gcloud token failure prevents launch'
}

test_gh_token_forwarding_is_opt_in() {
  run_sandbox
  assert_no_arg GH_TOKEN
  [[ "$(<"$FAKE_DOCKER_ARGS_FILE.gh-token")" == unset ]] || fail 'gh token passed without DOCKERSAND_GH'

  run_sandbox DOCKERSAND_GH=1
  assert_arg GH_TOKEN
  assert_no_arg_matching '*gho_fake*'
  [[ "$(<"$FAKE_DOCKER_ARGS_FILE.gh-token")" == gho_fake ]] || fail 'gh token not passed to docker'
  echo 'PASS: opt-in gh token forwarding'

  expect_same_launch DOCKERSAND_GH=0 --gh test env
  [[ "$(<"$FAKE_DOCKER_ARGS_FILE.gh-token")" == gho_fake ]] || fail '--gh did not pass the token to Docker'
  echo 'PASS: --gh matches the environment opt-in and overrides DOCKERSAND_GH=0'
}

test_gh_token_failure_prevents_launch() {
  expect_rejected DOCKERSAND_GH=1 FAKE_GH_FAIL=1 run test env
  echo 'PASS: gh token failure prevents launch'
}

test_missing_identity_allows_launch() {
  : >"$GIT_CONFIG_GLOBAL"
  git config --global user.useConfigOnly true
  run_sandbox
  assert_no_arg_matching 'GIT_AUTHOR_*=*'
  assert_no_arg_matching 'GIT_COMMITTER_*=*'
  echo 'PASS: missing identity does not prevent launch'
}

# Later tests launch from the plain directory
test_identity_outside_git_repository() {
  repo="$fixture/plain"
  mkdir -p "$repo"
  git config --global user.name 'Directory User'
  git config --global user.email directory@example.test
  run_sandbox
  assert_identity 'Directory User' directory@example.test
  echo 'PASS: identity outside a git repository'
}

test_automatic_mount() {
  local repo="$fixture/project"
  mkdir -p "$repo/src/lib"
  run_sandbox DOCKERSAND_GIT_STRATEGY=
  assert_arg "type=bind,\"src=$repo\",\"dst=/home/work/repos/project\""

  # Git doesn't recognize a checkout missing HEAD.
  make_repo "$repo"
  rm "$repo/.git/HEAD"
  expect_rejected DOCKERSAND_GIT_STRATEGY= run test
  run_sandbox DOCKERSAND_GIT_STRATEGY= --git-strategy mount test
  assert_arg "type=bind,\"src=$repo\",\"dst=/home/work/repos/project\""

  (repo="$repo/src/lib"; expect_rejected DOCKERSAND_GIT_STRATEGY= run test)
  grep -Fq -- '--git-strategy mount' "$fixture/stderr" || fail 'missing mount hint'

  repo="$fixture/orphan"
  mkdir "$repo"
  echo 'gitdir: missing' >"$repo/.git"
  expect_rejected DOCKERSAND_GIT_STRATEGY= run test
  ln -sf missing "$repo/.git"
  expect_rejected DOCKERSAND_GIT_STRATEGY= run test
  echo 'PASS: automatic mount needs a directory without .git here or above'
}

# Docker splits -v on ':' and parses --mount as CSV, so odd names need quoting.
# Later tests launch from this repository.
test_mount_quotes_odd_project_directory() {
  weird='we:ird,na"me'
  weird_q='we:ird,na""me'
  repo="$fixture/$weird"
  make_repo "$repo"
  real="$(realpath "$repo")"
  real_q="${real//\"/\"\"}"

  run_sandbox
  assert_no_arg_matching '-v*'
  assert_arg --mount
  assert_arg "type=bind,\"src=$real_q\",\"dst=/home/work/repos/$weird_q\""
  echo 'PASS: mount strategy quotes a project directory with : , and "'
}

test_clone_quotes_odd_state_directory() {
  run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=weird
  assert_no_arg_matching '-v*'
  checkout_name="$(checkout_name "$repo")"
  assert_arg "type=bind,\"src=${XDG_STATE_HOME//\"/\"\"}/dockersand/sessions/${checkout_name//\"/\"\"}/weird/repos\",\"dst=/home/work/repos\""
  assert_arg "type=bind,\"src=${XDG_STATE_HOME//\"/\"\"}/dockersand/sessions/${checkout_name//\"/\"\"}/weird/tmp\",\"dst=/tmp\""
  echo 'PASS: clone strategy quotes a state directory with : , and "'
}

test_ssh_mounts_quoted_and_known_hosts_read_only() {
  mkdir -p "$fixture/home/.ssh"
  touch "$fixture/home/.ssh/known_hosts"
  run_sandbox DOCKERSAND_SSH=1 "HOME=$fixture/home" "SSH_AUTH_SOCK=$fixture/ssh:agent.sock"
  assert_no_arg_matching '-v*'
  assert_arg "type=bind,\"src=$fixture/ssh:agent.sock\",\"dst=/run/dockersand/ssh-agent.sock\""
  assert_arg "type=bind,\"src=$fixture/home/.ssh/known_hosts\",\"dst=/home/work/.ssh/known_hosts\",readonly"
  echo 'PASS: SSH mounts are quoted and known_hosts is read-only'

  expect_same_launch DOCKERSAND_SSH=0 "HOME=$fixture/home" "SSH_AUTH_SOCK=$fixture/ssh:agent.sock" --ssh test env
  echo 'PASS: --ssh matches the environment opt-in and overrides DOCKERSAND_SSH=0'
}

test_env_switches_follow_hook_and_launcher_variables() {
  local expected n
  write_hook "$user_hooks/test" 'printf "%s\n" -e HOOK_VAR=hook'
  run_sandbox 'GIT_AUTHOR_NAME=Launcher Name' GH_TOKEN=host-secret \
    -e 'GIT_AUTHOR_NAME=Override Name' --env 'SPACED=two words=and equals' -e HOOK_VAR=user -e GH_TOKEN -e EMPTY= test env
  rm "$user_hooks/test"
  option_values -e
  expected=('GIT_AUTHOR_NAME=Override Name' 'SPACED=two words=and equals' HOOK_VAR=user GH_TOKEN EMPTY=)
  n=${#expected[@]}
  (( ${#values[@]} > n )) || fail "too few variables: ${values[*]}"
  [[ "$(printf '%s\n' "${values[@]: -n}")" == "$(printf '%s\n' "${expected[@]}")" ]] ||
    fail "-e values not last and in order: ${values[*]}"
  assert_arg 'GIT_AUTHOR_NAME=Launcher Name'
  assert_arg HOOK_VAR=hook
  # A bare name leaves the value to Docker's environment, out of the argv
  assert_no_arg_matching '*host-secret*'
  [[ "$(<"$FAKE_DOCKER_ARGS_FILE.gh-token")" == host-secret ]] || fail "bare name not in Docker's environment"
  echo 'PASS: -e and --env repeat in order, after the hook and launcher variables they override'
}

test_invalid_env_rejected() {
  local bad
  for bad in '' =value; do
    expect_rejected run -e "$bad" test
    grep -Fq 'invalid environment variable' "$fixture/stderr" || fail "missing diagnostic for -e '$bad'"
  done
  expect_rejected DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=badenv run --env =value test
  [[ ! -e "$XDG_STATE_HOME/dockersand/sessions/$checkout_name/badenv" ]] ||
    fail 'invalid variable left a session behind'
  echo 'PASS: empty variable names are rejected before a session is made'
}

test_repository_identity_without_global_config
test_global_identity_and_default_isolation
test_repository_identity_overrides_global
test_clone_session
test_resume_hint_repeats_stdin_and_tty
test_clone_holds_only_committed_history
test_copy_files_into_clone
test_invalid_copies_rejected
test_cp_does_nothing_in_mount_mode
test_invalid_sessions_rejected
test_valued_switches_need_values
test_entrypoint_and_host_gateway_switches
test_stdin_and_tty_only_on_request
test_published_ports_default_to_loopback
test_publish_switches_override_environment
test_invalid_ports_rejected
test_forwarder_publishes_ports_with_egress
test_dns_switch_overrides_environment
test_invalid_nameservers_rejected
test_egress_switch_uses_the_proxy
test_egress_profiles
test_failed_launch_removes_only_its_new_session
test_concurrent_session_launches
test_opt_in_values
test_run_passes_subcommand_names_through
test_bare_apps_and_unknown_subcommands_print_usage
test_tagged_and_registry_path_images_get_no_hook
test_user_hooks_run_for_bare_apps
test_path_hooks_do_not_run
test_user_hooks_replace_bundled_ones
test_hook_env_file
test_hooks_call_other_hooks
test_image_variants_get_their_apps_hooks
test_hooks_that_cannot_run_fail_the_launch
test_relative_xdg_paths_are_ignored
test_hook_command_prints_a_hooks_arguments
test_bundled_hooks_found_through_a_symlink
test_hooks_learn_whether_on_a_terminal
test_agent_hooks_mount_their_config
test_agent_hooks_follow_stdin_and_terminal
test_option_like_app_names_rejected
test_environment_identity_without_timestamps
test_partial_environment_identity_falls_back_to_config
test_author_and_committer_config
test_conditional_include_identity
test_linked_worktree_identity
test_dind_permissions
test_switches_after_app_pass_through
test_gcloud_token_lifecycle
test_gcloud_token_deleted_when_unreaped
test_gcloud_token_failure_prevents_launch
test_gh_token_forwarding_is_opt_in
test_gh_token_failure_prevents_launch
test_missing_identity_allows_launch
test_identity_outside_git_repository
test_automatic_mount
test_mount_quotes_odd_project_directory
test_clone_quotes_odd_state_directory
test_ssh_mounts_quoted_and_known_hosts_read_only
test_env_switches_follow_hook_and_launcher_variables
test_invalid_env_rejected
