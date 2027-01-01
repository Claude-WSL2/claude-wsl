#!/bin/bash
# Which commands workspace-manager opens, and which it refuses, when the Linux disk cannot be written.
set -eu
cd "$(dirname "$0")/../../.."
# The actual selection, with the write probe and the start replaced by an observation.
selection=$(sed -n '/^        # Xfce and Claude Desktop come from Windows/,/^        esac$/p' modules/workspace/linux/workspace-manager)
[[ $selection == *esac ]] || { echo 'The disk check has moved' >&2; exit 1; }
check() {
    local expected=$1 actual
    shift
    actual=$(/bin/bash -euc 'check_disk() { printf %s "$1"; }; action=$1; shift; '"$selection" test "$@")
    [[ $actual == "$expected" ]] || { echo "Got '$actual' instead of '$expected' for $*" >&2; exit 1; }
}
bin=/usr/local/bin
# As built by Clipboard-Bridge.cs and Launch.ps1.
check stop run /usr/bin/env CLAUDE_CLIPBOARD_STDIO=1 CLAUDE_TRIAL_SIZE=1440x900 CLAUDE_CLIPBOARD_MODE=attach-v1 $bin/claude-trial-desktop
check stop run /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 $bin/claude-desktop
check stop run $bin/claude-desktop
check stop run $bin/claude-files
check stop browser $bin/claude-browser about:blank
terminal=/usr/local/libexec/claude-clipboard-terminal
check stop run $terminal token $bin/claude-code
check warn run $terminal token /bin/bash --login
check warn shell /bin/bash -c exit
check warn offline /bin/bash -c exit
# The clipboard asks often and reports its own errors.
check '' run /usr/bin/env CLAUDE_CLIPBOARD_STDIO=1 /usr/local/libexec/claude-clipboard-bridge --attach 1
check '' run /usr/bin/env
check '' run tmux ls
echo 'Disk check selection passed.'
