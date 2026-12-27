"""Choose the tests for a change: select-tests.py full | select-tests.py FILE...
Prints lines for GITHUB_OUTPUT. The quick tests of the linux job always run."""
import json, os, re, subprocess, sys

ALL = ["new", "update", "replace", "components", "maintain", "reinstall", "uninstall", "resume"]
# Text and the page of the panel, which the linux job covers.
LIGHT = r"\.md$|LICENSE$|^\.gitignore$|^panel/(index\.html|updates\.json)$"
NETWORK = r"^runtime/|^panel/config\.cjs$|^outputs/(Download|Forward-Port|.*Isolated-SSH)|^work/linux/.*(proxy|network|egress|nft)"
INSTALL = r"^outputs/(Setup|Update-Project|program-files)|^work/rebuild/guest/|^work/linux/(bootstrap|install-|update-)"
CORE = r"^\.github/|^work/tests/(select-tests\.py|test-ci\.py|Test-Windows\.ps1|panel-live\.cjs)$"
GUEST = r"^work/linux/|^work/rebuild/guest/|^work/tests/(guest-e2e\.sh|fake-proxy\.py|vnc-auth\.py|xfce-input\.sh|test-xfce-.*\.py)$"
RESUME = r"^outputs/Setup\.ps1$|^work/linux/bootstrap\.sh$|^work/rebuild/guest/|^work/tests/(setup-resume\.sh|fake-wsl\.sh|Run-Setup\.ps1)$"
# Not part of the installed product, or covered by the linux and windows jobs.
NO_WSL = r"^outputs/(Diagnose|Update-Project|Window)\.(ps1|cs)$|^panel/(webview2/|logo\.)|^work/rebuild/(?!guest/)|^work/tests/(?!Test-Windows\.ps1$|panel-live\.cjs$)"


def select(files):
    if not files or "full" in files or any(re.search(pattern, f) for f in files for pattern in (CORE, INSTALL, NETWORK)):
        return {"guest": True, "resume": True, "windows": True, "wsl": ALL}
    heavy = [f for f in files if not re.search(LIGHT, f)]
    match = lambda pattern: any(re.search(pattern, f) for f in heavy)
    cases = ["new"] if any(not re.search(NO_WSL, f) for f in heavy) else []
    if match(r"^outputs/Start-Claude-WSL\.ps1$"):
        cases.append("uninstall")
    if match(r"^outputs/Start-WSL-Maintenance\.ps1$"):
        cases.append("maintain")
    return {"guest": match(GUEST), "resume": match(RESUME), "windows": bool(heavy), "wsl": cases}


def plan(event, git):
    if "pull_request" not in event:
        return select(["full"]), "full", "event"
    pr = event["pull_request"]
    base, head = pr["base"]["sha"], pr["head"]["sha"]
    if not all(re.fullmatch("[a-f0-9]{40}", sha) for sha in (base, head)):
        raise ValueError("Invalid PR revision")
    diff = base + "..." + head
    git("diff", "--check", diff)
    files = git("diff", "--name-only", "--no-renames", "-z", diff).split("\0")
    files = [f for f in files if f]
    tests = select(files)
    risk = "low"
    if any(f.startswith("panel/") for f in files):
        risk = "panel"
    elif tests["windows"]:
        risk = "windows"
    if tests["guest"] or any(f.startswith("work/linux/") for f in files):
        risk = "wsl"
    if any(re.search(INSTALL, f) for f in files):
        risk = "install"
    if any(re.search(NETWORK, f) for f in files):
        risk = "network"
    labels = {item["name"] for item in pr.get("labels", [])}
    reason = "paths"
    if "[full]" in git("log", "-1", "--format=%B", head):
        reason = "[full]"
    elif labels & {"ci:full", "risk:network", "risk:install"}:
        reason = "label"
    elif "risk:wsl" in labels and not tests["wsl"]:
        reason = "label"
    if reason != "paths":
        tests = select(["full"])
    return tests, risk, reason


def check(needs, full):
    outputs = needs["select"]["outputs"]
    required = {"select", "linux"}
    for name in ("windows", "guest", "resume"):
        value = json.loads(outputs[name])
        if type(value) is not bool or (full and not value):
            raise ValueError(name)
        if value:
            required.add(name)
    cases = json.loads(outputs["wsl"])
    if not isinstance(cases, list) or any(c not in ALL for c in cases) or (full and cases != ALL):
        raise ValueError("Invalid WSL plan")
    if cases:
        required.add("wsl")
    expected = {"select", "linux", "windows", "guest", "resume", "wsl"}
    if set(needs) != expected:
        raise ValueError("Unexpected job set")
    report = ["### CI · " + outputs["reason"], "WSL · " + (", ".join(cases) or "skipped")]
    failed = []
    for name in sorted(expected):
        result = needs[name]["result"]
        report.append(f"- {name} · {result}")
        if result != ("success" if name in required else "skipped"):
            failed.append(name)
    return "\n".join(report), failed


def git(*args):
    return subprocess.check_output(["git", *args]).decode("utf-8", "surrogateescape")


if __name__ == "__main__":
    if sys.argv[1:] == ["--gate"]:
        report, failed = check(json.loads(os.environ["NEEDS"]), os.environ["GITHUB_EVENT_NAME"] != "pull_request")
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            print(report, file=summary)
        print(report)
        if failed:
            sys.exit("Unexpected results for " + ", ".join(failed))
    elif sys.argv[1:] == ["--ci"]:
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as f:
            event = json.load(f) if os.environ["GITHUB_EVENT_NAME"] == "pull_request" else {}
        tests, risk, reason = plan(event, git)
        print("risk=" + risk)
        print("reason=" + reason)
    else:
        tests = select(sys.argv[1:])
    if sys.argv[1:] != ["--gate"]:
        for name, value in tests.items():
            print(f"{name}={json.dumps(value)}")
