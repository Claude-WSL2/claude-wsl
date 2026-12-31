"""Recognize one owned tmux pane and paste paths without running them."""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess


def require(value, message='Invalid terminal'):
    if not value:
        raise ValueError(message)


def terminal_state(token):
    """Read only the current line in the one owned pane. Never log its contents."""
    require(re.fullmatch('[a-f0-9]{32}', token))
    command = ['/usr/bin/tmux', '-L', 'cw-' + token]
    def query(*args):
        return subprocess.check_output(command + list(args), timeout=2, stderr=subprocess.DEVNULL).decode().rstrip('\n')
    fmt = '#{session_attached}:#{window_panes}:#{pane_in_mode}:#{pane_dead}:#{cursor_y}:#{cursor_x}:#{pane_tty}:#{pane_id}:#{pane_pid}'
    state = query('display-message', '-p', '-t', '=paste:', fmt)
    fields = state.split(':')
    require(fields[:4] == ['1', '1', '0', '0'])
    y, x, tty, pane, owner = fields[4:]
    require(re.fullmatch(r'/dev/pts/[0-9]+', tty))
    # Linux /proc stat reports the controlling terminal's foreground process group.
    info = Path('/proc', owner, 'stat').read_text().rsplit(')', 1)[1].split()
    foreground = int(info[5])
    require(foreground > 0)
    process = Path('/proc', str(foreground))
    executable = (process / 'exe').readlink()
    require((process / 'fd/0').readlink() == Path(tty))
    row = query('capture-pane', '-p', '-t', pane, '-S', y, '-E', y)
    if executable == Path('/usr/bin/bash'):
        require(re.match(r'^claude-wsl:.*\$(?: |$)', row) and foreground == int(owner),
                'Only the interactive shell prompt accepts paths')
        kind = 'bash'
    elif (executable.name == 'claude' or executable.parent == Path('/home/claude/.local/share/claude/versions')):
        # A selection menu also uses ❯. Require the framed input row, with
        # the cursor beyond the prompt marker, before inserting any paths.
        require(int(y) > 0 and int(x) >= 2 and re.match(r'^[❯›](?:\s|$)', row),
                'Return to the Claude Code prompt')
        above = str(int(y) - 1)
        border = query('capture-pane', '-p', '-t', pane, '-S', above, '-E', above)
        require(re.match('^─{8,}', border), 'Not an editable Claude Code prompt')
        kind = 'claude'
    else:
        raise ValueError('No recognized terminal prompt')
    return (kind, token, pane, foreground, state, hashlib.sha256(row.encode()).digest())


def paste_terminal(before, paths):
    kind, token, pane = before[:3]
    paths = [str(p) for p in paths]
    require(not any(re.search(r'[\x00-\x1f\x7f]', p) for p in paths))
    text = shlex.join(paths) if kind == 'bash' else ' '.join(
        json.dumps(p, ensure_ascii=False) if re.search(r'[\s"\\]', p) else p for p in paths)
    command = ['/usr/bin/tmux', '-L', 'cw-' + token]
    name = 'files-' + os.urandom(8).hex()
    subprocess.run(command + ['load-buffer', '-b', name, '-'], input=text.encode(),
                   check=True, timeout=4, stderr=subprocess.DEVNULL)
    try:
        require(terminal_state(token) == before, 'Terminal changed')
        subprocess.run(command + ['paste-buffer', '-p', '-d', '-b', name, '-t', pane],
                       check=True, timeout=2, stderr=subprocess.DEVNULL)
    finally:
        subprocess.run(command + ['delete-buffer', '-b', name], stderr=subprocess.DEVNULL, timeout=2)
