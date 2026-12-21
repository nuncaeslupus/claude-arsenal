#!/usr/bin/env bash
# skill_rubric_test.sh — a host's own skills reach skill-workshop's rubric.
#
# What must hold:
#   * init vendors skill-workshop into a repo that has a skill of its own, and
#     not into one that has none (skill-authoring = "auto")
#   * skill-authoring = "off" prunes it; "on" vendors it with no own skill
#   * fast_gate.sh fails a change to a host skill that fails validate.py, even
#     with no gate declared, and passes a valid one
#   * an arsenal-vendored skill in the change is not the host's to fix: skipped
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT_PY="${SCRIPT_DIR}/../skills/init/scripts/init.py"
BUNDLE_DIR="${SCRIPT_DIR}/../skills/init/assets"
FAST="${BUNDLE_DIR}/bin/fast_gate.sh"

fail() { echo "FAIL: $1" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
repo="${tmp}/repo"
mkdir -p "${repo}"
(cd "${repo}" && git init -q . && git config user.email t@example.com && git config user.name t \
    && echo "# r" > CLAUDE.md && git add -A && git commit -qm base && git branch -q base) || fail "fixture"
init() { python3 "${INIT_PY}" --repo-path "${repo}" --bundle-dir "${BUNDLE_DIR}" --silent >/dev/null 2>&1; }
sw="${repo}/.claude/skills/skill-workshop"

# --- 1: no own skill, no skill-workshop ---------------------------------------
init || fail "init failed"
[[ ! -d "${sw}" ]] || fail "skill-workshop vendored into a repo with no skill of its own"
echo "PASS: no own skill, no skill-workshop"

# --- 2: an own skill brings it in ---------------------------------------------
mkdir -p "${repo}/.claude/skills/my-tool"
cat > "${repo}/.claude/skills/my-tool/SKILL.md" <<'EOF'
---
name: my-tool
description: Formats the release notes of this repo. Use when the user drafts release notes. Not for changelogs.
---

# my-tool

Run the formatter on the draft and paste its output.

CANARY: my-tool-loaded-2026-12-18-0123456789abcdef
EOF
mkdir -p "${repo}/.claude/skills/my-tool/evals"
cat > "${repo}/.claude/skills/my-tool/evals/loading_verification.json" <<'EOF'
{"skill": "my-tool", "canary": "my-tool-loaded-2026-12-18-0123456789abcdef",
 "negative_control": "this-fact-is-false-and-must-not-appear-in-the-skill-body",
 "load_prompts": ["Use the my-tool skill to format these release notes"],
 "no_load_prompts": ["Summarise the last commit"]}
EOF
init || fail "init failed"
[[ -f "${sw}/scripts/validate.py" && -f "${sw}/.arsenal-vendored" ]] \
    || fail "skill-workshop not vendored beside a host skill"
echo "PASS: a host skill brings skill-workshop in"

# --- 3: off prunes, on keeps ----------------------------------------------------
perl -pi -e 'print "skill-authoring = \"off\"\n" if $. == 1' "${repo}/arsenal/config.toml"
init || fail "init failed"
[[ ! -d "${sw}" ]] || fail "skill-authoring = off did not prune skill-workshop"
perl -pi -e 's/skill-authoring = "off"/skill-authoring = "on"/' "${repo}/arsenal/config.toml"
mv "${repo}/.claude/skills/my-tool" "${tmp}/my-tool"
init || fail "init failed"
[[ -d "${sw}" ]] || fail "skill-authoring = on did not vendor skill-workshop"
mv "${tmp}/my-tool" "${repo}/.claude/skills/my-tool"
echo "PASS: skill-authoring off prunes, on vendors"

# --- 4: fast_gate runs the rubric on host skills only ----------------------------
run() { (cd "${repo}" && bash "${FAST}" --base base 2>&1); }
out=$(run) || fail "a valid host skill failed the gate: ${out}"
[[ "${out}" == *"skill_rubric: .claude/skills/my-tool passed"* ]] || fail "rubric did not run: ${out}"
[[ "${out}" != *"skill_rubric: .claude/skills/init"* ]] || fail "a vendored skill was checked: ${out}"
printf -- '---\nname: My Tool\n---\nx\n' > "${repo}/.claude/skills/my-tool/SKILL.md"
out=$(run) && fail "a host skill failing validate.py passed the gate: ${out}"
[[ "${out}" == *"my-tool FAILED"* ]] || fail "failure not named: ${out}"
echo "PASS: fast_gate fails a host skill that fails the rubric, gate or no gate"

# --- 5: evals.* is advisory for a host skill; off skips the rubric -------------
cat > "${repo}/.claude/skills/my-tool/SKILL.md" <<'EOF'
---
name: my-tool
description: Formats the release notes of this repo. Use when the user drafts release notes. Not for changelogs.
---

# my-tool

Run the formatter on the draft and paste its output.
EOF
rm -rf "${repo}/.claude/skills/my-tool/evals"
out=$(run) || fail "a host skill with no evals/ failed the gate: ${out}"
[[ "${out}" == *"(advisory)"* ]] || fail "evals finding not reported as advisory: ${out}"
printf -- '---\nname: My Tool\n---\nx\n' > "${repo}/.claude/skills/my-tool/SKILL.md"
perl -pi -e 's/skill-authoring = "on"/skill-authoring = "off"/' "${repo}/arsenal/config.toml"
out=$(run) || fail "skill-authoring = off still ran the rubric: ${out}"
echo "PASS: evals findings are advisory; skill-authoring = off skips the rubric"

# --- 6: a host skill at the repo root, skills/<name>/, is checked too (#737) -----
perl -pi -e 's/skill-authoring = "off"/skill-authoring = "on"/' "${repo}/arsenal/config.toml"
rm -rf "${repo}/.claude/skills/my-tool"
mkdir -p "${repo}/skills/prod"
printf -- '---\nname: Prod\n---\nx\n' > "${repo}/skills/prod/SKILL.md"
out=$(run) && fail "a root-level host skill failing validate.py passed the gate: ${out}"
[[ "${out}" == *"skills/prod FAILED"* ]] || fail "root-level failure not named: ${out}"
cat > "${repo}/skills/prod/SKILL.md" <<'EOF'
---
name: prod
description: Formats the release notes of this repo. Use when the user drafts release notes. Not for changelogs.
---

# prod

Run the formatter on the draft and paste its output.
EOF
out=$(run) || fail "a valid root-level host skill failed the gate: ${out}"
[[ "${out}" == *"skill_rubric: skills/prod passed"* ]] || fail "rubric did not run on skills/prod: ${out}"
echo "PASS: a root-level skills/<name>/ host skill reaches the rubric"

echo "PASS: skill_rubric_test"
