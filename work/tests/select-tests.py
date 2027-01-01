"""Choose the tests for a change: select-tests.py full | select-tests.py FILE...
Prints lines for GITHUB_OUTPUT. The quick tests of the linux job always run."""
import json, os, re, subprocess, sys

ALL = ["new", "update", "replace", "components", "maintain", "reinstall", "uninstall", "resume"]
NOTE = r"panel/updates/[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}-[a-z0-9]+(?:-[a-z0-9]+)*\.json"
# Text and the page of the panel, which the linux job covers.
LIGHT = r"\.md$|LICENSE$|^\.gitignore$|^panel/(index\.html|updates\.json)$|^" + NOTE + r"\Z"
NETWORK = r"^modules/forward/|^runtime/|^panel/config\.cjs$|^outputs/(Download|Forward-Port|.*Isolated-SSH)|^work/linux/.*(proxy|network|egress|nft)"
INSTALL = r"^outputs/(Setup|Update-Project|program-files)|^work/rebuild/guest/|^work/linux/(bootstrap|install-|update-)"
NETWORK += (r"|(?i:^(modules|shared|work/rebuild)/.*"
            r"(network|proxy|egress|nft|isolated-ssh|forward-port|download|subscriptions?|workspace/|runtime/|panel/config\.cjs))")
INSTALL += (r"|(?i:^(modules|shared|work/rebuild)/.*(install|setup|bootstrap|deploy|update-project|guest/)"
            r"|^modules/(program-update|update|updater)/|(^|/)(manifests?/|manifest[.-]|program-files[.-]|release-files[.-]"
            r"|(base-lock|files|components|modules?)\.(json|list|ya?ml|toml)\Z))")
# Only narrow known moves. Public interfaces and unclassified files keep all callers.
ANNOUNCEMENTS = r"^modules/announcements/(?:panel/)?(?:announcements|updates|view|unread|sort|receipt)\.(?:cjs|js|css|html)\Z"
LAUNCH = (r"^modules/launch/((panel/)?launch\.cjs"
          r"|((windows|outputs)/)?(Launch|Wslg-Pointer|Start-Claude-WSL|Start-WSL-Maintenance)\.ps1"
          r"|((work/)?linux/)?claude_(trial_)?launch\.py)\Z")
CORE = r"^\.github/|^work/tests/(select-tests\.py|test-ci\.py|Test-Windows\.ps1|panel-live\.cjs)$"
GUEST = r"^work/linux/|^work/rebuild/guest/|^work/tests/(guest-e2e\.sh|fake-proxy\.py|xfce-input\.sh|test-xfce-.*\.py)$"
RESUME = r"^outputs/Setup\.ps1$|^work/linux/bootstrap\.sh$|^work/rebuild/guest/|^work/tests/(setup-resume\.sh|fake-wsl\.sh|Run-Setup\.ps1)$"
# Not part of the installed product, or covered by the linux and windows jobs.
NO_WSL = r"^outputs/(Diagnose|Update-Project|Window)\.(ps1|cs)$|^panel/(webview2/|logo\.)|^work/rebuild/(?!guest/)|^work/tests/(?!Test-Windows\.ps1$|panel-live\.cjs$)"


def requires_full(path):
    if path == "full" or path.startswith("shared/") or any(re.search(p, path) for p in (CORE, INSTALL, NETWORK)):
        return True
    if path.startswith("modules/"):
        return not (re.match(ANNOUNCEMENTS, path) or re.match(LAUNCH, path))
    return not (path.startswith(("outputs/", "panel/", "work/linux/", "work/rebuild/", "work/tests/"))
                or path in {"Claude-WSL.cmd", "version.txt"} or ("/" not in path and re.search(LIGHT, path)))


def select(files):
    if not files or any(map(requires_full, files)):
        return {"guest": True, "resume": True, "windows": True, "wsl": ALL}
    heavy = [f for f in files if not re.search(LIGHT, f)]
    match = lambda pattern: any(re.search(pattern, f) for f in heavy)
    cases = ["new"] if any(not re.search(NO_WSL, f) for f in heavy) else []
    # Launch preferences cross the panel, Windows entry points and Linux guest.
    launch = match(LAUNCH)
    if launch or match(r"^outputs/Start-Claude-WSL\.ps1$"):
        cases.append("uninstall")
    if launch or match(r"^outputs/Start-WSL-Maintenance\.ps1$"):
        cases.append("maintain")
    return {"guest": launch or match(GUEST), "resume": launch or match(RESUME), "windows": bool(heavy), "wsl": cases}


# Narrower than LIGHT: only the announcement can be a new regular file.
QUICK = {"README.md", "LICENSE", "panel/index.html"}
FORCE = {"ci:full", "risk:network", "risk:install", "risk:wsl", "risk:windows"}


