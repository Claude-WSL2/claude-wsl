#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Redirect only the two external commands in a private copy.
sed -e 's|^/usr/local/bin/claude-input-method$|/bin/bash ./init|' \
    -e 's|^exec /usr/bin/fcitx5-config-qt |exec /bin/bash ./settings |' \
    linux/claude-input-method-settings > "$tmp/entry"
cd "$tmp"
if grep -Eq 'claude-input-method|fcitx5-config-qt' entry; then
    echo 'Unmatched input method command' >&2
    exit 1
fi
cat > init <<'EOF'
set -eu
[[ $# == 0 && $WAYLAND_DISPLAY == wayland-test && $XDG_RUNTIME_DIR == /other ]]
echo init
exit "$INIT_STATUS"
EOF
cat > settings <<'EOF'
set -eu
[[ $QT_QPA_PLATFORM == xcb && $DISPLAY == :42 && ! -v WAYLAND_DISPLAY ]]
[[ $XDG_RUNTIME_DIR == /run/claude-workspace/input-method ]]
echo settings
printf '%q\n' "$@"
EOF

export DISPLAY=:42 WAYLAND_DISPLAY=wayland-test QT_QPA_PLATFORM=wayland XDG_RUNTIME_DIR=/other
args=(--page 'two words' '' '*' '拼音')
INIT_STATUS=0 /bin/bash entry "${args[@]}" > actual
printf '%q\n' init settings "${args[@]}" > expected
diff -u expected actual
[[ $QT_QPA_PLATFORM == wayland && $WAYLAND_DISPLAY == wayland-test && $XDG_RUNTIME_DIR == /other ]]

status=0
INIT_STATUS=23 /bin/bash entry > actual || status=$?
[[ $status == 23 && $(<actual) == init ]]
