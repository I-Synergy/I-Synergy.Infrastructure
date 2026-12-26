#!/usr/bin/env python3
"""
Keeps one GitHub release per version, with the tag v<version> on the commit that was built.

  github-release.py --stage test --version 2026.11225.11412 --commit <sha> --targets <text> [--results <json>]
  github-release.py --stage live ...

Stage "test" makes a pre-release, and "live" turns that same one into the full release. The notes name the targets that the
version reached and list the merged pull requests: for a pre-release since the version before it, for a full release since
the previous full release. Running it again only adds what is new.

--targets holds one line for each target, "<job>: <name in the release>". --results holds the "needs" of the calling workflow
as JSON; only targets whose job succeeded count. Without a target that succeeded there is no release.

Needs GH_TOKEN with contents: write; GitHub Actions sets the other variables.
"""

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request

LABELS = {"test": "**On the test track:** ", "live": "**Released to:** "}


def api(path: str, method: str = "GET", body: dict | None = None, missing_ok: bool = False):
    request = urllib.request.Request(
        f"{os.environ['GITHUB_API_URL']}/repos/{os.environ['GITHUB_REPOSITORY']}/{path}", method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}", "Accept": "application/vnd.github+json"})
    try:
        with urllib.request.urlopen(request) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        if missing_ok and error.code == 404:
            return None
        sys.exit(f"::error::{method} {path}: HTTP {error.code} {error.read().decode(errors='replace')}")


def reached(targets: str, results: str) -> list[str]:
    """The names of the targets whose job succeeded, in the order of the list."""
    needs = json.loads(results)
    names = []
    for line in filter(None, map(str.strip, targets.splitlines())):
        job, separator, name = line.partition(":")
        if not separator or not name.strip():
            sys.exit(f"::error::This target is not '<job>: <name>': {line}")
        if job.strip() not in needs:
            sys.exit(f"::error::The target '{line}' names a job that is not in 'needs' of the calling job.")
        if needs[job.strip()]["result"] == "success":
            names.append(name.strip())
    return names


def listed(body: str, stage: str) -> list[str]:
    """The targets that the release already names for this stage."""
    label = LABELS[stage]
    line = next((line for line in body.splitlines() if line.startswith(label)), "")
    return [name for name in line.removeprefix(label).rstrip(".").split(", ") if name]


def numbers(tag: str) -> tuple[int, ...]:
    """What a version tag sorts by; empty for another tag."""
    return tuple(map(int, tag[1:].split("."))) if re.fullmatch(r"v\d+(\.\d+)+", tag) else ()


def previous_tag(tag: str, full: bool) -> str | None:
    earlier = [release["tag_name"] for release in api("releases?per_page=100")
               if () < numbers(release["tag_name"]) < numbers(tag)
               and not release["draft"] and not (full and release["prerelease"])]
    return max(earlier, key=numbers, default=None)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--stage", required=True, choices=list(LABELS))
    parser.add_argument("--version", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--targets", required=True)
    parser.add_argument("--results", required=True)
    args = parser.parse_args()

    tag = f"v{args.version}"
    if not numbers(tag):
        sys.exit(f"::error::'{args.version}' is not a version such as 2026.11225.11412.")
    new = reached(args.targets, args.results)
    if not new:
        print("Nothing was published, so there is no release.")
        return

    current = api(f"releases/tags/{tag}", missing_ok=True)
    names = {stage: listed(current["body"] or "" if current else "", stage) for stage in LABELS}
    names[args.stage] += [name for name in new if name not in names[args.stage]]
    full = bool(names["live"])

    if api(f"git/ref/tags/{tag}", missing_ok=True) is None:
        api("git/refs", "POST", {"ref": f"refs/tags/{tag}", "sha": args.commit})

    request = {"tag_name": tag}
    previous = previous_tag(tag, full)
    if previous:
        request["previous_tag_name"] = previous
    notes = api("releases/generate-notes", "POST", request)["body"]

    lines = [f"{LABELS[stage]}{', '.join(names[stage])}." for stage in LABELS if names[stage]]
    content = {"tag_name": tag, "name": args.version, "body": "\n\n".join([*lines, notes]),
               "prerelease": not full, "make_latest": "true" if full else "false"}
    if current:
        release = api(f"releases/{int(current['id'])}", "PATCH", content)
    else:
        release = api("releases", "POST", content)
    print(f"{'Release' if full else 'Pre-release'} {args.version}: {release['html_url']}")


if __name__ == "__main__":
    main()
