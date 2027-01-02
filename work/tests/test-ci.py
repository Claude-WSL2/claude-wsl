"""Regression tests for the PR plan and required status check."""
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import textwrap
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

    def test_module_archive(self):
        # check-attr on files alone misses empty directory entries in a ZIP.
        attrs = Path(__file__).resolve().parents[2] / ".gitattributes"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".gitattributes").write_bytes(attrs.read_bytes())
            roots = ["modules/example", "modules/apps/tests", "modules/access/tests", "shared/example"]
            keep = ["linux/run", "vendor/README.md", "vendor/LICENSE", "src/tests/run.py", "tests.cjs"]
            for module in roots:
                for name in keep + ["README.md", "tests/unit/check.py"]:
                    file = root / module / name
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_bytes(b"fixture\n")

            def git(*args):
                return subprocess.check_output(["git", *args], cwd=root)

            git("init", "-q")
            git("add", "-f", ".")
            tree = git("write-tree").decode().strip()
            with zipfile.ZipFile(io.BytesIO(git("archive", "--format=zip", tree))) as package:
                for module in roots:
                    self.assertNotIn(module + "/README.md", package.namelist())
                    self.assertFalse(any(n.startswith(module + "/tests/") for n in package.namelist()), module)
                    for name in keep:
                        self.assertIn(module + "/" + name, package.namelist())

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
        for path in ("outputs/Setup.ps1", "outputs/Update-Project.ps1", "modules/egress/linux/network.nft",
                     "modules/forward/linux/claude-port-bridge", "modules/egress/linux/claude-egress-guard", "modules/workspace/linux/workspace-manager", "runtime/subscription.cjs",
                     "modules/subscriptions/windows/clash-groups.cjs", "work/rebuild/guest/files.json",
                     ".github/workflows/test.yml", "work/tests/select-tests.py", "work/tests/Test-Windows.ps1"):
            self.assertEqual(select(["README.md", path]), full, path)
        self.assertEqual(select([]), full)
        self.assertEqual(len(full["wsl"]), 8)

    def test_modules(self):
        panel = dict(light, windows=True, wsl=["new"])
        launch = dict(full, wsl=["new", "uninstall", "maintain"])
        note = "modules/announcements/panel/view.js"
        self.assertEqual(select([note, "panel/updates.json"]), panel)
        self.assertEqual(select([note, "work/tests/setup-resume.sh"]), dict(panel, resume=True))
        for path in ("modules/launch/panel/launch.cjs", "modules/launch/linux/claude_launch.py",
                     "modules/launch/windows/Launch.ps1", "modules/launch/outputs/Start-Claude-WSL.ps1"):
            self.assertEqual(select([path]), launch, path)
            self.assertEqual(select([path, note, "panel/server.cjs"]), launch)
        for path in ("modules/launch/public.cjs", "modules/announcements/api.cjs", "modules/new/view.js",
                     "modules/launch/unknown.py", "modules/other/README.md", "shared/README.md",
                     "shared/panel/view.js", "future/tool.py", "panel/manifest.json",
                     "work/rebuild/host/release-files.json", "outputs/program-files.list"):
            self.assertEqual(select([note, path]), full, path)
        for name in ("integration", "linux", "guest", "windows", "wsl", "resume"):
            needs = jobs(launch)
            needs[name]["result"] = "skipped"
            self.assertIn(name, check(needs, "pull_request")[1])

    def test_module_diff(self):
        def pr(raw, labels=(), message="move"):
            event = {"pull_request": {"head": {"sha": "a"*40}, "base": {"sha": "b"*40},
                                      "labels": [{"name": label} for label in labels]}}
            def git(*args):
                return message if args[0] == "log" else raw
            return plan(event, git)

        add = ":000000 100644 000 abc A\0"
        delete = ":100644 000000 abc 000 D\0"
        note = "modules/announcements/updates.cjs\0"
        launch = "modules/launch/Launch.ps1\0"
        panel = select(["panel/server.cjs"])
        for header in (add, delete, ":100644 100644 abc def M\0"):
            self.assertEqual(pr(header + note), (panel, "panel", "paths"))
        self.assertEqual(pr(delete + "outputs/Launch.ps1\0" + add + launch),
                         (select([launch[:-1]]), "wsl", "paths"))
        for path, risk in (("modules/network/check.py", "network"), ("shared/proxy.cjs", "network"),
                           ("modules/launch/linux/claude-egress-guard", "network"),
                           ("modules/install/setup.ps1", "install"), ("modules/program-update/panel/update.cjs", "install"), ("shared/files.json", "install"),
                           ("modules/launch/manifest.json", "install"), ("panel/config.cjs", "network"),
                           ("work/rebuild/host/release-files.json", "install"), ("modules/subscriptions/linux/read-subscription.py", "network"), ("shared/api.js", "wsl")):
            old = delete + path + "\0"
            self.assertEqual(pr(old + add + note), (full, risk, "paths"), path)
            self.assertEqual(pr(delete + note + add + path + "\0"), (full, risk, "paths"), path)
        for header in (":100644 100644 abc def X", ":100644 120000 abc def T", ":000000 120000 000 abc A"):
            self.assertEqual(pr(header + "\0" + note)[0], full)
        for label in ("ci:full", "risk:network", "risk:install"):
            self.assertEqual(pr(add + note, [label]), (full, "panel", "label"))
        self.assertEqual(pr(add + note, message="move\n[full]"), (full, "panel", "[full]"))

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
        for path in ("outputs/Setup.ps1", "panel/server.cjs", ".github/workflows/test.yml", "other.md",
                     "modules/announcements/view.js", "modules/launch/Launch.ps1", "shared/README.md"):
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

    def test_queue_workflow(self):
        """Run the real script from auto-merge.yml against a fake gh."""
        text = (Path(__file__).parents[2] / ".github/workflows/auto-merge.yml").read_text(encoding="utf-8")
        head, script = text.split("        run: |\n")
        script = textwrap.dedent(script)
        # Only a finished test run may start it, with the token kept away from PR branches.
        self.assertIn("  workflow_run:\n    workflows: [test]\n    types: [completed]\n\npermissions: {}\n", head)
        self.assertNotIn("pull_request:", head)
        self.assertNotIn("pull_request_target", head)
        self.assertIn("name: auto-merge\n      deployment: false", head)
        self.assertNotIn("github.token", text)
        self.assertNotIn("uses:", text)
        self.assertNotIn("${{", script)

        good = {"number": 7, "state": "open", "draft": False, "auto_merge": None,
                "user": {"id": 343798282, "login": "magicfrank608-debug"},
                "base": {"ref": "main", "repo": {"id": 1}}, "head": {"sha": "abc", "repo": {"id": 1}}}

        def queued(*prs, permission="admin", token="secret"):
            with tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                (root / "commits").write_text(json.dumps([{"number": pr["number"]} for pr in prs]))
                (root / "permission").write_text(json.dumps({"permission": permission}))
                for pr in prs:
                    (root / str(pr["number"])).write_text(json.dumps(pr))
                gh = root / "gh"
                gh.write_text(textwrap.dedent("""\
                    #!/usr/bin/env bash
                    set -eu
                    cd "$(dirname "$0")"
                    if [[ "$1 $2" == "pr merge" ]]; then echo "$*" >> merged; exit; fi
                    [[ "$1" == api ]]
                    case "$2" in
                      repos/o/r/commits/abc/pulls) file=commits ;;
                      repos/o/r/pulls/*) file=${2##*/} ;;
                      repos/o/r/collaborators/*/permission) file=permission ;;
                      *) exit 9 ;;
                    esac
                    if [[ "${3:-}" == --jq ]]; then jq -r "$4" "$file"; else cat "$file"; fi
                    """))
                gh.chmod(0o755)
                run = subprocess.run(["bash", "-c", script], capture_output=True, text=True, env={
                    "PATH": f"{root}{os.pathsep}{os.environ['PATH']}", "GH_TOKEN": token,
                    "GITHUB_REPOSITORY": "o/r", "HEAD_SHA": "abc"})
                merged = root / "merged"
                return run.returncode, merged.read_text().splitlines() if merged.exists() else []

        def call(number):
            return f"pr merge {number} --repo o/r --auto --squash --match-head-commit abc"

        self.assertEqual(queued(good), (0, [call(7)]))
        self.assertEqual(queued(), (0, []))
        # Two PRs can contain the same commit. Only the one whose head was tested enters.
        other = {**good, "number": 8, "head": {"sha": "def", "repo": {"id": 1}}}
        self.assertEqual(queued(other, good), (0, [call(7)]))
        for change in ({"state": "closed"}, {"draft": True}, {"auto_merge": {"merge_method": "squash"}},
                       {"user": {"id": 5, "login": "someone"}}, {"base": {"ref": "dev", "repo": {"id": 1}}},
                       {"head": {"sha": "abc", "repo": {"id": 2}}}, {"head": {"sha": "abc", "repo": None}}):
            self.assertEqual(queued({**good, **change}), (0, []), change)
        self.assertEqual(queued(good, permission="write"), (0, []))
        # A missing token must be visible, never a silent fallback that leaves PRs waiting.
        self.assertEqual(queued(good, token=""), (1, []))


if __name__ == "__main__":
    unittest.main()
