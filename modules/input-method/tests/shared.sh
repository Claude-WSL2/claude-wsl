#!/bin/bash
# Redirect workspace state, substitute all bus/daemon operations and skip real sleeps.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" XDG_CONFIG_HOME="$tmp/nested" WAYLAND_DISPLAY=test
export DBUS_SESSION_BUS_ADDRESS=unix:path=/mock/xfce XDG_RUNTIME_DIR=/other
runtime=$tmp/input-method
mkdir "$runtime"
sed 's|/run/claude-workspace|$HOME|g' linux/claude-input-method >"$tmp/init"
! grep -q /run/claude-workspace "$tmp/init" || exit 1
readlink() { [[ $1 == /proc/self/ns/net ]] && echo isolated; }
flock() { echo "$*" >>"$tmp/lock"; }
sleep() { :; }
dbus-send() {
    if [[ $* == *ListNames ]]; then [[ -e $tmp/bus ]]; return; fi
    [[ $* == *NameHasOwner*org.fcitx.Fcitx5 ]] || return 2
    [[ -e $tmp/owner ]] && echo 'boolean true'
}
dbus-daemon() {
    [[ $* == "--session --address=unix:path=$runtime/bus --fork --nopidfile" ]]
    echo bus >>"$tmp/events"
    touch "$tmp/bus"
}
fcitx5() {
    [[ $* == '-d --disable=wayland,cloudpinyin --verbose=default=2' ]]
    [[ $XDG_RUNTIME_DIR == "$runtime" && $XDG_CONFIG_HOME == "$HOME/.config" ]]
    [[ $DBUS_SESSION_BUS_ADDRESS == "unix:path=$runtime/bus" ]]
    [[ ! -v WAYLAND_DISPLAY && $GDK_BACKEND == x11 && $MOZ_ENABLE_WAYLAND == 0 ]]
    echo daemon >>"$tmp/events"
    case $mode in ready) touch "$tmp/owner";; failed) return 23;; esac
}
run_init() {
    local mode=$1 status
    set +e
    ( source "$tmp/init" ) 2>"$tmp/error"
    status=$?
    set -e
    [[ $status == "$2" ]]
}
echo outside >"$tmp/netns-id"
run_init ready 1
[[ ! -e $tmp/lock && ! -e $tmp/events ]]
echo isolated >"$tmp/netns-id"
run_init ready 0
run_init ready 0
[[ $(<"$tmp/events") == $'bus\ndaemon' && $(<"$tmp/lock") == $'-x 8\n-u 8\n-x 8\n-u 8' ]]
rm "$tmp/owner"
run_init failed 23
run_init timeout 1
grep -q 'Chinese input method did not start' "$tmp/error"
[[ $(<"$tmp/events") == $'bus\ndaemon\ndaemon\ndaemon' ]]
echo 'Shared input checks passed'
