#!/bin/bash
# bash modules/claude-code/tests/launch.sh: run the real scripts in a private home. Nothing is downloaded.
set -euo pipefail
cd "$(dirname "$0")/../linux"
source=$PWD
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp/home
mkdir -p "$HOME/.local/bin" "$HOME/projects/demo" "$HOME/projects/中文 项目" "$HOME/projects/.hidden"
touch -d '2 hours ago' "$HOME/projects/demo"
touch -d '1 hour ago' "$HOME/projects/中文 项目"
printf '#!/bin/bash\npwd; printf "<%%s>" "$@"\nexit "${claude_exit:-0}"\n' >"$HOME/.local/bin/claude"
chmod 755 "$HOME/.local/bin/claude"
run() { bash "$source/claude-code" "$@" </dev/null 2>"$tmp/error"; }
fail() { echo "FAIL $1" >&2; exit 1; }

[[ "$(run demo --continue 'a b' '' '*' '$(id)')" == "$HOME/projects/demo"$'\n<--continue><a b><><*><$(id)>' ]]
[[ "$(run '中文 项目')" == "$HOME/projects/中文 项目"$'\n<>' ]]
[[ "$(run --version)" == "$HOME/projects"$'\n<--version>' ]]
[[ "$(run)" == "$HOME/projects"$'\n<>' ]]  # Without a terminal nobody can choose.
code=0; claude_exit=7 run demo >/dev/null || code=$?
[[ "$code" == 7 ]]
echo 'ok   a project opens and every argument and the exit code pass unchanged'

for name in ../demo demo/ "$HOME/projects/demo" . .. .hidden missing ''; do
    if run "$name" >"$tmp/output"; then fail "accepted '$name'"; fi
    [[ ! -s "$tmp/output" ]] || fail "started Claude Code for '$name'"
    grep -q '没有找到项目' "$tmp/error"
done
echo 'ok   paths, hidden and missing projects are refused'

choose() { printf '%s\n' "$1" | script -qec "bash '$source/claude-code'" /dev/null | tr -d '\r'; }
[[ "$(choose 1)" == *'1  中文 项目'*'2  demo'*"$HOME/projects/中文 项目"$'\n<>' ]]
[[ "$(choose '')" == *"$HOME/projects"$'\n<>' ]]
for number in 0 3 x 1x; do [[ "$(choose "$number")" == *'没有这个编号。'* ]] || fail "chose $number"; done
echo 'ok   the menu lists the latest project first and accepts only its numbers'

# The installation, with the download replaced.
mkdir "$tmp/bin"
sed -e "s|source /etc/claude-workspace/profile.sh|PATH=$tmp/bin:\$PATH|" -e 's|\$EUID|$test_uid|' \
    "$source/install-claude.sh" >"$tmp/install"
cat >"$tmp/bin/curl" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >>"$HOME/requests"
[[ -z "${offline:-}" ]] || exit 7
printf 'printf "installer %%s %%s\\n" "$1" "$(readlink "${PATH%%%%:*}/curl")"\n' >"${@: -1}"
STUB
chmod 755 "$tmp/bin/curl"
output=$(test_uid=1000 bash "$tmp/install")
[[ "$output" == 'installer stable /usr/local/bin/claude-retry-curl'$'\n'*'<--version>' ]]
grep -q 'https://claude.ai/install.sh' "$HOME/requests"
rm "$HOME/requests"
if test_uid=0 bash "$tmp/install" 2>/dev/null; then fail 'installed as root'; fi
[[ ! -e "$HOME/requests" ]]
cp "$HOME/.local/bin/claude" "$tmp/before"
if offline=1 test_uid=1000 bash "$tmp/install" >"$tmp/output"; then fail 'a failed download succeeded'; fi
[[ ! -s "$tmp/output" ]]
cmp "$tmp/before" "$HOME/.local/bin/claude"
echo 'ok   the installer runs as the user, uses the retrying download and keeps the old CLI on failure'
