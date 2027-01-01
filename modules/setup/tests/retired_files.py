"""Files that published versions had and this one does not, for the removal of old copies.

Checks modules/setup/windows/retired-files.list against the history of main. Pass --write after moving
or deleting a program file. Needs the full history. Published versions are the first-parent commits."""
import hashlib, io, os, pathlib, re, subprocess, sys, tarfile

ROOT = pathlib.Path(__file__).resolve().parents[3]
LIST = ROOT / "modules/setup/windows/retired-files.list"
NOTE = r"panel/updates/\d{4}-\d\d-\d\d-\d{6}-[a-z0-9]+(-[a-z0-9]+)*\.json"  # Never removed, listed by the cleanup itself


def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args])


def published():
    # CI tests a temporary commit on top of main or the queue. Elsewhere leave out the commits of this branch.
    tip = "HEAD" if os.environ.get("GITHUB_ACTIONS") else git("merge-base", "HEAD", "origin/main").decode().strip()
    return git("rev-list", "--first-parent", tip).decode().split()


def expected():
    current = set((ROOT / "outputs/program-files.list").read_text(encoding="utf-8").split())
    found = set()
    for commit in published():
        # Archives apply export-ignore, so this is what users received.
        with tarfile.open(fileobj=io.BytesIO(git("archive", "--format=tar", commit))) as archive:
            for item in archive:
                if item.isfile() and item.name not in current and not re.fullmatch(NOTE, item.name):
                    content = archive.extractfile(item).read().replace(b"\r\n", b"\n")
                    found.add((item.name, hashlib.sha256(content).hexdigest()))
    return "".join(f"{digest} {name}\n" for name, digest in sorted(found))


if __name__ == "__main__":
    if git("rev-parse", "--is-shallow-repository").strip() != b"false":
        sys.exit("The full history is missing. Run: git fetch --unshallow")
    text = expected()
    if sys.argv[1:] == ["--write"]:
        LIST.write_text(text, encoding="utf-8", newline="\n")
    elif LIST.read_text(encoding="utf-8") != text:
        sys.exit("retired-files.list is outdated. Run: python3 -B modules/setup/tests/retired_files.py --write")
    print(f"{len(text.splitlines())} published contents of retired files.")
