#!/bin/bash
set -eu
cd "$(dirname "$0")/../../.."
# Run the actual post-drop entry with the final exec replaced by an observation.
selection=$(sed -e 's|^source /usr/local/libexec/claude-wslg-pointer$|source modules/launch/linux/wslg-pointer|' \
    -e '/^source \/etc\//,$d' work/linux/workspace-launch)
check() {
    local expected=$1
    shift
    local actual
    actual=$(env -i /bin/bash -c "$selection"'
        printf "%s" "${XCURSOR_SIZE:-}"' test "${XCURSOR_SIZE:-${CLAUDE_WSLG_POINTER:-}}" "$@")
    [[ $actual == "$expected" ]] || { echo "Wrong pointer for $*" >&2; exit 1; }
}
unset XCURSOR_SIZE
CLAUDE_WSLG_POINTER=24
desktop=/usr/local/bin/claude-desktop
native=(/usr/bin/env CLAUDE_NATIVE_DIALOGS=1)
check 24 "$desktop"
check 24 "${native[@]}" "$desktop"
for alerts in auto standard; do
    check 24 "${native[@]}" "CLAUDE_DESKTOP_ALERTS=$alerts" "$desktop"
    check 24 "${native[@]}" "CLAUDE_DESKTOP_ALERTS=$alerts" CLAUDE_DESKTOP_XIM=1 "$desktop"
done
check 24 "${native[@]}" CLAUDE_DESKTOP_XIM=1 "$desktop"
check 24 "${native[@]}" CLAUDE_DESKTOP_XIM=1 CLAUDE_DESKTOP_ALERTS=auto "$desktop"
check 24 /usr/bin/env CLAUDE_DESKTOP_ALERTS=standard CLAUDE_NATIVE_DIALOGS=1 "$desktop"
check '' "${native[@]}" CLAUDE_DESKTOP_ALERTS=auto /bin/bash "$desktop"
check '' "${native[@]}" /bin/bash
check '' /usr/bin/env OTHER=1 "$desktop"
check '' "${native[@]}" OTHER=1 "$desktop"
check '' /usr/local/bin/claude-trial-desktop
check '' /bin/bash
XCURSOR_SIZE=37 check 37 "${native[@]}" "$desktop"
CLAUDE_WSLG_POINTER=invalid check '' "${native[@]}" "$desktop"

for cmd in claude-browser claude-files codex-desktop-isolated claude-open-file; do
    check 24 "/usr/local/bin/$cmd"
done
for invalid in 0 01 10000 -1 '24;false'; do
    CLAUDE_WSLG_POINTER=$invalid check '' "$desktop"
done
