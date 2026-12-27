"""Resolve current versions before cache lookup. Verify on both cache hits and misses."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

root = Path(os.environ["RUNNER_TEMP"])
manifest = root / "downloads.json"


def resolve(kind):
    files = {}
    if kind in ("resume", "wsl"):
        base = "https://releases.ubuntu.com/noble/"
        sums = subprocess.check_output(["curl", "-fsSL", "--retry", "1", base + "SHA256SUMS"], text=True)
        digest, name = re.findall(r"^([a-f0-9]{64}) +\*?(ubuntu-24\.04[0-9.]*-wsl-amd64\.wsl)$", sums, re.M)[-1]
        files["ubuntu.wsl"] = (base + name, digest)
    if kind in ("linux", "wsl"):
        target, ext = ("linux", "gz") if kind == "linux" else ("windows", "zip")
        for attempt in range(2):
            try:
                release = json.loads(subprocess.check_output(["gh", "api", "repos/MetaCubeX/mihomo/releases/latest"]))
                break
            except subprocess.CalledProcessError:
                if attempt:
                    raise
        asset, = [a for a in release["assets"] if a["name"].startswith(f"mihomo-{target}-amd64-compatible-v")
                  and a["name"].endswith("." + ext)]
        url = asset["browser_download_url"]
        if not url.startswith("https://github.com/MetaCubeX/mihomo/releases/download/"):
            raise ValueError("Unexpected mihomo source")
        files["mihomo." + ext] = (url, asset["digest"].removeprefix("sha256:"))
    if not files or not all(re.fullmatch("[a-f0-9]{64}", digest) for _, digest in files.values()):
        raise ValueError("Missing download digest")
    manifest.write_text(json.dumps(files))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("key=" + "-".join(digest for _, digest in files.values()), file=output)


def fetch():
    folder = root / "assets"
    folder.mkdir(exist_ok=True)
    for name, (url, digest) in json.loads(manifest.read_text()).items():
        path = folder / name
        if not path.is_file():
            subprocess.run(["curl", "-fsSL", "--retry", "1", "--max-time", "300", url, "-o", path], check=True)
        sha = hashlib.sha256()
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                sha.update(block)
        if sha.hexdigest() != digest:
            raise ValueError("Checksum mismatch for " + name)


if __name__ == "__main__":
    if sys.argv[1] == "fetch":
        fetch()
    else:
        resolve(sys.argv[1])
