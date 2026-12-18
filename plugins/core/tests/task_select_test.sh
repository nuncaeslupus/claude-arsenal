#!/usr/bin/env bash
# task_select_test.sh — behaviour test for task_select.py + arsenal_config.py.
# The selector is the piece every session runs first, so its ordering and its
# blocking rules are worth pinning down precisely.
# Exit: 0 on PASS, 1 on FAIL.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELECT_PY="${SCRIPT_DIR}/../skills/init/assets/scripts/task_select.py"
CONFIG_PY="${SCRIPT_DIR}/../skills/init/assets/scripts/arsenal_config.py"

for f in "${SELECT_PY}" "${CONFIG_PY}"; do
    [[ -f "${f}" ]] || { echo "FAIL: ${f} not found" >&2; exit 1; }
done

tmpdir=$(mktemp -d)
trap 'rm -rf "${tmpdir}"' EXIT
# The selector reads <session>/surface_profile.json by default; point it at an
# empty scratch dir so the caller's own profile cannot leak into these cases.
export ARSENAL_SESSION_DIR="${tmpdir}/session"

TASKS="${tmpdir}/tasks"
mkdir -p "${TASKS}"

cat > "${TASKS}/t-aaaa1111.md" <<'EOF'
---
id: t-aaaa1111
title: "Base task"
priority: 5
touches: [—]
---

## Acceptance gate
```bash
true
```
EOF

cat > "${TASKS}/t-bbbb2222.md" <<'EOF'
---
id: t-bbbb2222
title: "Depends on base"
priority: 10
touches: [—]
deps: [t-aaaa1111]
---
No gate here.
EOF

cat > "${TASKS}/t-cccc3333.md" <<'EOF'
---
id: t-cccc3333
title: "Needs the CLI"
priority: 9
touches: [—]
requires: [surface:cli]
---
EOF

fail() { echo "FAIL: $1" >&2; exit 1; }

