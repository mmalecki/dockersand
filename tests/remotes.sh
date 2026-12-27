#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

export HOME="$fixture/home"
mkdir -p "$HOME"
install_fake_docker
make_repo "$repo"

# Separate fetch and push protocols/destinations.
git -C "$repo" remote add origin https://upstream.example.test/project.git
git -C "$repo" remote set-url --push origin git@fork.example.test:project.git
# Multiple URLs, with the implicit push fallback when no pushurl is configured.
git -C "$repo" remote add fallback git@example.test:first.git
git -C "$repo" remote set-url --add fallback git@example.test:second.git
# An explicit push URL stays put even if it initially matches the fetch URL.
git -C "$repo" remote add pinned https://example.test/original.git
git -C "$repo" remote set-url --push pinned https://example.test/original.git
# Host URL rewrites must still work when the sandbox has no host gitconfig.
git config --global url.https://fetch.example.test/.insteadOf review:
git config --global url.ssh://git@push.example.test/.pushInsteadOf https://rewrite.example.test/
git -C "$repo" remote add alias review:project.git
git -C "$repo" remote add rewritten https://rewrite.example.test/project.git
# Two real push destinations, distinct from both fetch URLs.
for destination in 'push one' 'push two'; do
  git init -q --bare "$fixture/$destination"
done
git -C "$repo" remote add mirrors https://fetch.example.test/first.git
git -C "$repo" remote set-url --add mirrors https://fetch.example.test/second.git
git -C "$repo" remote set-url --add --push mirrors "$fixture/push one"
git -C "$repo" remote set-url --add --push mirrors "$fixture/push two"

# Neither main nor origin/main is the checked-out branch, and their tips differ.
git -C "$repo" branch -M main
git -C "$repo" update-ref refs/remotes/origin/main HEAD
git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$repo" tag feature
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.test commit -q --allow-empty -m main
git -C "$repo" checkout -q -b feature
echo work >"$repo/work"
git -C "$repo" add work
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.test commit -qm feature

# Required checkout filters can consult the source of the clone.
echo 'work filter=source' >"$fixture/attributes"
git config --global core.attributesFile "$fixture/attributes"
git config --global filter.source.required true
git config --global filter.source.clean cat
git config --global filter.source.smudge 'git remote get-url origin && cat'
run_sandbox DOCKERSAND_GIT_STRATEGY=clone DOCKERSAND_SESSION=remotes test
git config --global --unset core.attributesFile
checkout="$(checkout_name "$repo")"
clone="$XDG_STATE_HOME/dockersand/sessions/$checkout/remotes/repos/repo"
# This clone is a test fixture, not an agent-controlled saved session.
clone_git() { GIT_CONFIG_GLOBAL=/dev/null git -C "$clone" "$@"; }

[[ "$(head -1 "$clone/work")" == "$(git -C "$repo" rev-parse --absolute-git-dir)" ]] || fail 'wrong origin during checkout'
echo 'PASS: required smudge filters see the local origin during checkout'

[[ "$(clone_git symbolic-ref HEAD)" == refs/heads/feature ]] || fail 'clone is not on feature'
for ref in refs/heads/main refs/heads/feature refs/remotes/origin/main refs/tags/feature; do
  [[ "$(clone_git rev-parse --verify "$ref")" == "$(git -C "$repo" rev-parse "$ref")" ]] || fail "wrong tip for $ref"
done
[[ "$(clone_git diff --name-only origin/main...HEAD)" == work && -f "$clone/work" ]] || fail 'missing feature work'
echo 'PASS: the clone keeps local and remote-tracking branches and tags for offline diffs'

clone_git update-ref refs/remotes/origin/main refs/heads/main
[[ "$(clone_git rev-parse origin/HEAD)" == "$(clone_git rev-parse main)" ]] || fail 'origin/HEAD did not follow origin/main'
echo 'PASS: remote HEAD follows its branch when the branch moves'

for remote in origin fallback alias rewritten mirrors; do
  [[ "$(git -C "$repo" remote get-url --all "$remote")" == \
     "$(clone_git remote get-url --all "$remote")" ]] || fail "fetch URLs changed for $remote"
  [[ "$(git -C "$repo" remote get-url --push --all "$remote")" == \
     "$(clone_git remote get-url --push --all "$remote")" ]] || fail "push URLs changed for $remote"
  echo "PASS: $remote preserves all effective fetch and push URLs without host gitconfig"
done

clone_git remote set-url alias https://example.test/fork.git
clone_git remote set-url pinned https://example.test/fork.git
[[ "$(clone_git remote get-url --push --all alias)" == https://example.test/fork.git ]] || fail 'implicit push URL stayed put'
[[ "$(clone_git remote get-url --push --all pinned)" == https://example.test/original.git ]] || fail 'explicit push URL changed'
echo 'PASS: only implicit push URLs follow a changed fetch URL'

clone_git push -q mirrors HEAD:refs/heads/probe
expected="$(git -C "$repo" rev-parse HEAD)"
for destination in 'push one' 'push two'; do
  [[ "$(git --git-dir="$fixture/$destination" rev-parse refs/heads/probe)" == "$expected" ]] ||
    fail "commit did not reach $destination"
done
echo 'PASS: a push from the clone reaches both configured destinations'

# A shallow checkout can only supply the history it has locally.
git clone -q --no-local --depth=1 "$repo" "$fixture/shallow"
repo="$fixture/shallow"
# The launcher default may differ from the checkout's object format.
run_sandbox GIT_DEFAULT_HASH=sha256 DOCKERSAND_GIT_STRATEGY=clone --session shallow test
clone="$XDG_STATE_HOME/dockersand/sessions/$(checkout_name "$repo")/shallow/repos/shallow"
[[ "$(clone_git rev-parse --is-shallow-repository)" == true &&
   "$(clone_git rev-parse HEAD)" == "$(git -C "$repo" rev-parse HEAD)" ]] || fail 'wrong shallow clone'
echo 'PASS: a shallow checkout keeps its HEAD and history boundary'
