# Runs as root in the existing distro, after verified-egress.py. Only the
# unprivileged process inside claude-work sees the network response first.
def receive():
    worker = sys.stdin.buffer.read(int(sys.argv[3]))
    url = sys.stdin.buffer.read(8193)
    if len(worker) != int(sys.argv[3]) or not 0 < len(url) <= 8192:
        raise SystemExit(1)
    before = verified()
    try:
        result = subprocess.run([
            '/usr/sbin/ip', 'netns', 'exec', 'claude-work', '/usr/sbin/runuser', '-u', 'claude', '--',
            '/usr/bin/env', '-i', '/usr/bin/python3', '-IB', '-c',
            'import sys; exec(sys.stdin.buffer.read(int(sys.argv[1])))', str(len(worker))],
            input=worker + url, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=22)
    finally:
        if verified() != before:
            raise SystemExit(1)
    if result.returncode or not 0 < len(result.stdout) <= 20 * 1024 * 1024:
        raise SystemExit(1)
    sys.stdout.buffer.write(result.stdout)


try:
    receive()
except Exception:
    raise SystemExit(1) from None
