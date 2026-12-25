#!/usr/bin/env bash
# merge_gate_test.sh — the merge gate workflow (#773): init renders it for the
# host's CI workflows, refreshes only its own generated copy, honours the
# opt-out; merge_gate.py maps merge_ready.sh's verdict to a status; and
# merge_ready.sh never waits on the gate's own status.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
init_py="$here/../skills/init/scripts/init.py"
assets="$here/../skills/init/assets"
tmp="$(mktemp -d)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
export HOME="$tmp/home" ARSENAL_UPSTREAM_CHECK=0 ARSENAL_BRANCH_PROTECTION=0
mkdir -p "$HOME"
run() { python3 "$init_py" --repo-path "$1" --silent "${@:2}" 2>&1; }

# No CI workflow: nothing to follow, nothing installed.
bare="$tmp/bare"; git init -q "$bare"
run "$bare" >/dev/null
[[ ! -e "$bare/.github/workflows/arsenal-merge-gate.yml" ]] || fail "installed with no CI to follow"

# A CI workflow: rendered with its name, merge-gate recorded.
repo="$tmp/repo"; git init -q "$repo"; mkdir -p "$repo/.github/workflows"
printf 'name: ci\non: pull_request\n' > "$repo/.github/workflows/ci.yml"
out=$(run "$repo")
gate="$repo/.github/workflows/arsenal-merge-gate.yml"
[[ -f "$gate" ]] || fail "not installed beside a CI workflow: $out"
grep -q 'workflows: \["ci", "arsenal queue"\]' "$gate" || fail "CI workflow not listed: $(grep workflows: "$gate")"
! grep -q '@CI_WORKFLOWS@' "$gate" || fail "placeholder left in the rendered file"
grep -q '^merge-gate = true' "$repo/arsenal/config.toml" || fail "merge-gate not recorded"

# A new CI workflow is picked up on the next run (the generated copy refreshes).
printf 'name: "lint"\non: pull_request\n' > "$repo/.github/workflows/lint.yml"
run "$repo" >/dev/null
grep -q 'workflows: \["ci", "lint", "arsenal queue"\]' "$gate" || fail "a new CI workflow was not followed: $(grep workflows: "$gate")"

# A copy without the marker is the user's: left alone.
tail -n +2 "$gate" > "$gate.tmp" && mv "$gate.tmp" "$gate"; before=$(cat "$gate")
printf 'name: test\non: pull_request\n' > "$repo/.github/workflows/test.yml"
run "$repo" >/dev/null
[[ "$(cat "$gate")" == "$before" ]] || fail "an edited gate (no marker) was overwritten"

# merge-gate = false: never installed.
off="$tmp/off"; git init -q "$off"; mkdir -p "$off/.github/workflows" "$off/arsenal"
printf 'name: ci\n' > "$off/.github/workflows/ci.yml"; echo 'merge-gate = false' > "$off/arsenal/config.toml"
run "$off" >/dev/null
[[ ! -e "$off/.github/workflows/arsenal-merge-gate.yml" ]] || fail "merge-gate = false still installed it"

# Deleted after a commit: recorded false, not reinstalled.
del="$tmp/del"; git init -q "$del"; mkdir -p "$del/.github/workflows"
printf 'name: ci\n' > "$del/.github/workflows/ci.yml"
run "$del" >/dev/null
git -C "$del" add -A >/dev/null; git -C "$del" -c user.name=t -c user.email=t@example.com commit -qm init
git -C "$del" rm -q .github/workflows/arsenal-merge-gate.yml
run "$del" >/dev/null
[[ ! -e "$del/.github/workflows/arsenal-merge-gate.yml" ]] || fail "a deleted gate came back"
grep -q '^merge-gate = false' "$del/arsenal/config.toml" || fail "deleting the gate did not record the opt-out"
echo "PASS: init renders, refreshes and honours the opt-out for the merge gate"

# merge_gate.py: verdict → status.
python3 - "$assets/scripts" <<'PY' || fail "merge_gate.verdict mapping"
import sys
sys.path.insert(0, sys.argv[1])
import merge_gate as g
assert g.verdict(0, "table\nREADY: merge\n") == ("success", "READY: merge")
assert g.verdict(1, "table\nNOT READY: CI pending\n") == ("pending", "NOT READY: CI pending")
assert g.verdict(3, "anything") == ("success", "merge-policy is never: a human merges")
state, desc = g.verdict(2, "boom")
assert state == "error" and "exit 2" in desc
assert len(g.verdict(1, "x" * 300)[1]) == 140
assert g._pr_number({"PR": "7"}) == "7" and g._pr_number({"RUN_PR": "9"}) == "9"
assert g._pr_number({}) is None
PY
echo "PASS: merge_gate.py maps the verdict to a commit status"

# merge_ready.sh leaves its own status out of checks and required checks.
grep -q 'GATE_CONTEXT = "arsenal/merge-ready"' "$assets/bin/merge_ready.sh" || fail "gate context constant missing"
grep -q 'required.discard(GATE_CONTEXT)' "$assets/bin/merge_ready.sh" || fail "required checks keep the gate"
grep -q 'seen = {GATE_CONTEXT}' "$assets/bin/merge_ready.sh" || fail "statuses keep the gate"
echo "PASS: merge_ready.sh does not wait on its own verdict"
