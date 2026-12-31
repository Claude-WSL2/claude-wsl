"""Offline direct upgrades with Windows PowerShell 5.1. See update-baseline.md."""
import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[3]
FIXTURE = Path(__file__).with_name("update-history.b64")
UPDATER = "outputs/Update-Project.ps1"
VERSION = "version.txt"
# Release commit, original Git blob, and a file this particular generation checks.
CASES = [
    ("283278fc4e23d96d9652664faa37e3ec4972a4e2", "e1960247dcd0cafb55a43031a5ec108da872d6d0", "outputs/Setup.ps1"),
    ("b0ec71ab97024c7f75a68aa96b0b1c3ce9bc79c3", "a5f905ee51a5b3ecededc28f866bd6ada4b1fa40", "outputs/Clipboard-Files.cs"),
    ("3866dee4a52f54574637b9af33661d036fe9d4ef", "226ee1e2ac73493320a89c5203c83946235e44b2", "outputs/Desktop-Drop.cs"),
    ("b060722fb9d66180a1a919c08521d48e3f4441b5", "413bf54844cd3e7810eedaa902b57e3b5afd9e6f", "outputs/Native-Dialogs.cs"),
    ("5d42f4c498993edb7dd81a680144963007698f65", "b861befd81b2822e9dd670a506c0f6d89717241d", "outputs/Launch.ps1"),
]
PRIVATE = {
    "runtime/proxy/exit.json": b'{"fixture":true}',
    "runtime/proxy/approved-exit.pin": b"private",
    "runtime/launch.json": b"{}\n",
    "personal/notes.txt": b"keep me",
    "outputs/obsolete-fixture.ps1": b"throw 'must never run'",
}


def git(*args):
    return subprocess.check_output(["git", "--no-lazy-fetch", *args], cwd=ROOT)


def archive(commit):
    return git("archive", "--format=zip", "--prefix=release/", commit)


def historical_data():
    samples = {}
    for commit, _, _ in CASES:
        with zipfile.ZipFile(io.BytesIO(archive(commit))) as z:
            samples[commit] = {
                "paths": sorted(n.removeprefix("release/") for n in z.namelist() if not n.endswith("/")),
                "version": z.read("release/" + VERSION).decode(),
                "source": git("show", f"{commit}:{UPDATER}").decode(),
            }
    return samples


def snapshot(root):
    return {p.relative_to(root).as_posix(): p.read_bytes() for p in root.rglob("*") if p.is_file()}


def compare(actual, expected):
    changed = [n for n in actual.keys() | expected.keys() if actual.get(n) != expected.get(n)]
    if changed:
        raise AssertionError(f"Unexpected file differences ({len(changed)}): {sorted(changed)[:10]}")


def seed(root, sample):
    # Recreate the released paths, not another copy of every old binary.
    files = dict.fromkeys(sample["paths"], b"old")
    files.update(PRIVATE)
    # Distinguish a premature version write even when testing the same commit.
    files[VERSION] = sample["version"].rstrip().encode()
    files[UPDATER] = sample["source"].encode()
    for name, data in files.items():
        path = root / name
        if not path.resolve().is_relative_to(root):
            raise ValueError(name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    return files


def offline_script(sample, blob):
    source = sample["source"]
    data = source.encode()
    if hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest() != blob:
        raise ValueError(f"Historical updater differs from {blob}")
    # Same download seam as Test-XfceUpdate. Disable Check as well.
    start = source.index("Invoke-WebRequest ")
    end = source.index(" -OutFile $archive", start) + len(" -OutFile $archive")
    source = source[:start] + "[IO.File]::Copy($env:CW_TEST_ZIP, $archive)" + source[end:]
    start = source.index("$commit = Invoke-RestMethod ")
    source = source[:start] + "throw 'offline'" + source[source.index("\n", start):]
    if "Invoke-WebRequest" in source or "Invoke-RestMethod" in source:
        raise ValueError("Unmocked download")
    return source


def apply(script, root, package, sha, error=None):
    result = subprocess.run(
        ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
         "-File", script, "-Action", "Apply", "-Root", root, "-Sha", sha],
        env=dict(os.environ, CW_TEST_ZIP=str(package)), capture_output=True, timeout=90)
    if result.returncode != int(error is not None) or (error and error.encode() not in result.stderr):
        raise AssertionError(f"{root} expected {error!r}, got {result}")


def check_panel(root, sha):
    script = Path(__file__).resolve().with_name("check-updated-panel.cjs")
    subprocess.run(["node", script, sha], cwd=root, check=True, timeout=15)


