"""Regression tests for the PR plan and required status check."""
import io
import json
from pathlib import Path
import runpy
import subprocess
import unittest
import zipfile

ci = runpy.run_path(str(Path(__file__).with_name("select-tests.py")))
select, plan, check = (ci[name] for name in ("select", "plan", "check"))
full = select(["full"])
light = {"guest": False, "windows": False, "resume": False, "wsl": []}


def jobs(tests):
    needs = {name: {"result": "success" if enabled else "skipped"} for name, enabled in tests.items()}
    needs["integration"] = {"result": "success"}
    needs["linux"] = {"result": "success"}
    needs["select"] = {"result": "success", "outputs": {
        "reason": "paths", **{name: json.dumps(value) for name, value in tests.items()}}}
    return needs


class TestCI(unittest.TestCase):
    def test_release_archive(self):
        root = Path(__file__).resolve().parents[2]
        archive = subprocess.check_output(["git", "archive", "--format=zip", "HEAD"], cwd=root)
        with zipfile.ZipFile(io.BytesIO(archive)) as package:
            files = {item.filename for item in package.infolist() if not item.is_dir()}
            listed = set(package.read("outputs/program-files.list").decode().splitlines())
            self.assertFalse(any(name.startswith(("work/tests/", ".github/")) for name in files))
            self.assertEqual(files, listed | {name for name in files if name.startswith("panel/updates/")})

    def test_paths(self):
        self.assertEqual(select(["README.md", "panel/index.html"]), light)
        self.assertEqual(select(["README.md", "panel/updates.json"]), light)
        self.assertEqual(select(["panel/server.cjs", "panel/updates.json"]), select(["panel/server.cjs"]))
        self.assertEqual(select(["outputs/Window.cs"]), dict(light, windows=True))
        self.assertEqual(select(["panel/server.cjs"])["wsl"], ["new"])
        self.assertTrue(select(["work/linux/claude-files"])["guest"])
        self.assertTrue(select(["work/tests/setup-resume.sh"])["resume"])
        self.assertIn("maintain", select(["outputs/Start-WSL-Maintenance.ps1"])["wsl"])
        self.assertIn("uninstall", select(["outputs/Start-Claude-WSL.ps1"])["wsl"])

    def test_core(self):
        for path in ("outputs/Setup.ps1", "outputs/Update-Project.ps1", "work/linux/network.nft",
                     "work/linux/claude-egress-guard", "runtime/subscription.cjs", "work/rebuild/guest/files.json",
                     ".github/workflows/test.yml", "work/tests/select-tests.py", "work/tests/Test-Windows.ps1"):
            self.assertEqual(select(["README.md", path]), full, path)
        self.assertEqual(select([]), full)
        self.assertEqual(len(full["wsl"]), 8)

    def test_events(self):
        base, head = "a"*40, "b"*40
        pr = {"base": {"sha": base}, "head": {"sha": head}}
        event = {"pull_request": pr}
        def git(*args):
            if args[0] == "log":
                return message
            self.assertEqual(args[-1], base + "..." + head)
            if "--check" not in args:
                self.assertEqual(args[1:-1], ("--raw", "-z", "--no-renames"))
            return ":100644 100644 abc def M\0a\nb.md\0"
        message = "docs"
        self.assertEqual(plan(event, git), (light, "low", "paths"))
        self.assertEqual(plan({}, None)[0], full)
        message += "\n\n[full]"
        self.assertEqual(plan(event, git)[0], full)
        message = "docs"
        pr["labels"] = [{"name": "ci:full"}]
        self.assertEqual(plan(event, git)[0], full)
        def failed_diff(*args):
            raise subprocess.CalledProcessError(1, args)
        with self.assertRaises(subprocess.CalledProcessError):
            plan(event, failed_diff)

    def test_quick_paths(self):
        for path in ["panel/index.html", "README.md", "LICENSE"]:
            event = {"pull_request": {"head": {"sha": "a"*40}, "base": {"sha": "b"*40}}}
            def git(*args):
                return ":100644 100644 abc def M\0" + path + "\0" if "--raw" in args else ""
            self.assertEqual(plan(event, git)[2], "pr-quick")
            event["pull_request"]["labels"] = [{"name": "ci:full"}]
            self.assertEqual(plan(event, git)[0], full)
        for raw in ("", ":100644 000000 a b D\0README.md\0", ":100644 120000 a b T\0README.md\0",
                    ":000000 100644 a b A\0README.md\0", ":100644 100644 a b M\0work/linux/guide.md\0"):
            self.assertFalse(ci["changes"](lambda *args: raw, "a..b")[1])

    def test_independent_announcement(self):
        note = "panel/updates/2026-12-27-170335-notes.json"
        self.assertEqual(select([note, "README.md"]), light)
        self.assertEqual(select([note, "panel/server.cjs"]), select(["panel/server.cjs"]))
        def quick(header, name=note):
            raw = ":100644 100644 a b M\0README.md\0" + header + "\0" + name + "\0"
            return ci["changes"](lambda *args: raw, "a..b")[1]
        self.assertTrue(quick(":000000 100644 a b A"))
        self.assertFalse(quick(":100644 100644 a b M"))
        self.assertFalse(quick(":000000 120000 a b A"))
        self.assertFalse(quick(":000000 100644 a b A", "panel/updates/other.json"))

    def test_queue_prefix(self):
        main, first, head = "a"*40, "b"*40, "c"*40
        event = {"merge_group": {"base_ref": "refs/heads/main", "base_sha": first, "head_sha": head}}
        files = {main + ".." + first: "README.md", first + ".." + head: "panel/index.html"}
        def git(*args):
            if args[0] == "rev-parse":
                return head
            if args[0] == "merge-base":
                return main if args[1] == "origin/main" else first
            if args[0] == "rev-list":
                self.assertEqual(args[-1], main + ".." + head)
                return f"{first} {main}\n{head} {first}\n"
            return ":100644 100644 abc def M\0" + files[args[-1]] + "\0"
        def entry():
            return {"headRefOid": "revision", "labels": {"pageInfo": {"hasNextPage": False}, "nodes": []},
                    "commits": {"nodes": [{"commit": {"oid": "revision", "message": "ui"}}]}}
        prs = {first: entry(), head: entry()}
        self.assertEqual(plan(event, git, lambda: prs), (light, "low", "queue-quick"))
        for path in ("outputs/Setup.ps1", "panel/server.cjs", ".github/workflows/test.yml", "other.md"):
            files[main + ".." + first] = path
            self.assertEqual(plan(event, git, lambda: prs)[0], full)
        files[main + ".." + first] = "LICENSE"
        prs[first]["labels"]["nodes"] = [{"name": "ci:full"}]
        self.assertEqual(plan(event, git, lambda: prs)[0], full)
        prs[first] = entry()
        prs[head]["commits"]["nodes"][0]["commit"]["message"] = "ui\n[full]"
        self.assertEqual(plan(event, git, lambda: prs)[0], full)
        del prs[head]
        self.assertEqual(plan(event, git, lambda: prs)[0], full)
        event["merge_group"]["head_sha"] = main
        self.assertEqual(plan(event, git, lambda: prs)[0], full)

    def test_quick_gate(self):
        needs = jobs(light)
        needs["integration"]["result"] = "skipped"
        for event, reason in [("pull_request", "pr-quick"), ("merge_group", "queue-quick")]:
            needs["select"]["outputs"]["reason"] = reason
            self.assertFalse(check(needs, event)[1])
            for wrong in ("push", "schedule", "workflow_dispatch"):
                with self.assertRaises(ValueError):
                    check(needs, wrong)
        needs["linux"]["result"] = "skipped"
        self.assertIn("linux", check(needs, "merge_group")[1])
        needs["select"]["outputs"]["reason"] = "pr-quick"
        with self.assertRaises(ValueError):
            check(needs, "merge_group")

    def test_gate(self):
        self.assertFalse(check(jobs(light), "pull_request")[1])
        self.assertFalse(check(jobs(full), "merge_group")[1])
        with self.assertRaises(ValueError):
            check(jobs(light), "merge_group")
        for name in jobs(full):
            for status in ("failure", "cancelled", "skipped", "unknown"):
                needs = jobs(full)
                needs[name]["result"] = status
                self.assertIn(name, check(needs, "pull_request")[1])
        needs = jobs(light)
        del needs["windows"]
        with self.assertRaises(ValueError):
            check(needs, "pull_request")


if __name__ == "__main__":
    unittest.main()
