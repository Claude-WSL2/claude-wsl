"""Summarize recent completed CI jobs, including failed attempts before a retry."""
from collections import defaultdict
from datetime import datetime, timedelta, timezone
import json
from math import ceil
import os
import subprocess


def api(path):
    command = ["gh", "api", "repos/" + os.environ["GITHUB_REPOSITORY"] + "/" + path]
    for attempt in range(2):
        try:
            return json.loads(subprocess.check_output(command, timeout=30))
        except (subprocess.TimeoutExpired, subprocess.CalledProcessError):
            if attempt:
                raise


def date(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


rows = defaultdict(list)
runs = api("actions/workflows/test.yml/runs?status=completed&per_page=20")["workflow_runs"]
for run in runs:
    for job in api(f"actions/runs/{run['id']}/jobs?filter=all&per_page=100")["jobs"]:
        if job["conclusion"] in ("success", "failure", "timed_out"):
            duration = (date(job["completed_at"]) - date(job["started_at"])).total_seconds()
            rows[job["name"]].append((duration, job["conclusion"] != "success"))
print("### Latest 20 completed runs (including retries)\n")
print("| Job | Attempts | p50 (s) | p95 (s) | Failure rate |")
print("|---|---:|---:|---:|---:|")
for name, attempts in sorted(rows.items()):
    count = len(attempts)
    times = sorted(t for t, failed in attempts)
    failures = sum(failed for t, failed in attempts)
    print(f"| {name} | {count} | {times[ceil(count*.50)-1]:.0f} | {times[ceil(count*.95)-1]:.0f} | {failures/count:.1%} |")
print("\n### Review before merging\n")
cutoff = datetime.now(timezone.utc) - timedelta(days=14)
for pr in api("pulls?state=open&base=main&per_page=100"):
    if date(pr["updated_at"]) < cutoff:
        print(f"- [#{pr['number']}]({pr['html_url']}) - check base and intent after 14 inactive days")
