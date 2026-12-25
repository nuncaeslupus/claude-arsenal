#!/usr/bin/env bash
# check_update_test.sh — the one update route (#776): fetch the newest release
# tag, run its init.py, commit. Also the reports that keep it from ever saying
# "already current" by silence (a consumer once sat on a stale bundle that way).
#
# Gates:
#   - current                      → says so;
#   - newer tag, --check-only      → UPDATE AVAILABLE + changelog, nothing written;
#   - newer tag                    → bundle and vendored skills at the new
#                                    version, one commit, clean tree;
#   - dirty tree                   → skips, writes nothing;
#   - tag older than installed     → refuses to downgrade;
#   - default branch ahead of tags → names the untagged version;
#   - unreachable upstream         → says so;
#   - ARSENAL_UPSTREAM_CHECK=0     → says the check is off;
#   - leftover subtree             → prints how to remove it.
# Exit: 0 on PASS, 1 on FAIL.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
VERSION_REL="plugins/core/skills/init/assets/.bundle-version"
CHANGELOG_REL="plugins/core/skills/init/assets/CHANGELOG.md"

fail() { echo "FAIL: $1" >&2; exit 1; }

tmp=$(mktemp -d)
tmp="$(cd "${tmp}" && pwd -P)"
cleanup() { cd /; rm -rf "${tmp}"; }
trap cleanup EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export HOME="${tmp}/home" ARSENAL_UPSTREAM_CHECK=1
mkdir -p "${HOME}"

# --- Upstream: this working tree's plugins/, tagged at its own version, then a
#     patch release with a changelog entry.
up="${tmp}/up"
mkdir -p "${up}"
cp -R "${REPO}/plugins" "${up}/"
find "${up}" -name __pycache__ -type d -prune -exec rm -rf {} +
git -C "${up}" init -q -b main
git -C "${up}" add -A
git -C "${up}" commit -q -m base
v1="$(tr -d '[:space:]' < "${up}/${VERSION_REL}")"
git -C "${up}" tag "v${v1}"
v2="$(python3 -c "import sys; a=sys.argv[1].split('.'); a[2]=str(int(a[2])+1); print('.'.join(a))" "${v1}")"
printf '%s\n' "${v2}" > "${up}/${VERSION_REL}"
python3 - "${up}/${CHANGELOG_REL}" "${v2}" <<'EOF'
import sys
p, v = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
s = s.replace("## [Unreleased]\n", f"## [Unreleased]\n\n## [{v}] - 2026-01-01\n\n- the probe entry\n", 1)
open(p, "w", encoding="utf-8").write(s)
EOF
git -C "${up}" commit -q -am "release ${v2}"
export ARSENAL_UPSTREAM_URL="file://${up}"

# --- Consumer installed from v1.
host="${tmp}/host"
git -c advice.detachedHead=false clone -q --depth 1 --branch "v${v1}" "file://${up}" "${tmp}/src1"
mkdir -p "${host}"
git -C "${host}" init -q -b main
git -C "${host}" commit -q --allow-empty -m init
python3 "${tmp}/src1/plugins/core/skills/init/scripts/init.py" --repo-path "${host}" \
    --no-branch-protection --interview-declined --silent >/dev/null 2>&1 \
    || fail "initial install failed"
git -C "${host}" add -A
git -C "${host}" commit -q -m install
cd "${host}"
CHECK="claude-arsenal/bin/check_update.sh"
[[ -d .claude/skills/init/assets ]] && fail "the vendored init skill still carries assets/"

# Only v1 is tagged so far: current.
out="$(bash "${CHECK}" 2>&1)"
grep -q "v${v1} — current" <<<"${out}" || fail "current install not reported current: ${out}"

# --- Default branch ahead of the newest tag: named, not installed.
grep -q "UNTAGGED UPSTREAM RELEASE.*v${v2}" <<<"${out}" || fail "untagged v${v2} not reported: ${out}"

git -C "${up}" tag "v${v2}"

# --- --check-only: reported with the changelog, nothing written.
before="$(git rev-parse HEAD)"
out="$(bash "${CHECK}" --check-only 2>&1)"
grep -q "installed=v${v1}, latest=v${v2} — UPDATE AVAILABLE" <<<"${out}" || fail "--check-only missed the update: ${out}"
grep -q "the probe entry" <<<"${out}" || fail "--check-only did not print the changelog: ${out}"
[[ "$(git rev-parse HEAD)" == "${before}" && -z "$(git status --porcelain)" ]] || fail "--check-only changed the repo"

# --- Dirty tree: skipped.
echo x >> README.md 2>/dev/null || echo x > README.md
git add README.md
out="$(bash "${CHECK}" 2>&1)"
grep -q "uncommitted changes; skipping" <<<"${out}" || fail "dirty tree not skipped: ${out}"
[[ "$(tr -d '[:space:]' < claude-arsenal/.bundle-version)" == "${v1}" ]] || fail "dirty tree was updated"
git commit -q -m readme

