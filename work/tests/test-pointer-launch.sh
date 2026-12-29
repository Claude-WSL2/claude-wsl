#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
# Exercise the actual environment selection without starting a desktop or network.
selection=$(sed -n '/^ *pointer=()/,/^ *esac$/p' work/linux/workspace-manager)
check() {
    local expected=$1
    shift
    eval "$selection"
    [[ ${pointer[*]} == "$expected" ]] || { echo "Wrong pointer for $*" >&2; exit 1; }
}
unset XCURSOR_SIZE
CLAUDE_WSLG_POINTER=24
desktop=/usr/local/bin/claude-desktop
native=(/usr/bin/env CLAUDE_NATIVE_DIALOGS=1 "$desktop")
check XCURSOR_SIZE=24 "$desktop"
check XCURSOR_SIZE=24 "${native[@]}"
for alerts in auto standard; do
    check XCURSOR_SIZE=24 /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 "CLAUDE_DESKTOP_ALERTS=$alerts" "$desktop"
    check XCURSOR_SIZE=24 /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 "CLAUDE_DESKTOP_ALERTS=$alerts" CLAUDE_DESKTOP_XIM=1 "$desktop"
done
check XCURSOR_SIZE=24 /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 CLAUDE_DESKTOP_XIM=1 "$desktop"
check '' /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 OTHER=1 "$desktop"
check '' /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 CLAUDE_DESKTOP_ALERTS=auto /bin/bash "$desktop"
check '' /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 /bin/bash
check '' /usr/bin/env OTHER=1 "$desktop"
XCURSOR_SIZE=37 check XCURSOR_SIZE=37 "${native[@]}"
CLAUDE_WSLG_POINTER=invalid check '' "${native[@]}"
