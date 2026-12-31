# Avoid the native Wayland window path after WSLg Weston/RDP crashes.
export GDK_BACKEND=x11
export GALLIUM_DRIVER=d3d12
export MOZ_ENABLE_WAYLAND=0
unset WAYLAND_DISPLAY
export XDG_RUNTIME_DIR=/run/claude-workspace/input-method
/usr/local/bin/claude-input-method
exec /opt/firefox/firefox --profile "$HOME/.mozilla/claude-workspace" "$@"
