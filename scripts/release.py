#!/usr/bin/env python3
"""Cut a release from the changelog's `## [Unreleased]` section (#775).

Shipped changes no longer bump `.bundle-version` one PR at a time: each PR adds
its consumer-facing bullets under `## [Unreleased]`, and a release (weekly, or
at once for an urgent fix) turns that section into one version:

    python3 scripts/release.py --bump minor     # or patch / major
    python3 scripts/release.py --bump patch --check   # print the new version only

It renames the section to `## [X.Y.Z] - <today>`, leaves a fresh empty
`## [Unreleased]` above it, and writes `.bundle-version`; run `make
sync-version` after it (the Makefile's `release` target does). Refuses when
`## [Unreleased]` is missing or has no bullets: an empty release is a tag that
tells every consumer to update for nothing. Stdlib-only.
"""

from __future__ import annotations

import argparse
import datetime
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "plugins" / "core" / "skills" / "init" / "assets"
UNRELEASED = "## [Unreleased]"


def bump(version: str, part: str) -> str:
    major, minor, patch = (int(x) for x in version.split("."))
    if part == "major":
        return f"{major + 1}.0.0"
    if part == "minor":
        return f"{major}.{minor + 1}.0"
    return f"{major}.{minor}.{patch + 1}"


def unreleased_body(text: str) -> str | None:
    """The text between `## [Unreleased]` and the next `## [` heading, or None."""
    match = re.search(r"(?m)^## \[Unreleased\][^\n]*\n(.*?)(?=^## \[|\Z)", text, re.S)
    return match.group(1) if match else None


def cut(text: str, version: str, date: str) -> str:
    """The changelog with Unreleased renamed to `version` and a fresh one above it."""
    return re.sub(
        r"(?m)^## \[Unreleased\][^\n]*\n",
        f"{UNRELEASED}\n\n## [{version}] - {date}\n",
        text,
        count=1,
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--bump", choices=["major", "minor", "patch"], required=True)
    parser.add_argument(
        "--check", action="store_true", help="Print the new version; write nothing."
    )
    parser.add_argument("--assets", type=Path, default=ASSETS, help=argparse.SUPPRESS)
    args = parser.parse_args(argv)

    changelog = args.assets / "CHANGELOG.md"
    vfile = args.assets / ".bundle-version"
    text = changelog.read_text(encoding="utf-8")
    body = unreleased_body(text)
    if body is None:
        print(f"release: {changelog} has no '{UNRELEASED}' section", file=sys.stderr)
        return 1
    if not re.search(r"(?m)^\s*- ", body):
        print("release: nothing under '## [Unreleased]' — nothing to release", file=sys.stderr)
        return 1
    new = bump(vfile.read_text(encoding="utf-8").strip(), args.bump)
    if args.check:
        print(new)
        return 0
    changelog.write_text(cut(text, new, datetime.date.today().isoformat()), encoding="utf-8")
    vfile.write_text(new + "\n", encoding="utf-8")
    print(f"release: {new} (run `make sync-version`, then open the release PR)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
