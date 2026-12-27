"""Regression tests for the PR plan and required status check."""
import json
from pathlib import Path
import runpy
import subprocess
import unittest

ci = runpy.run_path(str(Path(__file__).with_name("select-tests.py")))
select, plan, check = (ci[name] for name in ("select", "plan", "check"))
full = select(["full"])
light = {"guest": False, "windows": False, "resume": False, "wsl": []}


def jobs(tests):
    needs = {name: {"result": "success" if enabled else "skipped"} for name, enabled in tests.items()}
    needs["linux"] = {"result": "success"}
    needs["select"] = {"result": "success", "outputs": {
        "reason": "paths", **{name: json.dumps(value) for name, value in tests.items()}}}
    return needs


class TestCI(unittest.TestCase):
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
                self.assertEqual(args[1:-1], ("--name-only", "--no-renames", "-z"))
            return "a\nb.md\0"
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

    def test_gate(self):
        self.assertFalse(check(jobs(light), False)[1])
        self.assertFalse(check(jobs(full), True)[1])
        with self.assertRaises(ValueError):
            check(jobs(light), True)
        for name in jobs(full):
            for status in ("failure", "cancelled", "skipped", "unknown"):
                needs = jobs(full)
                needs[name]["result"] = status
                self.assertIn(name, check(needs, False)[1])
        needs = jobs(light)
        del needs["windows"]
        with self.assertRaises(ValueError):
            check(needs, False)


if __name__ == "__main__":
    unittest.main()