def changes(git, diff):
    git("diff", "--check", diff)
    raw = git("diff", "--raw", "-z", "--no-renames", diff)
    if not raw:
        return [], False
    parts = raw.split("\0")
    if parts.pop() or len(parts) % 2:
        raise ValueError("Invalid git diff")
    paths = parts[1::2]
    # --no-renames reports both sides as D + A. Never narrow type changes or special files.
    regular = r"100(644|755)"
    hashes = r"[0-9a-f]+ [0-9a-f]+"
    modes = rf":(000000 {regular} {hashes} A|{regular} 000000 {hashes} D|{regular} {regular} {hashes} M)"
    if any(not re.fullmatch(modes, header) for header in parts[::2]):
        return paths + ["full"], False
    simple = all(
        (name in QUICK and header.startswith(":100644 100644 ") and header.endswith(" M")) or
        (re.fullmatch(NOTE, name) and header.startswith(":000000 100644 ") and header.endswith(" A"))
        for header, name in zip(parts[::2], paths))
    return paths, simple


def queue_entries():
    # Read the actual queue instead of guessing PR numbers from squash titles.
    query = """query($owner:String!, $name:String!) {
      repository(owner:$owner, name:$name) {
        mergeQueue(branch:"main") { entries(first:10) { nodes {
          headCommit { oid }
          pullRequest {
            headRefOid
            labels(first:100) { pageInfo { hasNextPage } nodes { name } }
            commits(last:1) { nodes { commit { oid message } } }
          }
        } } }
      }
    }"""
    owner, name = os.environ["GITHUB_REPOSITORY"].split("/")
    data = json.loads(subprocess.check_output(
        ["gh", "api", "graphql", "-f", "query=" + query, "-f", "owner=" + owner, "-f", "name=" + name],
        timeout=12))
    return {node["headCommit"]["oid"]: node["pullRequest"]
            for node in data["data"]["repository"]["mergeQueue"]["entries"]["nodes"]
            if node["headCommit"]}


def quick_queue_paths(group, git, entries):
    base, head = group["base_sha"], group["head_sha"]
    if group["base_ref"] != "refs/heads/main" or not all(re.fullmatch("[0-9a-f]{40}", s) for s in (base, head)):
        return []
    if git("rev-parse", "HEAD").strip() != head or git("merge-base", base, head).strip() != base:
        return []
    # Include earlier queued PRs even if the event base is the preceding candidate.
    start = git("merge-base", "origin/main", base).strip()
    commits = git("rev-list", "--parents", "--reverse", start + ".." + head).splitlines()
    if not commits or len(commits) > 10:
        return []
    parent = start
    revisions = []
    touched = set()
    for line in commits:
        sha, *parents = line.split()
        paths, simple = changes(git, parent + ".." + sha)
        if parents != [parent] or not simple:
            return []
        touched.update(paths)
        revisions.append(sha)
        parent = sha
    if parent != head:
        return []
    prs = entries()
    for sha in revisions:
        pr = prs[sha]
        labels = pr["labels"]
        if labels["pageInfo"]["hasNextPage"] or FORCE & {x["name"] for x in labels["nodes"]}:
            return []
        node, = pr["commits"]["nodes"]
        commit = node["commit"]
        if commit["oid"] != pr["headRefOid"] or "[full]" in commit["message"]:
            return []
    return sorted(touched)


def plan(event, git, entries=queue_entries):
    if "merge_group" in event:
        try:
            paths = quick_queue_paths(event["merge_group"], git, entries)
            if paths:
                return select(paths), "low", "queue-quick"
        except (KeyError, TypeError, ValueError, OSError, subprocess.SubprocessError) as exc:
            print("Queue metadata unavailable, running full suite:", type(exc).__name__, file=sys.stderr)
        return select(["full"]), "full", "queue-full"
    if "pull_request" not in event:
        return select(["full"]), "full", "event"
    pr = event["pull_request"]
    base, head = pr["base"]["sha"], pr["head"]["sha"]
    if not all(re.fullmatch("[a-f0-9]{40}", sha) for sha in (base, head)):
        raise ValueError("Invalid PR revision")
    files, quick = changes(git, base + "..." + head)
    tests = select(files)
    risk = "low"
    if any(f.startswith("panel/") or re.match(ANNOUNCEMENTS, f) for f in files):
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
    elif ("risk:wsl" in labels and not tests["wsl"]) or ("risk:windows" in labels and not tests["windows"]):
        reason = "label"
    if reason != "paths":
        tests = select(["full"])
    elif quick:
        reason = "pr-quick"
    return tests, risk, reason


def check(needs, event):
    outputs = needs["select"]["outputs"]
    quick = (event, outputs["reason"]) in {("pull_request", "pr-quick"), ("merge_group", "queue-quick")}
    full = event != "pull_request" and not quick
    required = {"select", "linux"}
    if not quick:
        required.add("integration")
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
    if quick and required != {"select", "linux"}:
        raise ValueError("Inconsistent quick plan")
    expected = {"select", "linux", "integration", "windows", "guest", "resume", "wsl"}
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
        report, failed = check(json.loads(os.environ["NEEDS"]), os.environ["GITHUB_EVENT_NAME"])
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            print(report, file=summary)
        print(report)
        if failed:
            sys.exit("Unexpected results for " + ", ".join(failed))
    elif sys.argv[1:] == ["--ci"]:
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as f:
            event = json.load(f) if os.environ["GITHUB_EVENT_NAME"] in ("pull_request", "merge_group") else {}
        tests, risk, reason = plan(event, git)
        print("risk=" + risk)
        print("reason=" + reason)
    else:
        tests = select(sys.argv[1:])
    if sys.argv[1:] != ["--gate"]:
        for name, value in tests.items():
            print(f"{name}={json.dumps(value)}")
