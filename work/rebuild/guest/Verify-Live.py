"""Verify the original workstation's deployed guest files from Windows without writing to WSL."""
import argparse
import base64
import gzip
import json
import os
import subprocess

import deploy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--distro", default="Claude-WSL")
    args = parser.parse_args()
    rows = [[row, base64.b64encode(data).decode()] for _, row, data in deploy.source_files()]
    payload = json.dumps({"implementation": deploy.guest_file("deploy.py").read_text(encoding="utf-8"),
                          "rows": rows, "components": list(deploy.load_components())})
    check = """
import argparse, base64, gzip, json, sys
from pathlib import Path
release = json.loads(gzip.decompress(sys.stdin.buffer.read()))
ns = {"__file__": "/dev/stdin", "__name__": "verify_release"}
exec(compile(release["implementation"], "deploy.py", "exec"), ns)
rows = [(Path(r["path"]), r, base64.b64decode(content)) for r, content in release["rows"]]
args = argparse.Namespace(rehearsal=False, live=True)
selected = Path("/var/lib/claude-workstation-rebuild/components.json")
args.components = json.loads(selected.read_text()) if selected.exists() else release["components"]
rows = [row for row in rows if row[1]["component"] in args.components]
ns["verify"](rows, ns["get_pin"](args), args)
"""
    subprocess.run(["wsl.exe", "-d", args.distro, "-u", "root", "--exec", "python3", "-c", check],
                   input=gzip.compress(payload.encode()), env={**os.environ, "WSL_UTF8": "1"}, check=True)


if __name__ == "__main__":
    main()
