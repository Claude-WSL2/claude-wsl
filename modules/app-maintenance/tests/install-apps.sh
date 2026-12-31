#!/bin/bash
# Run the real install-apps, retry-curl and update-desktop with replaced downloads. Offline, in a DISPOSABLE container:
#   docker run --rm --network none -v "$PWD:/src:ro" ubuntu:24.04 bash /src/modules/app-maintenance/tests/install-apps.sh
set -euo pipefail
[[ "$EUID" == 0 && -e /.dockerenv ]] || { echo 'Use a disposable Ubuntu 24.04 container.' >&2; exit 1; }
linux=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../linux" && pwd)
export LC_ALL=C.UTF-8
useradd -m claude
mkdir -p /run/claude-workspace
fail() { cat /tmp/log; echo "FAIL $1"; exit 1; }
says() { grep -qF -- "$1" /tmp/log || fail "does not say $1"; }
silent() { if grep -qF -- "$1" /tmp/log; then fail "says $1"; fi; }
run() { # EXPECTED_EXIT COMMAND...
    local code=0
    "${@:2}" >/tmp/log 2>&1 || code=$?
    [[ "$code" == "$1" ]] || fail "exit $code instead of $1"
}
stub() { printf '#!/bin/bash\n%s\n' "$2" >"$1"; chmod 755 "$1"; }

echo elsewhere >/run/claude-workspace/netns-id
stub /usr/local/sbin/claude-install-tools 'echo "tool $*"; [[ ! -e /tmp/broken-$1 ]]'
run 1 bash "$linux/install-apps"
says 'Use .\Claude-WSL install-apps.'; silent '== '; silent 'tool '
echo 'ok   nothing is downloaded outside the workspace network'

readlink /proc/self/ns/net >/run/claude-workspace/netns-id
stub /usr/local/bin/claude-install-user \
    '[[ "$(id -un)" == claude && ! -v SECRET ]] || exit 1; mkdir -p ~/.local/bin; cp /bin/true ~/.local/bin/claude; echo "user install"'
export SECRET=1
run 0 bash "$linux/install-apps"
[[ "$(head -n 1 /tmp/log)" == '== 下载并安装应用' ]] || fail 'the panel does not see the start'
says '已安装：Claude Code  Node.js'; silent firefox; silent 'Claude Desktop'
echo 'ok   the base installation gets only its own applications'

stub /usr/local/bin/claude-browser true
stub /usr/local/sbin/claude-update-desktop 'echo "desktop install"'
touch /tmp/broken-node
run 1 bash "$linux/install-apps"
says '已安装：Claude Code  Firefox  Claude Desktop'; says '没有装上：Node.js'
silent 'user install'; says 'tool firefox'; says 'desktop install'
rm /tmp/broken-node
run 0 bash "$linux/install-apps"
says '已安装：Claude Code  Node.js  Firefox  Claude Desktop'; silent '没有装上'
echo 'ok   one failure keeps nothing else back and another run completes it'

stub /usr/bin/curl 'echo "curl $*"; n=$(($(cat /tmp/tries 2>/dev/null || echo 0) + 1)); echo $n >/tmp/tries; ((n >= ${good:-1}))'
stub /usr/local/bin/sleep true
good=3 run 0 bash "$linux/retry-curl" -o '/tmp/a b' https://example.invalid/
[[ "$(grep -cF 'curl --continue-at - --connect-timeout 15 --max-time 900 -o /tmp/a b https://example.invalid/' /tmp/log)" == 3 ]] || fail 'three attempts expected'
rm /tmp/tries
good=99 run 1 bash "$linux/retry-curl" --output /tmp/a https://example.invalid/
[[ "$(cat /tmp/tries)" == 5 ]] || fail 'five attempts expected'
rm /tmp/tries
run 0 bash "$linux/retry-curl" https://example.invalid/
says 'curl --retry 3'; silent '--continue-at'
echo 'ok   interrupted downloads resume and give up after five attempts'

stub /usr/local/bin/apt-get 'echo "apt $*"; exit 9'
stub /usr/local/bin/pgrep 'exit 1'
stub /usr/local/bin/gpg 'echo "fpr:::::::::${fingerprint:-0000}:"'
export PATH=/usr/local/bin:$PATH
run 1 bash "$linux/update-desktop"; silent 'apt '
fingerprint=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE run 9 bash "$linux/update-desktop"
[[ "$(grep -c '^apt ' /tmp/log)" == 2 ]] || fail 'two updates expected'
says 'Dir::Etc::sourcelist=/etc/apt/sources.list.d/claude-desktop.list'
echo 'ok   an unknown signing key stops the installation before any download, and only its own source can fail it'
stub /usr/local/bin/pgrep true
run 1 bash "$linux/update-desktop"; says 'close the Linux Claude Desktop'; silent 'apt '
run 3 bash "$linux/update-apps"; says '请先保存工作'; silent 'apt '; silent '== '
echo 'ok   running applications are left alone'
