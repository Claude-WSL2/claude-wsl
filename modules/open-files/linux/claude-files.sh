source /etc/claude-workspace/profile.sh
export GDK_BACKEND=x11
export XDG_RUNTIME_DIR=/run/claude-workspace/input-method
unset WAYLAND_DISPLAY
/usr/local/bin/claude-input-method
if [[ "$#" == 0 ]]; then
    mkdir -p -- "$HOME/Downloads"
    set -- "$HOME/Downloads"
fi
exec /usr/bin/thunar "$@"
