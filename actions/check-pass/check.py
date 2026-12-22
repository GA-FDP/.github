"""Decide whether this run may skip tests its git tree already passed.

Never fails: any doubt means a full run.
"""
import json
import os
import subprocess
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone


def may_skip(event, ref):
    return event == "push" and (
        ref == "refs/heads/main" or ref.startswith("refs/tags/staging-")
    )


def find_pass(payload, name, now, max_age):
    """Return the newest usable marker, or None."""
    usable = []
    for artifact in payload["artifacts"]:
        run = artifact["workflow_run"]
        created = datetime.fromisoformat(artifact["created_at"].replace("Z", "+00:00"))
        if (
            artifact["name"] == name
            and not artifact["expired"]
            and now - created < max_age
            # A fork can upload any name, and its live tests skip themselves.
            and run["repository_id"] is not None
            and run["head_repository_id"] == run["repository_id"]
        ):
            usable.append((created, run["id"]))
    return max(usable, default=None)


def fetch(name):
    url = "{}/repos/{}/actions/artifacts?{}".format(
        os.environ["GITHUB_API_URL"],
        os.environ["GITHUB_REPOSITORY"],
        urllib.parse.urlencode({"name": name, "per_page": 100}),
    )
    request = urllib.request.Request(
        url,
        headers={
            "Authorization": "Bearer " + os.environ["GH_TOKEN"],
            "Accept": "application/vnd.github+json",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def decide():
    event, ref = os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"]
    if not may_skip(event, ref):
        return True, f"{event} on {ref} always runs everything"
    tree = subprocess.check_output(
        ["git", "rev-parse", "HEAD^{tree}"], text=True
    ).strip()
    max_age = timedelta(hours=float(os.environ["MAX_AGE_HOURS"]))
    found = find_pass(
        fetch(f"tested-tree-{tree}"),
        f"tested-tree-{tree}",
        datetime.now(timezone.utc),
        max_age,
    )
    if found is None:
        return True, f"no recent pass for tree {tree}"
    created, run_id = found
    url = "{}/{}/actions/runs/{}".format(
        os.environ["GITHUB_SERVER_URL"], os.environ["GITHUB_REPOSITORY"], run_id
    )
    return False, f"tree {tree} passed at {created:%Y-%m-%d %H:%M} UTC in {url}"


def main():
    try:
        full, reason = decide()
    except Exception as error:
        full, reason = True, f"lookup failed: {type(error).__name__}: {error}"
        print(f"::warning::check-pass: {reason}")
    verdict = "Full run" if full else "Skipping repeat tests"
    print(f"{verdict}: {reason}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        out.write(f"full={'true' if full else 'false'}\n")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        out.write(f"**{verdict}**: {reason}\n")


if __name__ == "__main__":
    main()
