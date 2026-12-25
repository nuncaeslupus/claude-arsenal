#!/usr/bin/env bash
# release_test.sh — scripts/release.py cuts `## [Unreleased]` into a version (#775).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
rel() { python3 "$here/release.py" --assets "$tmp" "$@"; }
echo 1.2.3 > "$tmp/.bundle-version"
printf '# Changelog\n\n## [Unreleased]\n\n## [1.2.3] - 2026-01-01\n\n- old\n' > "$tmp/CHANGELOG.md"
rel --bump minor 2>/dev/null && fail "released an empty Unreleased section"
printf '# Changelog\n\n## [Unreleased]\n\n- **New thing.**\n\n## [1.2.3] - 2026-01-01\n\n- old\n' > "$tmp/CHANGELOG.md"
[[ "$(rel --bump minor --check)" == "1.3.0" ]] || fail "--check minor"
[[ "$(rel --bump patch --check)" == "1.2.4" ]] || fail "--check patch"
[[ "$(cat "$tmp/.bundle-version")" == "1.2.3" ]] || fail "--check wrote the version"
rel --bump minor >/dev/null || fail "release refused"
[[ "$(cat "$tmp/.bundle-version")" == "1.3.0" ]] || fail "version not written"
grep -qE '^## \[1\.3\.0\] - [0-9]{4}-' "$tmp/CHANGELOG.md" || fail "no 1.3.0 heading"
[[ "$(grep -n '^## ' "$tmp/CHANGELOG.md" | head -2 | cut -d: -f2 | tr '\n' '|')" == "## [Unreleased]|## [1.3.0]"* ]] \
    || fail "fresh Unreleased not above the release: $(cat "$tmp/CHANGELOG.md")"
rm "$tmp/CHANGELOG.md"; printf '# C\n\n## [1.3.0] - x\n' > "$tmp/CHANGELOG.md"
rel --bump patch 2>/dev/null && fail "released without an Unreleased section"
echo "PASS: release.py cuts Unreleased into a version"