def exercise(work, package, sha, candidate, case, sample):
    commit, blob, missing = case
    script = work / "apply.ps1"
    source = offline_script(sample, blob)
    script.write_bytes(source.encode())
    empty = work / "empty"
    empty.mkdir()
    apply(script, empty, package, sha)
    compare(snapshot(empty), candidate)
    check_panel(empty, sha)

    installed = work / "installed"
    old = seed(installed, sample)
    expected = old | candidate
    broken = work / "broken.zip"
    with zipfile.ZipFile(package) as z, zipfile.ZipFile(broken, "w") as bad:
        for entry in z.infolist():
            if entry.filename != "release/" + missing:
                bad.writestr(entry, z.read(entry))
    # A matching destination file must not mask a missing archive entry.
    error = "下载的新版不完整" if missing == "outputs/Setup.ps1" else missing
    apply(script, installed, broken, sha, error)
    compare(snapshot(installed), old)
    wrong_sha = ("1" if sha[0] == "0" else "0") + sha[1:]
    apply(script, installed, package, wrong_sha, "下载的版本与预期不符")
    compare(snapshot(installed), old)
    apply(script, installed, package, sha)
    compare(snapshot(installed), expected)
    check_panel(installed, sha)

    retry = work / "retry"
    seed(retry, sample)
    copy = "Copy-Item -LiteralPath $file.FullName -Destination $target -Force"
    if source.count(copy) != 1:
        raise ValueError("Missing copy injection point")
    script.write_bytes(source.replace(copy, copy + "\n        if ((++$copied) -eq 10) { throw 'test-interruption' }").encode())
    apply(script, retry, package, sha, "test-interruption")
    partial = snapshot(retry)
    compare({n: partial.get(n) for n in [*PRIVATE, VERSION]}, PRIVATE | {VERSION: old[VERSION]})
    changed = {n for n in partial if partial[n] != old.get(n)}
    if not changed or len(changed) > 10 or not old.keys() <= partial.keys():
        raise AssertionError(f"Unexpected interruption state: {sorted(changed)}")
    compare({n: partial[n] for n in changed}, {n: candidate[n] for n in changed})
    if partial == expected:
        raise AssertionError("Expected a partially updated installation")
    script.write_bytes(source.encode())
    apply(script, retry, package, sha)
    compare(snapshot(retry), expected)
    check_panel(retry, sha)
    print(f"{commit[:7]} OK: empty, missing {missing}, wrong SHA, upgrade, partial copy and retry", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--revision", default="HEAD")
    parser.add_argument("--regenerate", action="store_true")
    parser.add_argument("--verify-history", action="store_true")
    args = parser.parse_args()
    if args.regenerate:
        raw = json.dumps(historical_data(), ensure_ascii=False, separators=(",", ":")).encode()
        encoded = base64.b64encode(zlib.compress(raw, 9)).decode()
        FIXTURE.write_bytes(("\n".join(textwrap.wrap(encoded, 96)) + "\n").encode())
        return
    samples = json.loads(zlib.decompress(base64.b64decode(FIXTURE.read_bytes())))
    if args.verify_history:
        if samples != historical_data():
            raise ValueError("Fixture differs from Git history")
        print("All five snapshots match Git history.")
        return
    sha = git("rev-parse", "--verify", "--end-of-options", args.revision + "^{commit}").decode().strip()
    with tempfile.TemporaryDirectory(prefix="cw update ") as temp:
        root = Path(temp).resolve()
        package = root / "candidate.zip"
        package.write_bytes(archive(sha))
        with zipfile.ZipFile(package) as z:
            candidate = {n.removeprefix("release/"): z.read(n) for n in z.namelist() if not n.endswith("/")}
        if any(n.startswith(("work/tests/", ".github/", "runtime/proxy/")) or n in PRIVATE for n in candidate):
            raise ValueError("Development files or private paths in release")
        if candidate[VERSION].split() != [sha.encode(), git("show", "-s", "--format=%cs", sha).strip()]:
            raise ValueError("Invalid exported version")
        if b"\r\n" not in candidate["Claude-WSL.cmd"] or not candidate[UPDATER]:
            raise ValueError("Missing Windows entry point or wrong line endings")
        for _, _, name in CASES:
            if not candidate[name]:
                raise ValueError(name)
        print(f"Candidate {sha}, {len(candidate)} files", flush=True)
        for case in CASES:
            work = root / case[0][:7]
            work.mkdir()
            exercise(work, package, sha, candidate, case, samples[case[0]])


if __name__ == "__main__":
    main()
