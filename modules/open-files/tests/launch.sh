#!/bin/bash
# Run the real shell branches with private paths and a recording exec builtin.
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
for file in work/linux/claude-{browser,files} modules/open-files/linux/{claude-*.sh,claude-chrome,xdg-open,register-file-handlers}; do
    sed -e 's|/run/claude-workspace/netns-id|./netns-id|g' \
        -e 's|readlink /proc/self/ns/net|echo isolated|' \
        -e 's|source /usr/local/libexec/|source ./|' \
        -e 's|source /etc/claude-workspace/profile.sh|:|' \
        -e 's|^/usr/local/bin/claude-input-method$|init|' \
        -e 's|\$EUID|$test_uid|g' "$file" > "$tmp/${file##*/}"
done
cd "$tmp"
export HOME="$PWD" WAYLAND_DISPLAY=wayland-test
test_uid=1000
unset CLAUDE_XFCE_TRIAL init_status
init() {
    [[ "$GDK_BACKEND" == x11 && ! -v WAYLAND_DISPLAY && "$XDG_RUNTIME_DIR" == /run/claude-workspace/input-method ]]
    return "${init_status:-0}"
}
exec() { printf '%s\0' "$@"; exit 0; }
run() ( entry=$1; shift; source "./$entry" )
expect() {
    printf '%s\0' "$@" > expected
    cmp expected actual
}
args=('中文 文件' 'https://example.invalid/a?x=1&y=2' '' '*')
for name in claude-browser claude-files claude-chrome; do
    echo outside > netns-id
    if run "$name" > actual 2> error; then exit 1; fi
    [[ ! -s actual && -s error ]]
    echo isolated > netns-id
    if [[ $name != claude-chrome ]]; then
        CLAUDE_XFCE_TRIAL=1 run "$name" "${args[@]}" > actual
        expect /usr/local/libexec/claude_trial_launch.py "/usr/local/bin/$name" "${args[@]}"
        set +e
        init_status=23 run "$name" > actual
        status=$?
        set -e
        [[ $status == 23 && ! -s actual ]]
    fi
done
run claude-browser "${args[@]}" > actual
expect /opt/firefox/firefox --profile "$HOME/.mozilla/claude-workspace" "${args[@]}"
run claude-files > actual
expect /usr/bin/thunar "$HOME/Downloads"
[[ -d Downloads ]]
run claude-files "${args[@]}" > actual
expect /usr/bin/thunar "${args[@]}"
run claude-chrome "${args[@]}" > actual
expect /usr/bin/python3 -I /usr/local/libexec/claude_launch.py chrome "${args[@]}"
run xdg-open "${args[@]}" > actual
expect /usr/local/bin/claude-open-file "${args[@]}"
update-desktop-database() { [[ $1 == "$HOME/.local/share/applications" ]]; }
xdg-mime() { [[ $1 == default ]]; printf '%s\n' "$2"; }
run register-file-handlers > actual
printf '%s\n' claude-{local-viewer,files,firefox}.desktop > expected
cmp expected actual