# --- Update: new version everywhere, one commit; a draft skill nobody committed
#     stays out of it, and no .github/workflows/ does not stop new files landing.
rm -rf .github/workflows
git commit -q -am "no workflows" || true
mkdir -p .claude/skills/my-draft && echo draft > .claude/skills/my-draft/SKILL.md
before="$(git rev-parse HEAD)"
out="$(bash "${CHECK}" 2>&1)"
grep -q "updated to v${v2}" <<<"${out}" || fail "update did not report success: ${out}"
[[ "$(tr -d '[:space:]' < claude-arsenal/.bundle-version)" == "${v2}" ]] || fail "bundle not at v${v2}"
[[ "$(git rev-list --count "${before}..HEAD")" == 1 ]] || fail "update did not make exactly one commit"
[[ "$(git log -1 --format=%s)" == "chore: update claude-arsenal to v${v2}" ]] || fail "wrong commit subject"
[[ "$(git status --porcelain)" == "?? .claude/skills/my-draft/" ]] \
    || fail "update left other than the draft uncommitted: $(git status --porcelain)"
git show --stat HEAD | grep -q my-draft && fail "the update committed an untracked draft"
rm -rf .claude/skills/my-draft
[[ -d .claude/skills/init/assets ]] && fail "update re-vendored init's assets/"
grep -q "v${v2} — current" <<<"$(bash "${CHECK}" 2>&1)" || fail "not current after the update"

# --- The vendored init.py still works without assets/ (session-start step 0b).
python3 .claude/skills/init/scripts/init.py --repo-path . --silent >/dev/null 2>&1 \
    || fail "vendored init.py failed without assets/"
[[ -z "$(git status --porcelain)" ]] || fail "vendored refresh changed files: $(git status --porcelain)"

# --- Installed ahead of every tag: never downgrades.
printf '99.0.0\n' > claude-arsenal/.bundle-version
git commit -q -am ahead
out="$(bash "${CHECK}" 2>&1)"
grep -q "AHEAD of the newest tag" <<<"${out}" || fail "ahead install not reported: ${out}"
[[ "$(tr -d '[:space:]' < claude-arsenal/.bundle-version)" == "99.0.0" ]] || fail "downgraded"
git reset -q --hard HEAD~1

# --- A token in the URL is never printed.
out="$(ARSENAL_UPSTREAM_URL="https://user:s3cret@127.0.0.1:9/x.git" bash "${CHECK}" 2>&1)"
grep -q s3cret <<<"${out}" && fail "the URL's token was printed: ${out}"

# --- Unreachable upstream and the off switch.
out="$(ARSENAL_UPSTREAM_URL="file://${tmp}/missing" bash "${CHECK}" 2>&1)"
grep -q "could not read version tags" <<<"${out}" || fail "unreachable upstream not reported: ${out}"
out="$(ARSENAL_UPSTREAM_CHECK=0 bash "${CHECK}" 2>&1)"
grep -q "update check off" <<<"${out}" || fail "ARSENAL_UPSTREAM_CHECK=0 not honoured: ${out}"

# --- Leftover subtree, vendored whole elsewhere: told to remove it, once done silent.
mkdir -p vendor/claude-arsenal/.claude-plugin vendor/claude-arsenal/plugins/core/skills/init/scripts vendor/other/.claude-plugin
echo '{}' > vendor/claude-arsenal/.claude-plugin/marketplace.json
echo '#' > vendor/claude-arsenal/plugins/core/skills/init/scripts/init.py
echo '{}' > vendor/other/.claude-plugin/marketplace.json
git add -A
git commit -q -m "Squashed 'vendor/claude-arsenal/' content" -m "git-subtree-dir: vendor/claude-arsenal"
git commit -q --allow-empty -m "Squashed 'vendor/other/' content" -m "git-subtree-dir: vendor/other"
out="$(ARSENAL_UPSTREAM_CHECK=0 bash "${CHECK}" 2>&1)"
grep -q "LEFTOVER SUBTREE.*git rm -r -q vendor/claude-arsenal" <<<"${out}" || fail "older leftover subtree not reported: ${out}"
grep -q "vendor/other" <<<"${out}" && fail "another marketplace's subtree was flagged: ${out}"
git rm -r -q vendor/claude-arsenal
git commit -q -m "drop subtree"
out="$(ARSENAL_UPSTREAM_CHECK=0 bash "${CHECK}" 2>&1)"
grep -q "LEFTOVER SUBTREE" <<<"${out}" && fail "removed subtree still reported: ${out}"

echo "PASS: check_update_test"
