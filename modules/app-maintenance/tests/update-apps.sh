#!/bin/bash
# Run the real update-apps with the real apt while a package source is unreachable. Offline, in a DISPOSABLE container:
#   docker run --rm --network none -v "$PWD:/src:ro" ubuntu:24.04 bash /src/modules/app-maintenance/tests/update-apps.sh
set -euo pipefail
[[ "$EUID" == 0 && -e /.dockerenv ]] || { echo 'Use a disposable Ubuntu 24.04 container.' >&2; exit 1; }
linux=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../linux" && pwd)
shared=$linux/../../workspace/linux
sources=/etc/apt/sources.list.d
export LC_ALL=C.UTF-8
mkdir -p /run/claude-workspace
readlink /proc/self/ns/net >/run/claude-workspace/netns-id
rm -f "$sources"/*
install -m 0644 "$shared/apt-proxy.conf" /etc/apt/apt.conf.d/99claude-workspace-proxy  # Nothing listens there.
install -m 0644 "$linux/claude-desktop-archive-keyring.asc" /usr/share/keyrings/

offer() { # DIRECTORY VERSION PACKAGE...
    local package build=/tmp/build
    rm -rf "$1"; mkdir -p "$1"
    for package in "${@:3}"; do
        mkdir -p "$build/DEBIAN"
        printf 'Package: %s\nVersion: %s\nArchitecture: all\nMaintainer: test\nDescription: test\n' "$package" "$2" >"$build/DEBIAN/control"
        dpkg-deb -b "$build" "$1/$package.deb" >/dev/null
        { cat "$build/DEBIAN/control"; printf 'Filename: ./%s.deb\nSize: %s\nSHA256: %s\n\n' "$package" \
            "$(stat -c %s "$1/$package.deb")" "$(sha256sum "$1/$package.deb" | cut -d ' ' -f 1)"; } >>"$1/Packages"
    done
}
update() { # LABEL EXPECTED_EXIT
    local code=0
    label=$1
    bash "$linux/update-apps" >/tmp/log 2>&1 || code=$?
    [[ "$code" == "$2" ]] || fail "exit $code instead of $2"
}
fail() { cat /tmp/log; echo "FAIL $label: $1"; exit 1; }
says() { grep -qF -- "$1" /tmp/log || fail "does not say $1"; }
silent() { if grep -qF -- "$1" /tmp/log; then fail "says $1"; fi; }
has() { [[ "$(dpkg-query -W -f '${Version}' "$1")" == "$2" ]] || fail "$1 is not version $2"; }
passed() { echo "ok   $label"; }

offer /old 1 security-fix vendor-app claude-desktop
dpkg -i /old/*.deb >/dev/null
apt-mark hold claude-desktop >/dev/null
echo 'deb [trusted=yes] copy:/ubuntu ./' >"$sources/ubuntu.list"

offer /ubuntu 2 security-fix claude-desktop
update 'everything is updated' 0
has security-fix 2; has claude-desktop 2; says '  security-fix  1 -> 2'; silent '没有刷新成功'; silent '没有更新成功'
[[ "$(apt-mark showhold)" == claude-desktop ]] || fail 'claude-desktop is no longer held'
passed
update 'nothing to update' 0
says '没有可更新的内容。'; passed

install -m 0644 "$linux/claude-desktop.list" "$sources/"
offer /ubuntu 3 security-fix
update 'an unreachable source keeps nothing else back' 1
has security-fix 3
says '没有刷新成功的软件源：claude-desktop（downloads.claude.ai）'; silent '没有更新成功'; passed
update 'nothing else to update while a source is unreachable' 1
says '这次没有装上任何更新。'; silent '没有可更新的内容'; passed
rm "$sources/claude-desktop.list"

echo 'deb copy:/unsigned ./' >"$sources/unsigned.list"
offer /ubuntu 4 security-fix; offer /unsigned 9 vendor-app
update 'a rejected source keeps nothing else back' 1
has security-fix 4; has vendor-app 1; says '没有刷新成功的软件源：原因见上方记录'; passed
rm "$sources/unsigned.list"

echo 'deb [trusted=yes] copy:/vendor ./' >"$sources/vendor.list"
offer /ubuntu 5 security-fix; offer /vendor 5 vendor-app
apt-get update >/dev/null 2>&1
rm -r /vendor  # Its index stays and still offers version 5.
update 'a package that cannot be fetched keeps nothing else back' 1
has security-fix 5; has vendor-app 1; says '没有更新成功：部分软件包'; passed

rm -r /ubuntu
update 'no source can be reached' 1
says '没有刷新成功的软件源'; says '没有更新成功：全部软件包'; silent 'Calculating upgrade'; passed