# --- 1: a blocked task is not selected even though its priority is highest ---
out=$(echo '{}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" 2>/dev/null)
id=$(python3 -c 'import sys,json;print(json.loads(sys.stdin.readline())["id"])' <<<"${out}")
[[ "${id}" == "t-aaaa1111" ]] || fail "expected base task first, got '${id}'"

# --- 2: gate presence is reported, so a payload with no fenced block is visible ---
gate=$(python3 -c 'import sys,json;print(json.loads(sys.stdin.readline())["gate"])' <<<"${out}")
[[ "${gate}" == "True" ]] || fail "expected gate=true for the base task, got '${gate}'"

# --- 3: once the dep is done, the dependent outranks by priority ---
out=$(echo '{"t-aaaa1111":"done"}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" 2>/dev/null)
id=$(python3 -c 'import sys,json;print(json.loads(sys.stdin.readline())["id"])' <<<"${out}")
[[ "${id}" == "t-bbbb2222" ]] || fail "expected dependent task after dep done, got '${id}'"

# --- 4: `merged` also satisfies a dep (both are terminal) ---
out=$(echo '{"t-aaaa1111":"merged"}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" 2>/dev/null)
id=$(python3 -c 'import sys,json;print(json.loads(sys.stdin.readline())["id"])' <<<"${out}")
[[ "${id}" == "t-bbbb2222" ]] || fail "merged dep should unblock, got '${id}'"

# --- 5: a claimed task is not offered again ---
out=$(echo '{"t-aaaa1111":"claimed"}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" --max 5 2>/dev/null)
grep -q 't-aaaa1111' <<<"${out}" && fail "a claimed task must not be selected"

# --- 6: capability filtering — surface:cli only when the surface offers it ---
out=$(echo '{"t-aaaa1111":"done","t-bbbb2222":"done"}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" 2>/dev/null)
[[ -z "${out}" ]] || fail "task requiring surface:cli must not be selected without the capability"
out=$(echo '{"t-aaaa1111":"done","t-bbbb2222":"done"}' | python3 "${SELECT_PY}" --state - \
        --tasks-dir "${TASKS}" --capability surface:cli 2>/dev/null)
id=$(python3 -c 'import sys,json;print(json.loads(sys.stdin.readline())["id"])' <<<"${out}")
[[ "${id}" == "t-cccc3333" ]] || fail "capability task should be selected when offered, got '${id}'"

# --- 7: an unknown dep blocks rather than unblocks ---
cat > "${TASKS}/t-dddd4444.md" <<'EOF'
---
id: t-dddd4444
title: "Depends on something that does not exist"
priority: 99
touches: [—]
deps: [t-nonexistent]
---
EOF
out=$(echo '{}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" --max 9 2>/dev/null)
grep -q 't-dddd4444' <<<"${out}" && fail "unknown dep must block, not unblock"
rm "${TASKS}/t-dddd4444.md"

# --- 8: two agents reading the same graph rank it identically ---
a=$(echo '{}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" --max 9 2>/dev/null)
b=$(echo '{}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" --max 9 2>/dev/null)
[[ "${a}" == "${b}" ]] || fail "selection must be deterministic across runs"

# --- 9: config defaults apply with no file, and a file overrides them ---
val=$(python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --get merge-policy)
[[ "${val}" == "after-ci" ]] || fail "expected default merge-policy after-ci, got '${val}'"
mkdir -p "${tmpdir}/arsenal"
printf 'merge-policy = "never"\nlisting-budget = 12000\n' > "${tmpdir}/arsenal/config.toml"
val=$(python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --get merge-policy)
[[ "${val}" == "never" ]] || fail "config file should override the default, got '${val}'"
val=$(python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --get listing-budget)
[[ "${val}" == "12000" ]] || fail "expected listing-budget 12000, got '${val}'"

# --- 10: an invalid policy fails loudly instead of silently defaulting ---
printf 'merge-policy = "whenever-i-feel-like-it"\n' > "${tmpdir}/arsenal/config.toml"
if python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --get merge-policy >/dev/null 2>&1; then
    fail "an invalid merge-policy must exit non-zero"
fi

# --- 11: --explain names the source of each value ---
printf 'merge-policy = "always"\n' > "${tmpdir}/arsenal/config.toml"
out=$(python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --explain)
grep -q 'merge-policy.*always.*config.toml' <<<"${out}" \
    || fail "--explain should show where merge-policy came from"
grep -q 'listing-budget.*default' <<<"${out}" \
    || fail "--explain should mark unset keys as default"

# --- 12: state derived from GitHub issues, the way a session actually gets it ---
cat > "${tmpdir}/issues.json" <<'EOF'
[
  {"number": 1, "state": "closed", "state_reason": "completed",
   "body": "Task\n\n<!-- arsenal-task: t-aaaa1111 -->", "labels": [{"name": "arsenal:task"}]},
  {"number": 2, "state": "open",
   "body": "<!-- arsenal-task: t-bbbb2222 -->", "labels": [{"name": "arsenal:task"}]},
  {"number": 3, "state": "open",
   "body": "an ordinary issue somebody filed, no marker", "labels": []}
]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues.json" 2>/dev/null)
id=$(python3 -c 'import sys,json;print(json.loads(sys.stdin.readline())["id"])' <<<"${out}")
[[ "${id}" == "t-bbbb2222" ]] || fail "issue-derived state should unblock the dependent, got '${id}'"

# --- 13: an issue closed by hand (not completed) must NOT unblock dependents ---
cat > "${tmpdir}/issues-notplanned.json" <<'EOF'
[
  {"number": 1, "state": "closed", "state_reason": "not_planned",
   "body": "<!-- arsenal-task: t-aaaa1111 -->", "labels": [{"name": "arsenal:task"}]}
]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-notplanned.json" --max 9 2>/dev/null)
grep -q 't-bbbb2222' <<<"${out}" && fail "a not_planned close must not unblock dependents"

# --- 14: a claimed issue is not offered, so two agents do not both pick it ---
cat > "${tmpdir}/issues-claimed.json" <<'EOF'
[
  {"number": 1, "state": "open", "body": "<!-- arsenal-task: t-aaaa1111 -->",
   "labels": [{"name": "arsenal:task"}, {"name": "arsenal:claimed"}]}
]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-claimed.json" --max 9 2>/dev/null)
grep -q 't-aaaa1111' <<<"${out}" && fail "a claimed issue must not be selected"

# --- 15: issues without the marker are ignored entirely ---
#         (this is what keeps ordinary user-filed issues out of the queue)
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues.json" --max 9 2>/dev/null)
grep -q '"number"' <<<"${out}" && fail "selector must emit tasks, never raw issues"

# --- 16: the batch is clamped to one task without worktree isolation ---
#         Parallel workers without separate worktrees share one tree and clobber
#         each other. queue_batch.sh enforced this mechanically; when it was
#         deleted the rule survived only as prose in AGENTS.md, which is exactly
#         the kind of rule a caller skips once — in the round that discovers
#         isolation is missing, after two workers are already out.
sentinel="${tmpdir}/worktree_isolation"

echo "available" > "${sentinel}"
n=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --capability surface:cli --max 9 \
        --isolation-sentinel "${sentinel}" </dev/null 2>/dev/null | wc -l)
[[ "${n}" -gt 1 ]] || fail "with isolation available the batch must not be clamped (got ${n})"

echo "unavailable" > "${sentinel}"
n=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --capability surface:cli --max 9 \
        --isolation-sentinel "${sentinel}" </dev/null 2>/dev/null | wc -l)
[[ "${n}" -eq 1 ]] || fail "without worktree isolation the batch must be 1 task, got ${n}"

# the reason is reported, not silently applied
python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --capability surface:cli --max 9 --isolation-sentinel "${sentinel}" \
    </dev/null 2>&1 >/dev/null | grep >/dev/null "capped at 1" \
    || fail "the clamp must say why the batch shrank"

# A missing sentinel DOES clamp, and this expectation is the inverse of what it
# used to be (#147). "Unprobed is not known-bad" reads as caution but is the
# unsafe direction here: the sentinel is absent precisely on the first round,
# before anything has shown that workers get their own tree, and the cost of
# guessing wrong is N workers dispatched into one shared checkout. Only a proven
# `available` — recorded from the worker's own toplevel, not from a branch name
# that need not have changed — permits fan-out. It also makes the protocol's
# "dispatch the first batch as a single worker" mechanical instead of a step the
# orchestrator has to remember.
rm -f "${sentinel}"
n=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --capability surface:cli --max 9 \
        --isolation-sentinel "${sentinel}" </dev/null 2>/dev/null | wc -l)
[[ "${n}" -eq 1 ]] || fail "an unproven sentinel must clamp the batch to 1 (got ${n})"

# ...and a proven `available` is what lifts it.
printf 'available\n' > "${sentinel}"
n=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --capability surface:cli --max 9 \
        --isolation-sentinel "${sentinel}" </dev/null 2>/dev/null | wc -l)
[[ "${n}" -gt 1 ]] || fail "a proven 'available' must permit a parallel batch (got ${n})"

# the environment override wins over the file, for a surface probed by hand
echo "available" > "${sentinel}"
n=$(ARSENAL_WORKTREE_ISOLATION=unavailable python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --capability surface:cli \
        --max 9 --isolation-sentinel "${sentinel}" </dev/null 2>/dev/null | wc -l)
[[ "${n}" -eq 1 ]] || fail "ARSENAL_WORKTREE_ISOLATION must override the sentinel (got ${n})"

# --- 17: a ```sh gate counts as a gate, because gate_run.sh executes one ---
#         When the two disagree the board reports "no gate" for a task whose
#         gate runs fine — the direction that gets a working payload rewritten,
#         or teaches people to ignore the next real warning.
cat > "${TASKS}/t-dddd4444.md" <<'EOF'
---
id: t-dddd4444
title: "Gate written as sh"
priority: 20
touches: [—]
---

## Acceptance gate
```sh
true
```
EOF
out=$(echo '{}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" 2>/dev/null | head -1)
python3 -c 'import sys,json
t=json.loads(sys.stdin.readline())
assert t["id"]=="t-dddd4444", t["id"]
assert t["gate"] is True, "an sh-fenced gate must count as a gate"' <<<"${out}" \
    || fail "an sh-fenced gate must be recognised"
rm -f "${TASKS}/t-dddd4444.md"

# --- 18: a closed issue whose reason is unavailable still reads as done ---
#         The GitHub MCP tools a cloud session uses return no state_reason at
#         all. Reading absent as "not done" would stall the queue on that
#         surface; the cancelled LABEL carries the distinction instead, because
#         labels are the one signal every surface can see.
cat > "${tmpdir}/issues-noreason.json" <<'EOF'
[{"number": 1, "state": "CLOSED", "body": "handle <!-- arsenal-task: t-aaaa1111 -->"}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-noreason.json" --max 9 2>/dev/null)
grep -q 't-bbbb2222' <<<"${out}" || fail "a closed issue with no state_reason must unblock its dependent"

cat > "${tmpdir}/issues-cancelled.json" <<'EOF'
[{"number": 1, "state": "CLOSED", "body": "handle <!-- arsenal-task: t-aaaa1111 -->",
  "labels": [{"name": "arsenal:cancelled"}]}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-cancelled.json" --max 9 2>/dev/null)
grep -q 't-bbbb2222' <<<"${out}" && fail "arsenal:cancelled must NOT release the dependent"

# state_reason still wins where a surface can supply it
cat > "${tmpdir}/issues-notplanned2.json" <<'EOF'
[{"number": 1, "state": "CLOSED", "state_reason": "not_planned",
  "body": "handle <!-- arsenal-task: t-aaaa1111 -->"}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-notplanned2.json" --max 9 2>/dev/null)
grep -q 't-bbbb2222' <<<"${out}" && fail "state_reason=not_planned must still block the dependent"

# ...including gh's camelCase spelling (`gh issue list --json stateReason`)
cat > "${tmpdir}/issues-notplanned-gh.json" <<'EOF'
[{"number": 1, "state": "CLOSED", "stateReason": "NOT_PLANNED",
  "body": "handle <!-- arsenal-task: t-aaaa1111 -->"}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-notplanned-gh.json" --max 9 2>/dev/null)
grep -q 't-bbbb2222' <<<"${out}" && fail "stateReason=NOT_PLANNED must still block the dependent"

# --- 19: task identity survives a body sanitizer ---
#         The GitHub MCP tools a cloud session uses strip angle-bracketed
#         content out of issue bodies, so an id kept in an HTML comment was gone
#         before anything read it: every issue was anonymous, the state map came
#         back empty, and an empty map is indistinguishable from a healthy new
#         board — until the first finished task is handed out a second time.
cat > "${tmpdir}/issues-stripped.json" <<'EOF'
[{"number": 7, "state": "CLOSED",
  "body": "`arsenal-task: t-aaaa1111`\nTask defined in `arsenal/tasks/t-aaaa1111.md`"}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-stripped.json" --max 9 2>/dev/null)
grep -q 't-aaaa1111' <<<"${out}" && fail "a closed task must not be handed out again"
grep -q 't-bbbb2222' <<<"${out}" || fail "the visible token must resolve the issue to its task"

# an issue carrying ONLY the path still resolves — this is what rescues issues
# opened before the visible token existed, whose comment the sanitizer ate
cat > "${tmpdir}/issues-pathonly.json" <<'EOF'
[{"number": 8, "state": "CLOSED", "body": "Task defined in `arsenal/tasks/t-aaaa1111.md`"}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-pathonly.json" --max 9 2>/dev/null)
grep -q 't-bbbb2222' <<<"${out}" || fail "the task-file path must resolve identity as a fallback"

# the legacy HTML comment keeps working where it survives
cat > "${tmpdir}/issues-legacy.json" <<'EOF'
[{"number": 9, "state": "CLOSED", "body": "handle <!-- arsenal-task: t-aaaa1111 -->"}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-legacy.json" --max 9 2>/dev/null)
grep -q 't-bbbb2222' <<<"${out}" || fail "a legacy comment marker must still resolve"

# --- 20: issues that resolve to nothing is a parse failure, said out loud ---
cat > "${tmpdir}/issues-anon.json" <<'EOF'
[{"number": 10, "state": "OPEN", "body": "the marker was stripped out of this body"},
 {"number": 11, "state": "CLOSED", "body": "so was this one"}]
EOF
err=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-anon.json" 2>&1 >/dev/null)
grep -q "none carries a task id" <<<"${err}" \
    || fail "N issues resolving to zero task ids must be reported, not returned quietly: ${err}"

# and an empty issue list is NOT a parse failure — a new board is legitimately empty
echo '[]' > "${tmpdir}/issues-empty.json"
err=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-empty.json" 2>&1 >/dev/null)
grep -q "none carries a task id" <<<"${err}" && fail "an empty issue list must not warn"

# --- 21: merge-policy can require review WITHOUT requiring CI ---
#         Every value naming review also demanded CI, so a repo whose CI is
#         unavailable rather than red — out of runner minutes, or with no CI at
#         all — had no honest setting. A policy nothing can satisfy gets waved
#         through, and that habit survives the outage.
printf 'merge-policy = "after-review"\n' > "${tmpdir}/arsenal/config.toml"
val=$(python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --get merge-policy) \
    || fail "after-review must be a valid merge-policy"
[[ "${val}" == "after-review" ]] || fail "expected after-review, got '${val}'"

# the other values keep working, and a typo is still rejected
for policy in always after-ci after-ci-and-review never; do
    printf 'merge-policy = "%s"\n' "${policy}" > "${tmpdir}/arsenal/config.toml"
    val=$(python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --get merge-policy) \
        || fail "${policy} must remain valid"
    [[ "${val}" == "${policy}" ]] || fail "expected ${policy}, got '${val}'"
done
printf 'merge-policy = "after-reviews"\n' > "${tmpdir}/arsenal/config.toml"
python3 "${CONFIG_PY}" --repo-root "${tmpdir}" --get merge-policy >/dev/null 2>&1 \
    && fail "a near-miss like after-reviews must still be rejected"

# --- 22: handle_sync proposes no handle for finished work ---
#         load_tasks includes _history/ so terminal ids resolve; handle_sync
#         inherited the tasks without inheriting the filter. In a repo that has
#         been running a while, everything it printed was finished work, and a
#         session following the protocol opens an issue for each — dozens of
#         tasks that read as open and unclaimed and get handed straight back out.
HANDLE_PY="${SCRIPT_DIR}/../skills/init/assets/scripts/handle_sync.py"
mkdir -p "${TASKS}/_history"
cat > "${TASKS}/_history/t-old99999.md" <<'EOF'
---
id: t-old99999
title: "Merged weeks ago"
priority: 1
touches: [—]
status: merged
pr: https://github.com/o/r/pull/9
---

## Acceptance gate
```bash
true
```
EOF
echo '[]' > "${tmpdir}/issues-none.json"
out=$(python3 "${HANDLE_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-none.json" 2>/dev/null)
grep -q 't-old99999' <<<"${out}" && fail "a merged task needs no issue handle — its state is already final"
grep -q 't-aaaa1111' <<<"${out}" || fail "a live task with no handle must still be proposed"

# and the proposed body must carry the VISIBLE marker, not the comment form
# that a sanitizer strips (see the identity fix): a handle nothing can resolve
# is worse than no handle.
grep -q 'arsenal-task: t-aaaa1111' <<<"${out}" || fail "proposed body must name the task visibly: ${out}"
grep -q '<!-- arsenal-task' <<<"${out}" && fail "proposed body must not use the strippable comment marker"
rm -rf "${TASKS}/_history"

# --- title fallback: a board fetched WITHOUT bodies still resolves ---------
# The session-start fetch asks for `title`, not `body`, because a 40-issue
# board costs ~9k tokens with bodies and ~1.2k without. That saving is only
# safe if state still resolves, so this pins the fallback down.
QUERY_PY="${SCRIPT_DIR}/../skills/init/assets/scripts/query_status.py"

cat > "${tmpdir}/issues-nobody.json" <<'EOF'
[{"number": 11, "title": "Base task", "state": "closed", "labels": [{"name": "arsenal:task"}]},
 {"number": 12, "title": "Depends on base", "state": "open", "labels": [{"name": "arsenal:task"}]}]
EOF

# t-aaaa1111's issue is closed, so the dependent unblocks and sorts first.
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-nobody.json" 2>/dev/null)
id=$(python3 -c 'import sys,json;print(json.loads(sys.stdin.readline())["id"])' <<<"${out}")
[[ "${id}" == "t-bbbb2222" ]] || fail "bodyless issues must resolve by title, got '${id}'"

# A title that matches nothing on disk must not resolve to something adjacent.
cat > "${tmpdir}/issues-strange.json" <<'EOF'
[{"number": 13, "title": "Nothing on disk is called this", "state": "closed",
  "labels": [{"name": "arsenal:task"}]}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-strange.json" 2>&1)
grep -q 'none carries a task id' <<<"${out}" \
    || fail "an unresolvable board must warn rather than read as stateless: ${out}"

# Whitespace and case differences are formatting, not identity.
cat > "${tmpdir}/issues-loose.json" <<'EOF'
[{"number": 14, "title": "  base   TASK ", "state": "closed", "labels": [{"name": "arsenal:task"}]}]
EOF
out=$(python3 "${QUERY_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-loose.json" --json 2>/dev/null)
grep -q '"id":"t-aaaa1111","title":"Base task",.*"state":"done"' <<<"${out}" \
    || fail "normalised title match failed: ${out}"

# An explicit id in the body always wins over a title that says otherwise.
cat > "${tmpdir}/issues-conflict.json" <<'EOF'
[{"number": 15, "title": "Base task", "state": "closed", "body": "arsenal-task: t-cccc3333",
  "labels": [{"name": "arsenal:task"}]}]
EOF
out=$(python3 "${QUERY_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-conflict.json" --json 2>/dev/null)
grep -q '"id":"t-cccc3333",.*"state":"done"' <<<"${out}" || fail "the body id must win over the title: ${out}"
grep -q '"id":"t-aaaa1111",.*"state":"done"' <<<"${out}" \
    && fail "the title must not also resolve when the body named another task"

# Two task files sharing a title resolve to neither, and say so. Attributing
# one task's state to another is worse than leaving it unknown.
cat > "${TASKS}/t-dupe0001.md" <<'EOF'
---
id: t-dupe0001
title: "Same name"
---

## Acceptance gate
```bash
true
```
EOF
cat > "${TASKS}/t-dupe0002.md" <<'EOF'
---
id: t-dupe0002
title: "Same name"
---

## Acceptance gate
```bash
true
```
EOF
cat > "${tmpdir}/issues-dupe.json" <<'EOF'
[{"number": 16, "title": "Same name", "state": "closed", "labels": [{"name": "arsenal:task"}]}]
EOF
out=$(python3 "${SELECT_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-dupe.json" 2>&1)
grep -q 'matches more than one task file' <<<"${out}" \
    || fail "an ambiguous title must warn: ${out}"
grep -q '"state":"done"' <<<"${out}" \
    && fail "an ambiguous title must resolve to neither task: ${out}"
rm -f "${TASKS}/t-dupe0001.md" "${TASKS}/t-dupe0002.md"

# handle_sync must NOT propose a second handle for a title-resolved issue.
cat > "${tmpdir}/issues-handled.json" <<'EOF'
[{"number": 17, "title": "Base task", "state": "open", "labels": [{"name": "arsenal:task"}]}]
EOF
out=$(python3 "${HANDLE_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-handled.json" 2>/dev/null)
grep -q 't-aaaa1111' <<<"${out}" \
    && fail "a title-resolved issue is already a handle — proposing another duplicates the board"

# issue_for_task resolves the same way, so open_task_pr.sh can still link a PR.
ISSUE_PY="${SCRIPT_DIR}/../skills/init/assets/scripts/issue_for_task.py"
out=$(python3 "${ISSUE_PY}" --task t-aaaa1111 --tasks-dir "${TASKS}" \
        --issues "${tmpdir}/issues-handled.json" 2>/dev/null)
[[ "${out}" == "17" ]] || fail "issue_for_task must resolve a bodyless handle, got '${out}'"

# --- 23: a title the GitHub tools HTML-escaped in transit still resolves -----
#         The MCP `list_issues` tool escapes `<`, `>` and `&` in the `title`
#         field, so the bodyless fallback compared `annotations/<offer_id>.json`
#         against `annotations/&lt;offer_id&gt;.json` and matched nothing. The
#         task then read as having no issue at all, and `handle_sync.py` — same
#         resolver — proposed a duplicate handle for a task that had one.
cat > "${TASKS}/t-esc00001.md" <<'EOF'
---
id: t-esc00001
title: "T42: Local annotation pass — annotations/<offer_id>.json & >=6 families"
---

## Acceptance gate
```bash
true
```
EOF
cat > "${tmpdir}/issues-escaped.json" <<'EOF'
[{"number": 42, "state": "closed", "labels": [{"name": "arsenal:task"}],
  "title": "T42: Local annotation pass — annotations/&lt;offer_id&gt;.json &amp; &gt;=6 families"}]
EOF
out=$(python3 "${QUERY_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-escaped.json" --json 2>/dev/null)
grep -q '"id":"t-esc00001",.*"state":"done"' <<<"${out}" \
    || fail "an HTML-escaped issue title must resolve to its task: ${out}"

# --- 24: `\uXXXX` written by arsenal's own writers is decoded on read --------
#         `issue_import.py` and `arsenal_migrate.py` render a title with
#         `json.dumps`, which escapes every non-ASCII character. The parser
#         handed back the six literal characters, so the task's title never
#         matched the issue's. Nothing compared the two before the fallback.
cat > "${TASKS}/t-uni00001.md" <<'EOF'
---
id: t-uni00001
title: "T19: Explanations citing \u20ac/month contributions"
---

## Acceptance gate
```bash
true
```
EOF
cat > "${tmpdir}/issues-unicode.json" <<'PYEOF'
[{"number": 19, "state": "closed", "labels": [{"name": "arsenal:task"}],
  "title": "T19: Explanations citing €/month contributions"}]
PYEOF
out=$(python3 "${QUERY_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-unicode.json" --json 2>/dev/null)
grep -q '"id":"t-uni00001",.*"state":"done"' <<<"${out}" \
    || fail "a \\uXXXX escape in a task title must decode to the character: ${out}"

# a scalar that is not valid JSON must still read literally, not blow up the file
cat > "${TASKS}/t-bslash01.md" <<'EOF'
---
id: t-bslash01
title: "Windows path C:\Users\me and a lone \ backslash"
---

## Acceptance gate
```bash
true
```
EOF
out=$(python3 "${QUERY_PY}" --tasks-dir "${TASKS}" --json 2>/dev/null)
grep -q '"id":"t-bslash01","title":"Windows path C:' <<<"${out}" \
    || fail "an undecodable quoted title must still load, read literally: ${out}"
rm -f "${TASKS}/t-bslash01.md"

# --- 25: handle_sync refuses to duplicate a handle it merely failed to fold --
#         Resolution by title is a heuristic, so "no id resolved" can mean the
#         fold missed. Proposing a handle then puts two issues on the board
#         claiming one task's state; not proposing only delays the work.
cat > "${TASKS}/t-near0001.md" <<'EOF'
---
id: t-near0001
title: "T25: Broaden the corpus — annotations/<offer_id>.json, >=6 job families"
---

## Acceptance gate
```bash
true
```
EOF
# The same title as a surface that STRIPS angle-bracketed spans rather than
# escaping them spells it, with `>=` written the other way.
cat > "${tmpdir}/issues-near.json" <<'EOF'
[{"number": 50, "state": "open", "labels": [{"name": "arsenal:task"}],
  "title": "T25: Broaden the corpus - annotations/.json, \u22656 job families"}]
EOF
out=$(python3 "${HANDLE_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-near.json" 2>/dev/null)
grep -q 't-near0001' <<<"${out}" \
    && fail "a near-identical issue title must not draw a second handle: ${out}"
err=$(python3 "${HANDLE_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-near.json" 2>&1 >/dev/null)
grep -q 'near-identical title' <<<"${err}" \
    || fail "refusing to propose must say so, not go quiet: ${err}"
grep -q '#50' <<<"${err}" || fail "the warning must name the issue to fix: ${err}"

# and a task nothing resembles is still proposed — the guard must not swallow
# the one job this script has.
grep -q 't-aaaa1111' <<<"${out}" || fail "an unrelated task must still be proposed: ${out}"
rm -f "${TASKS}/t-near0001.md" "${TASKS}/t-esc00001.md" "${TASKS}/t-uni00001.md"

# --- 26: an ambiguous loose key is proposed, and MARKED ----------------------
#         The key is deliberately lossy, so it can collide with a title that is
#         not this task's at all. One unresolved issue cannot be the handle for
#         two tasks, and holding both back means a task with no issue never gets
#         one proposed — invisible to the board, and nothing produced to notice
#         (#190). But an unattended caller that creates both puts a second issue
#         on the board for whichever one the near-match already covered (#239),
#         so the row carries the collision and the automated planner skips it.
cat > "${TASKS}/t-ambi0001.md" <<'EOF'
---
id: t-ambi0001
title: "Add A/B"
---

## Acceptance gate
```bash
true
```
EOF
cat > "${TASKS}/t-ambi0002.md" <<'EOF'
---
id: t-ambi0002
title: "Add AB"
---

## Acceptance gate
```bash
true
```
EOF
cat > "${tmpdir}/issues-ambi.json" <<'EOF'
[{"number": 60, "state": "open", "labels": [{"name": "arsenal:task"}], "title": "Add A-B"}]
EOF
out=$(python3 "${HANDLE_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-ambi.json" 2>/dev/null)
grep -q 't-ambi0001' <<<"${out}"     || fail "two tasks share the loose key, so the guard cannot say which #60 is — propose both: ${out}"
grep -q 't-ambi0002' <<<"${out}" || fail "the second colliding task must be proposed too: ${out}"
# ...and each says so, or a caller creating them unattended cannot tell them
# from a proposal nothing disputes.
python3 - "${out}" <<'AMBI' || fail "an ambiguous proposal must carry its collision: ${out}"
import json, sys
rows = [json.loads(line) for line in sys.argv[1].splitlines() if line.startswith("{")]
ambi = [r for r in rows if r["task"].startswith("t-ambi")]
assert len(ambi) == 2, ambi
assert all("#60" in (r.get("ambiguous") or "") for r in ambi), ambi
assert all(not r.get("ambiguous") for r in rows if not r["task"].startswith("t-ambi")), rows
AMBI
err=$(python3 "${HANDLE_PY}" --tasks-dir "${TASKS}" --issues "${tmpdir}/issues-ambi.json" 2>&1 >/dev/null)
grep -q 'at most one of them' <<<"${err}" \
    || fail "the collision must be reported, not only marked: ${err}"
rm -f "${TASKS}/t-ambi0002.md"

# --- 27: the all-clear cannot be printed under a warning that contradicts it -
#         `rows` is empty when every missing task was held back, so the summary
#         could assert every task has a handle two lines below naming one that
#         does not. That line gets quoted as evidence in PR bodies.
onlynear="${tmpdir}/only-near"
mkdir -p "${onlynear}"
mv "${TASKS}/t-ambi0001.md" "${onlynear}/"
err=$(python3 "${HANDLE_PY}" --tasks-dir "${onlynear}" --issues "${tmpdir}/issues-ambi.json" 2>&1 >/dev/null)
grep -q 'every task has an issue handle' <<<"${err}"     && fail "a suppressed task must not be summarised as handled: ${err}"
grep -q 'held back' <<<"${err}" || fail "the summary must count what it held back: ${err}"

# --- 28: a task ruled out by `requires:` is reported, not silently dropped.
#         The default surface profile now grants NOTHING — a session runs on one
#         surface, and an undetected one promises none — so a board made entirely
#         of gated tasks would otherwise read as an empty queue with no reason
#         given, which is indistinguishable from "all work is done".
gated="${tmpdir}/gated"
mkdir -p "${gated}"
cat > "${gated}/t-gate0001.md" <<'EOF'
---
id: t-gate0001
title: "Needs a browser"
priority: 5
touches: [—]
requires: [surface:cli]
---

## Acceptance gate
```bash
true
```
EOF
err=$(python3 "${SELECT_PY}" --tasks-dir "${gated}" </dev/null 2>&1 >/dev/null)
grep -q 'requires:' <<<"${err}" \
    || fail "a capability-gated task must say so rather than vanish: ${err}"
grep -q 'detect_surface' <<<"${err}" \
    || fail "the warning must name the fix: ${err}"
out=$(python3 "${SELECT_PY}" --tasks-dir "${gated}" --capability surface:cli </dev/null 2>/dev/null)
grep -q 't-gate0001' <<<"${out}" \
    || fail "the task must be selectable once the capability is offered: ${out}"

# --- 28b: the profile detect_surface.sh writes is read without any flag (#481).
mkdir -p "${ARSENAL_SESSION_DIR}"
printf '{"surface":"cli","capabilities":["surface:cli"]}\n' > "${ARSENAL_SESSION_DIR}/surface_profile.json"
out=$(python3 "${SELECT_PY}" --tasks-dir "${gated}" </dev/null 2>/dev/null)
grep -q 't-gate0001' <<<"${out}" \
    || fail "a capability in surface_profile.json must be offered without --capability: ${out}"
out=$(python3 "${SELECT_PY}" --tasks-dir "${gated}" --no-profile </dev/null 2>/dev/null)
grep -q 't-gate0001' <<<"${out}" && fail "--no-profile must ignore the profile: ${out}"
rm -f "${ARSENAL_SESSION_DIR}/surface_profile.json"
echo "PASS: the selector offers what the surface profile recorded"

# --- 29: the gated-task warning is scoped to what the caller asked for. Ahead
#         of the workspace and tag filters it named the whole board, so a run
#         scoped to one workspace blamed capabilities for what was really an
#         empty scope — and named a task the caller has no interest in.
cat > "${gated}/t-gate0002.md" <<'EOF'
---
id: t-gate0002
title: "Gated, and in another workspace"
priority: 5
touches: [—]
requires: [surface:cli]
workspace: BACKEND
---

## Acceptance gate
```bash
true
```
EOF
err=$(python3 "${SELECT_PY}" --tasks-dir "${gated}" --workspace FRONTEND </dev/null 2>&1 >/dev/null)
grep -q 't-gate0002' <<<"${err}" \
    && fail "a gated task outside the requested workspace must not be reported: ${err}"
err=$(python3 "${SELECT_PY}" --tasks-dir "${gated}" --workspace BACKEND </dev/null 2>&1 >/dev/null)
grep -q 't-gate0002' <<<"${err}" \
    || fail "a gated task INSIDE the requested workspace must still be reported: ${err}"
rm -f "${gated}/t-gate0002.md"

# An `arsenal-id:` label identifies the handle exactly, on a fetch that asked
# for no bodies — the fetch every session actually runs. Before it, such a board
# could only be matched on title, so renaming either side unpaired the two and
# the task was reported as having no issue at all.
SELECT_PY="${SELECT_PY}" python3 - <<'PYCHK' || fail "arsenal-id label resolution"
import importlib.util, os, sys

spec = importlib.util.spec_from_file_location("task_select", os.environ["SELECT_PY"])
ts = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ts)

titles = {"a title": "t-bytitle"}
label = {"labels": [{"name": "arsenal:task"}, {"name": "arsenal-id:t-bylabel"}], "title": "a title"}
assert ts.task_id_from_issue(label, titles=titles) == "t-bylabel", "label must win over title"
assert ts.task_id_from_issue(label) == "t-bylabel", "label must resolve with no titles index"

# Exact beats exact in the order they are cheap to have, and the two only
# disagree when somebody stamped the wrong one.
both = {"labels": ["arsenal-id:t-bylabel"], "body": "`arsenal-task: t-bybody`"}
assert ts.task_id_from_issue(both) == "t-bylabel", "label must win over the body marker"

# Two id labels is one issue claiming to handle two tasks. Guessing would
# attribute one task's state to another; falling through to the body does not.
two = {"labels": ["arsenal-id:t-one", "arsenal-id:t-two"], "body": "`arsenal-task: t-bybody`"}
assert ts.task_id_from_issue(two) == "t-bybody", "two id labels must not resolve to either"

assert ts.task_id_from_issue({"labels": ["arsenal-id:"]}) is None, "an empty id is not an id"
PYCHK
echo "PASS: an arsenal-id label resolves a handle with no body and a drifted title"

# --- an inherited, never-closing stdin does not hang the selector ------------
#     `--state` used to be inferred: `not sys.stdin.isatty()` then
#     `sys.stdin.read()`. "Not a terminal" is not "data is waiting" — an open
#     pipe whose writer never closes blocks forever, and that is exactly what a
#     harness hands a subprocess whose stdin it inherited. This runs on the
#     session-start path, so the failure was a session that never started, with
#     nothing on any stream to say why. `make test` reproduced it.
fifo="${tmpdir}/never-closes"
mkfifo "${fifo}"
( sleep 20 > "${fifo}" & ) 2>/dev/null
# Stock macOS has no `timeout`; perl's alarm is the portable stand-in (exit 142).
perl -e 'alarm shift; exec @ARGV' 10 python3 "${SELECT_PY}" --tasks-dir "${TASKS}" < "${fifo}" >/dev/null 2>&1 \
    && code=0 || code=$?
rm -f "${fifo}"
[[ ${code} -ne 124 && ${code} -ne 142 ]] \
    || fail "task_select.py hung on an inherited stdin that never closes"
echo "PASS: an inherited stdin that never closes does not hang the selector"

# ...and `-` still means stdin, the spelling issue_for_task.py already uses.
out=$(echo '{"t-aaaa1111":"done"}' | python3 "${SELECT_PY}" --state - --tasks-dir "${TASKS}" --state - --all 2>&1)
grep -q '"state":"done"' <<<"${out}" \
    || fail "--state - must still read the state from stdin: ${out}"
echo "PASS: --state - reads stdin explicitly"

# ...and nothing in the repo relies on the implicit spelling any more. Three
# test files did, which is how the hang stayed invisible: they all ran under a
# harness whose stdin happened to close.
implicit=$(grep -rn "| *python3 [^|]*task_select\.py\|{SELECT_PY}" \
    --include="*.sh" --include="*.md" "${SCRIPT_DIR}/../../.." 2>/dev/null \
    | grep "| *python3" | grep -v -- "--state" || true)
[[ -z "${implicit}" ]] \
    || fail "these pipe state into task_select.py without \`--state -\`, which reads nothing now:
${implicit}"
echo "PASS: no caller relies on the implicit stdin spelling"

# --- label: derived for display, explicit when the file has one ---------------
LT="${tmpdir}/ltasks"
mkdir -p "${LT}"
printf -- '---\nid: t-lab00001\ntitle: "Make the release workflow tag only on green CI"\nlabel: tag only green CI\n---\n' > "${LT}/a.md"
printf -- '---\nid: t-lab00002\ntitle: "Extract the surface probe into its own script"\npriority: -1\n---\n' > "${LT}/b.md"
out=$(python3 "${SELECT_PY}" --all --state - --tasks-dir "${LT}" <<<'{}' 2>/dev/null)
grep -q '"display":"tag only green CI (t-lab00001)"' <<<"${out}" || fail "explicit label missing from display: ${out}"
grep -q '"display":"Extract the surface probe into\\u2026 (t-lab00002)"' <<<"${out}" || fail "fallback label wrong: ${out}"
echo "PASS: tasks carry a display label (explicit or truncated title)"

# --- touches: overlapping tasks never share a batch or run beside a claim ------
TT="${tmpdir}/ttasks"
mkdir -p "${TT}"
printf -- '---\nid: t-tch00001\ntitle: "A"\npriority: 9\ntouches: [src/registry.py, docs/]\n---\n' > "${TT}/a.md"
printf -- '---\nid: t-tch00002\ntitle: "B"\npriority: 8\ntouches: [`src/registry.py`]\n---\n' > "${TT}/b.md"
printf -- '---\nid: t-tch00003\ntitle: "C"\npriority: 7\ntouches: [docs/guide/*.md]\n---\n' > "${TT}/c.md"
printf -- '---\nid: t-tch00004\ntitle: "D"\npriority: 6\ntouches: [src/other.py]\n---\n' > "${TT}/d.md"
printf -- '---\nid: t-tch00005\ntitle: "E"\npriority: 5\ntouches: [—]\n---\n' > "${TT}/e.md"
printf -- '---\nid: t-tch00006\ntitle: "F"\npriority: 4\ntouches: [—]\n---\n' > "${TT}/f.md"
out=$(python3 "${SELECT_PY}" --state - --tasks-dir "${TT}" --max 6 --no-isolation-clamp <<<'{}' 2>&1)
ids=$(grep -o '"id":"t-tch0000[0-9]"' <<<"${out}" | tr '\n' ' ')
[[ "${ids}" == '"id":"t-tch00001" "id":"t-tch00004" "id":"t-tch00005" "id":"t-tch00006" ' ]] \
    || fail "same file, a dir and a glob inside it must not share a batch; got ${ids}"
grep -q 't-tch00002: touches src/registry.py, as t-tch00001 does' <<<"${out}" \
    || fail "a held-back task must say which task holds its file: ${out}"
echo "PASS: tasks whose touches overlap (file, directory, glob) are not batched together"

out=$(python3 "${SELECT_PY}" --state - --tasks-dir "${TT}" <<<'{"t-tch00001":"claimed"}' 2>&1)
grep -q '"id":"t-tch00004"' <<<"${out}" \
    || fail "a task overlapping a claimed one must yield to the next free task: ${out}"
echo "PASS: a task overlapping claimed work waits; a free task goes instead"

UT="${tmpdir}/utasks"
mkdir -p "${UT}"
printf -- '---\nid: t-und00001\ntitle: "U"\npriority: 9\n---\n' > "${UT}/u.md"
printf -- '---\nid: t-und00002\ntitle: "V"\npriority: 8\ntouches: [src/a.py]\n---\n' > "${UT}/v.md"
printf -- '---\nid: t-und00003\ntitle: "W"\npriority: 7\ntouches: [—]\n---\n' > "${UT}/w.md"
out=$(python3 "${SELECT_PY}" --state - --tasks-dir "${UT}" --max 3 --no-isolation-clamp <<<'{}' 2>&1)
ids=$(grep -o '"id":"t-und0000[0-9]"' <<<"${out}" | tr '\n' ' ')
[[ "${ids}" == '"id":"t-und00001" "id":"t-und00003" ' ]] \
    || fail "a task with no touches: must not run beside one that edits files; got ${ids}"
grep -q 't-und00002: held back beside t-und00001 — a task with no `touches:`' <<<"${out}" \
    || fail "the hold-back must say touches: is missing: ${out}"
out=$(python3 "${SELECT_PY}" --state - --tasks-dir "${UT}" <<<'{"t-und00001":"claimed"}' 2>&1)
grep -q '"id":"t-und00003"' <<<"${out}" && ! grep -q '"id":"t-und00002"' <<<"${out}" \
    || fail "a claimed task with no touches: must hold every file: ${out}"
echo "PASS: a task with no touches: holds the whole repo; touches: [—] holds nothing"

echo "PASS: task_select_test — all gates passed"
