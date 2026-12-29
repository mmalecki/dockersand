#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

install_fake_docker
make_repo "$repo"

# Every file make install installs, by its path under the prefix
expected=(bin/dockersand libexec/dockersand/agent.bash)
for file in "$src"/libexec/dockersand/hooks/*; do
  expected+=("libexec/dockersand/hooks/${file##*/}")
done
for file in "$src"/dockerfiles/*; do
  expected+=("share/dockersand/${file#"$src"/}")
done
for file in "$src"/share/dockersand/egress/*; do
  expected+=("${file#"$src"/}")
done

# Fails unless prefix $1 holds exactly the expected files of ours, with the
# checkout's contents: the launcher and hooks executable, the rest not
assert_installed() {
  local path mode
  for path in "${expected[@]}"; do
    mode=755
    [[ "$path" != share/* && "$path" != *.bash ]] || mode=644
    [[ -f "$1/$path" ]] || fail "$path not installed in $1"
    cmp -s "$src/${path/#share\/dockersand\/dockerfiles/dockerfiles}" "$1/$path" || fail "$path installed with different contents"
    [[ "$(stat -c %a "$1/$path")" == "$mode" ]] || fail "$path installed with mode $(stat -c %a "$1/$path"), not $mode"
  done
  [[ "$(cd "$1" && find bin/dockersand libexec/dockersand share/dockersand -type f | sort)" == \
     "$(printf '%s\n' "${expected[@]}" | sort)" ]] || fail "unexpected files installed in $1"
}

make -s -C "$src" DESTDIR="$fixture/nothing" >/dev/null
[[ ! -e "$fixture/nothing" ]] || fail 'make without a target installed something'
echo 'PASS: make without a target installs nothing'

destdir="$fixture/dest dir"
make -s -C "$src" install DESTDIR="$destdir"
assert_installed "$destdir/usr/local"
echo 'PASS: make install stages every file under DESTDIR, in /usr/local, with its mode'

prefix="$fixture/pre fix"
# Not ours, so uninstall must leave them
mkdir -p "$prefix/bin" "$prefix/libexec/other" "$prefix/share/other"
touch "$prefix/bin/other" "$prefix/libexec/other/hook" "$prefix/share/other/file"
make -s -C "$src" install PREFIX="$prefix"
assert_installed "$prefix"
# Over an install with a hook the checkout doesn't have, which must not stay
touch "$prefix/libexec/dockersand/hooks/gone"
make -s -C "$src" install PREFIX="$prefix"
assert_installed "$prefix"
echo 'PASS: make install honours PREFIX, and replaces an earlier install'

# The bundled hooks create the directories they mount
mkdir -p "$fixture/home"
launcher="$prefix/bin/dockersand"
run_sandbox "HOME=$fixture/home" claude
assert_arg "type=bind,\"src=$fixture/home/.claude\",\"dst=/home/work/.claude\""
# And no other copy of the hook: without the installed one, none runs
mv "$prefix/libexec/dockersand/hooks/claude" "$fixture/claude"
run_sandbox "HOME=$fixture/home" claude
mv "$fixture/claude" "$prefix/libexec/dockersand/hooks/claude"
assert_no_arg_matching '*"dst=/home/work/.claude"*'
echo 'PASS: the installed launcher runs the bundled hooks installed with it'

make -s -C "$src" uninstall DESTDIR="$destdir"
[[ -z "$(find "$destdir" ! -type d)" ]] || fail "uninstall left files under DESTDIR: $(find "$destdir" ! -type d)"
[[ ! -e "$destdir/usr/local/libexec/dockersand" && ! -e "$destdir/usr/local/share/dockersand" ]] ||
  fail 'uninstall left our directories under DESTDIR'
make -s -C "$src" uninstall PREFIX="$prefix"
[[ "$(cd "$prefix" && find . ! -type d | sort)" == $'./bin/other\n./libexec/other/hook\n./share/other/file' ]] ||
  fail "uninstall did not leave exactly the other files in the prefix: $(cd "$prefix" && find . ! -type d)"
[[ ! -e "$prefix/libexec/dockersand" && ! -e "$prefix/share/dockersand" ]] || fail 'uninstall left our directories'
echo 'PASS: make uninstall removes everything of ours, and nothing else'
