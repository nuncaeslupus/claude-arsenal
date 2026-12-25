#!/usr/bin/env bash
# queue_hooks_test.sh — the queue transitions GitHub performs without a session.
#
# Every case runs the planner (`--dry-run`), never the API: deciding what a
# closed PR means for the board is the part that can be wrong, and it is pure.
# Exit: 0 on PASS, 1 on FAIL.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOKS="${SCRIPT_DIR}/../skills/init/assets/scripts/queue_hooks.py"
STATUS="${SCRIPT_DIR}/../skills/init/assets/scripts/query_status.py"

[[ -f "${HOOKS}" ]] || { echo "FAIL: queue_hooks.py not found" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
tasks="${tmp}/tasks"
mkdir -p "${tasks}/_history"

fail() { echo "FAIL: $*" >&2; exit 1; }

write_task() {  # write_task <id> <dir>
    cat > "$2/$1.md" <<MD
---
id: $1
title: "Task $1"
priority: 5
---

## Acceptance gate
\`\`\`bash
true
\`\`\`
MD
}
write_task t-aaaa1111 "${tasks}"
write_task t-bbbb2222 "${tasks}"

cat > "${tmp}/issues.json" <<'JSON'
[
  {"number": 10, "state": "open", "updated_at": "2026-01-01T00:00:00Z",
   "labels": [{"name": "arsenal:task"}, {"name": "arsenal:claimed"}],
   "body": "`arsenal-task: t-aaaa1111`"},
  {"number": 11, "state": "open", "updated_at": "2026-06-01T00:00:00Z",
   "labels": [{"name": "arsenal:task"}, {"name": "arsenal:claimed"}],
   "body": "`arsenal-task: t-bbbb2222`"}
]
JSON

pr_event() {  # pr_event <head-ref> <merged true|false> > file
    cat <<JSON
{"repository": {"default_branch": "main"},
 "pull_request": {"number": 5, "html_url": "https://example/pull/5",
  "merged": $2, "body": "", "head": {"ref": "$1"}, "base": {"ref": "main"}}}
JSON
}

# Gate 1: a merged task PR whose keyword never fired still closes the task.
# Without this the work lands and the board keeps the task claimed forever —
# the exact failure the queue's `Closes #N` mechanism is supposed to prevent,
# and the one that silently does nothing when the keyword is missing.
pr_event "arsenal/t-aaaa1111-do-the-thing" true > "${tmp}/event.json"
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --event "${tmp}/event.json" --dry-run)
echo "${plan}" | grep >/dev/null '"kind":"close-issue"' || fail "merged PR did not plan to close its issue: ${plan}"
echo "${plan}" | grep >/dev/null '"issue":10' || fail "closed the wrong issue: ${plan}"
echo "${plan}" | grep >/dev/null '"kind":"archive-task"' || fail "merged PR did not plan to archive its task file: ${plan}"
echo "PASS: a merged task PR closes and archives its task"

# Gate 1b: a merge into a NON-default branch completes nothing. A stacked PR
# targets the previous branch in the stack, so its work has not landed yet —
# GitHub's own `Closes` keyword has this rule, and a backstop looser than the
# mechanism it backs up would quietly undo it.
cat > "${tmp}/event.json" <<'JSON'
{"repository": {"default_branch": "main"},
 "pull_request": {"number": 6, "html_url": "https://example/pull/6", "merged": true,
   "body": "", "head": {"ref": "arsenal/t-aaaa1111-do-the-thing"},
   "base": {"ref": "arsenal/t-bbbb2222-earlier-task"}}}
JSON
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --event "${tmp}/event.json" --dry-run)
if echo "${plan}" | grep -E >/dev/null '"kind":"(close-issue|archive-task)"'; then
    fail "a stacked merge completed the task before it reached the default branch: ${plan}"
fi
echo "${plan}" | grep >/dev/null '"kind":"note"' || fail "stacked merge should plan a note: ${plan}"
echo "PASS: a merge into a non-default branch completes nothing"

# Gate 2: a PR closed WITHOUT merging releases the claim. The task is not done,
# so leaving the label on would hide it from every future selector.
pr_event "arsenal/t-aaaa1111-do-the-thing" false > "${tmp}/event.json"
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --event "${tmp}/event.json" --dry-run)
echo "${plan}" | grep >/dev/null '"kind":"release-claim"' || fail "abandoned PR did not release the claim: ${plan}"
if echo "${plan}" | grep >/dev/null '"kind":"close-issue"'; then fail "abandoned PR must not close the task: ${plan}"; fi
echo "PASS: a PR closed without merging releases the claim"

# Gate 3: a PR on a non-task branch is left entirely alone.
pr_event "feat/unrelated-work" true > "${tmp}/event.json"
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --event "${tmp}/event.json" --dry-run)
echo "${plan}" | grep >/dev/null '"kind":"note"' || fail "non-task PR should plan only a note: ${plan}"
if echo "${plan}" | grep -E >/dev/null '"kind":"(close-issue|release-claim)"'; then fail "non-task PR touched the queue: ${plan}"; fi
echo "PASS: a PR outside arsenal/ never touches the queue"

# Gate 4: branch matching prefers the longest task id, so a short id cannot
# swallow a branch belonging to a longer one whose name starts the same way.
write_task t-aaaa "${tasks}"
cat > "${tmp}/issues-prefix.json" <<'JSON'
[
  {"number": 10, "state": "open", "labels": [{"name": "arsenal:task"}],
   "body": "`arsenal-task: t-aaaa1111`"},
  {"number": 12, "state": "open", "labels": [{"name": "arsenal:task"}],
   "body": "`arsenal-task: t-aaaa`"}
]
JSON
pr_event "arsenal/t-aaaa1111-do-the-thing" true > "${tmp}/event.json"
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues-prefix.json" \
        --event "${tmp}/event.json" --dry-run)
echo "${plan}" | grep >/dev/null '"issue":10' || fail "prefix collision addressed the wrong task: ${plan}"
rm "${tasks}/t-aaaa.md"
echo "PASS: the longest matching task id wins a branch-name collision"

# Gate 5: a stale claim with no open PR is released; a fresh one, or one with a
# live PR behind it, is left alone. Age alone must never release work in flight.
cat > "${tmp}/prs.json" <<'JSON'
[{"head": {"ref": "arsenal/t-bbbb2222-still-working"}}]
JSON
plan=$(python3 "${HOOKS}" sweep-claims --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --prs "${tmp}/prs.json" --now "2026-06-02T00:00:00Z" --max-age-hours 24 --dry-run)
echo "${plan}" | grep >/dev/null '"issue":10' || fail "stale claim on #10 was not released: ${plan}"
if echo "${plan}" | grep >/dev/null '"issue":11'; then fail "claim with an open PR must not be released: ${plan}"; fi
echo "PASS: stale claims are released, claims with open PRs are not"

# Gate 5b: a hand-opened PR names its task in the body, not the branch — that is
# just as live, and releasing it hands the task to a second session.
cat > "${tmp}/prs-body.json" <<'JSON'
[{"head": {"ref": "fix-thing"}, "body": "`arsenal-task: t-aaaa1111`"}]
JSON
plan=$(python3 "${HOOKS}" sweep-claims --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --prs "${tmp}/prs-body.json" --now "2026-06-02T00:00:00Z" --max-age-hours 24 --dry-run)
if echo "${plan}" | grep >/dev/null '"issue":10'; then fail "a claim whose PR names it in the body was released: ${plan}"; fi
echo "PASS: a PR naming its task by body marker keeps the claim"

# Gate 6: a task file with no issue gets a handle planned; one already handled
# does not. This is what stops a new session from opening with queue chores.
write_task t-cccc3333 "${tasks}"
plan=$(python3 "${HOOKS}" sync-handles --tasks-dir "${tasks}" --issues "${tmp}/issues.json" --dry-run)
echo "${plan}" | grep >/dev/null '"task":"t-cccc3333"' || fail "missing handle was not planned: ${plan}"
if echo "${plan}" | grep '"kind":"create-issue"' | grep >/dev/null '"task":"t-aaaa1111"'; then
    fail "already-handled task proposed again: ${plan}"
fi
echo "${plan}" | grep >/dev/null '"labels":\["arsenal:task","arsenal-id:t-cccc3333"\]' \
    || fail "a new handle must carry its id label: ${plan}"
echo "PASS: only task files without an issue get a handle"

# Gate 6b: the migration. An issue that resolves by its BODY marker but carries
# no `arsenal-id:` label gets one stamped, so the pairing stops depending on a
# title the moment anything renames either side. An issue that already has the
# label is left alone — this runs on every push, so a plan that re-stamps is a
# plan that never converges.
echo "${plan}" | grep >/dev/null '"issue":10,"kind":"stamp-id","task":"t-aaaa1111"' \
    || fail "a handle with no id label was not stamped: ${plan}"
cat > "${tmp}/issues-stamped.json" <<'JSON'
[
  {"number": 10, "state": "open", "updated_at": "2026-01-01T00:00:00Z",
   "labels": [{"name": "arsenal:task"}, {"name": "arsenal-id:t-aaaa1111"}],
   "body": "`arsenal-task: t-aaaa1111`"}
]
JSON
plan=$(python3 "${HOOKS}" sync-handles --tasks-dir "${tasks}" --issues "${tmp}/issues-stamped.json" --dry-run)
if echo "${plan}" | grep >/dev/null '"kind":"stamp-id"'; then fail "a stamped handle was stamped again: ${plan}"; fi
echo "PASS: a body-marked handle is stamped with its id label exactly once"

# Gate 6c: a task whose id label alone identifies its issue — no body at all,
# which is what the session-start fetch actually returns — is not proposed a
# second handle. This is the whole point of the label: before it, the fetch that
# every session runs could only match on title, and a rename reported the task
# as having no issue, which is the sentence a caller opens a duplicate for.
cat > "${tmp}/issues-bodyless.json" <<'JSON'
[
  {"number": 10, "state": "open",
   "labels": [{"name": "arsenal:task"}, {"name": "arsenal-id:t-aaaa1111"}],
   "title": "a title nobody kept in sync"}
]
JSON
plan=$(python3 "${HOOKS}" sync-handles --tasks-dir "${tasks}" --issues "${tmp}/issues-bodyless.json" --dry-run)
if echo "${plan}" | grep '"kind":"create-issue"' | grep >/dev/null '"task":"t-aaaa1111"'; then
    fail "a retitled, body-less handle was duplicated: ${plan}"
fi
echo "PASS: an id label pairs a handle to its task with no body and a drifted title"

# Gate 6d: claim refs of finished tasks are pruned; a live task's ref is the
# lock and is never touched. The prune runs in Actions because the surface that
# needs it most — a web-only session — is refused every ref write by its proxy.
write_task t-eeee5555 "${tasks}/_history"
printf '%s\n' "$(sed 's/^priority: 5$/priority: 5\nstatus: merged/' "${tasks}/_history/t-eeee5555.md")" \
    > "${tasks}/_history/t-eeee5555.md"
cat > "${tmp}/refs.json" <<'JSON'
[
  {"ref": "refs/heads/arsenal/claims/t-eeee5555"},
  {"ref": "refs/heads/arsenal/claims/t-eeee5555.a3"},
  {"ref": "refs/heads/arsenal/claims/t-aaaa1111"},
  {"ref": "refs/heads/feature/unrelated"}
]
JSON
plan=$(python3 "${HOOKS}" prune-claims --tasks-dir "${tasks}" --refs "${tmp}/refs.json" --dry-run)
echo "${plan}" | grep >/dev/null '"ref":"refs/heads/arsenal/claims/t-eeee5555"' \
    || fail "a merged task's claim ref was not pruned: ${plan}"
echo "${plan}" | grep >/dev/null '"ref":"refs/heads/arsenal/claims/t-eeee5555.a3"' \
    || fail "a retry attempt ref belongs to the same task and must be pruned too: ${plan}"
if echo "${plan}" | grep >/dev/null 't-aaaa1111'; then fail "a live task's claim is the lock: ${plan}"; fi
if echo "${plan}" | grep >/dev/null 'feature/unrelated'; then fail "prune reached outside the claim prefix: ${plan}"; fi
echo "PASS: finished tasks lose their claim refs, live ones keep theirs"

# Gate 7: query_status reports completion drift in both directions. Merging is
# meant to be the single act that finishes a task; when only half of it
# happened, that has to fail a check rather than wait to be discovered.
drift="${tmp}/drift"
mkdir -p "${drift}/_history"
write_task t-dddd4444 "${drift}/_history"
printf '%s\n' "$(sed 's/^priority: 5$/priority: 5\nstatus: merged/' "${drift}/_history/t-dddd4444.md")" \
    > "${drift}/_history/t-dddd4444.md"
write_task t-eeee5555 "${drift}"
# #554: already archived, just written before `status:` was required.
write_task t-ffff6666 "${drift}/_history"
cat > "${tmp}/drift-issues.json" <<'JSON'
[
  {"number": 22, "state": "closed", "state_reason": "completed",
   "labels": [{"name": "arsenal:task"}], "body": "`arsenal-task: t-ffff6666`"},
  {"number": 20, "state": "open", "labels": [{"name": "arsenal:task"}],
   "body": "`arsenal-task: t-dddd4444`"},
  {"number": 21, "state": "closed", "state_reason": "completed",
   "labels": [{"name": "arsenal:task"}], "body": "`arsenal-task: t-eeee5555`"}
]
JSON
if out=$(python3 "${STATUS}" --tasks-dir "${drift}" --issues "${tmp}/drift-issues.json" \
         --fail-on-problems 2>&1); then
    fail "query_status should fail on completion drift, exited 0: ${out}"
fi
echo "${out}" | grep >/dev/null "archived as merged but #20 is still open" \
    || fail "merged-but-issue-open drift not reported: ${out}"
echo "${out}" | grep >/dev/null "#21 is closed as completed but the task file is still live" \
    || fail "closed-but-not-archived drift not reported: ${out}"
echo "${out}" | grep >/dev/null "#22 is closed as completed but its archived file has no \`status:\` — add \`status: merged\`" \
    || fail "#554: an archived file missing status: must not be told to move to _history/: ${out}"
# --fix stamps the archived file instead of reporting it, and only that one.
python3 "${STATUS}" --tasks-dir "${drift}" --issues "${tmp}/drift-issues.json" --fix \
    >/dev/null 2>&1
grep -q '^status: merged$' "${drift}/_history/t-ffff6666.md" \
    || fail "--fix did not stamp status: merged on the archived file"
grep -q '^status:' "${drift}/t-eeee5555.md" \
    && fail "--fix must not touch a live task file"
out=$(python3 "${STATUS}" --tasks-dir "${drift}" --issues "${tmp}/drift-issues.json" 2>&1)
echo "${out}" | grep -q 't-ffff6666' && fail "after --fix t-ffff6666 still reported: ${out}"
echo "PASS: query_status fails on a task and its issue disagreeing"

# Gate 8: `create-issue` reaches the API. It is the one action with no issue
# number — it is what creates one — so a guard that validated the number before
# dispatching by kind made the whole branch unreachable and `sync-handles` could
# plan a handle it would never open. Dry-run coverage cannot see that, so this
# drives apply_action against a stub API.
python3 - "${HOOKS}" <<'PY' || fail "create-issue does not reach the API"
import importlib.util
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location("queue_hooks", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
sys.path.insert(0, str(Path(sys.argv[1]).parent))
spec.loader.exec_module(mod)

calls = []


class StubApi:
    repo = "o/r"

    def request(self, method, path, body=None):
        calls.append((method, path, body))
        return {"number": 99}


ok = mod.apply_action(
    {"kind": "create-issue", "task": "t-x", "title": "T", "body": "b", "labels": ["arsenal:task"]},
    StubApi(),
    tasks_dir=Path("."),
)
assert ok, "apply_action rejected a create-issue action"
assert any(m == "POST" and p.endswith("/issues") for m, p, _ in calls), calls

# And an action that genuinely needs a number is still refused without one.
assert not mod.apply_action({"kind": "close-issue", "task": "t-x", "comment": "c"},
                            StubApi(), tasks_dir=Path("."))

# prune-claims' delete addresses the git refs endpoint with the full ref.
# `git/heads/...` (the ref with `refs/` stripped) is a 404 on GitHub, so every
# prune failed and finished claim refs piled up.
calls.clear()
assert mod.apply_action(
    {"kind": "delete-ref", "ref": "refs/heads/arsenal/claims/t-x", "task": "t-x"},
    StubApi(), tasks_dir=Path("."),
)
assert calls == [("DELETE", "/repos/o/r/git/refs/heads/arsenal/claims/t-x", None)], calls
PY
echo "PASS: create-issue reaches the API; close-issue without a number does not"
echo "PASS: delete-ref DELETEs /git/refs/heads/<claim>"

# Gate 8b (#239): the unattended planner does not CREATE an ambiguous handle.
# Two task files folding to one unresolved issue's loose title means that issue
# is the handle for at most one of them, and this caller has nobody to ask. It
# reports the collision and creates nothing; a session reading the same rows can
# still weigh it.
ambi="${tmp}/ambi"
mkdir -p "${ambi}"
for _pair in "t-ambi0001:Add A/B" "t-ambi0002:Add AB" "t-solo0001:Something else"; do
    cat > "${ambi}/${_pair%%:*}.md" <<MD
---
id: ${_pair%%:*}
title: "${_pair#*:}"
priority: 5
---

## Acceptance gate
\`\`\`bash
true
\`\`\`
MD
done
cat > "${tmp}/issues-ambi.json" <<'JSON'
[{"number": 60, "state": "open", "labels": [{"name": "arsenal:task"}], "title": "Add A-B"}]
JSON
python3 - "${HOOKS}" "${ambi}" "${tmp}/issues-ambi.json" <<'AMBI' || fail "ambiguous handles must be reported, not created"
import importlib.util, json, sys
from pathlib import Path

spec = importlib.util.spec_from_file_location("queue_hooks", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
sys.path.insert(0, str(Path(sys.argv[1]).parent))
spec.loader.exec_module(mod)

tasks, _ = mod.load_tasks(Path(sys.argv[2]))
issues = json.loads(Path(sys.argv[3]).read_text())
actions = mod.plan_sync_handles(tasks, issues)
created = {a["task"] for a in actions if a["kind"] == "create-issue"}
notes = " ".join(a["message"] for a in actions if a["kind"] == "note")
assert created == {"t-solo0001"}, created
assert "t-ambi0001" in notes and "t-ambi0002" in notes, notes
assert "#60" in notes, notes
AMBI
echo "PASS: an ambiguous handle is reported by the unattended planner, never created"

# Gate 9 (#146): a board carrying both priority conventions is reported. Neither
# scale is wrong alone; the mix is, because a rank scale's floor sits above the
# size scale's ceiling, so every rank-encoded task outranks every sized one
# regardless of intent and dispatch order comes to reflect authorship date.
mixed="${tmp}/mixed"
mkdir -p "${mixed}"
write_task t-size1 "${mixed}"
write_task t-rank1 "${mixed}"
sed -i.bak 's/^priority: 5$/priority: 95/' "${mixed}/t-rank1.md" && rm -f "${mixed}"/*.bak
out=$(python3 "${STATUS}" --tasks-dir "${mixed}" 2>&1 >/dev/null)
echo "${out}" | grep >/dev/null "mixed-priority-convention" || fail "a mixed board was not reported: ${out}"
# A board on one scale throughout stays clean — the finding is about the mix.
sed -i.bak 's/^priority: 95$/priority: 10/' "${mixed}/t-rank1.md" && rm -f "${mixed}"/*.bak
out=$(python3 "${STATUS}" --tasks-dir "${mixed}" 2>&1 >/dev/null)
if echo "${out}" | grep >/dev/null "mixed-priority-convention"; then
    fail "a single-convention board must not be reported: ${out}"
fi
echo "PASS: a board mixing size and rank priorities is reported; one scale is not"

# Gate 10 (#171): --json exposes the DERIVED terminal state, so a host's gate
# verifier stops reading the payload's `status:` and being wrong about every
# task whose issue closed without the file being stamped. Terminality is the
# union: either source saying finished is a fact.
derived="${tmp}/derived"
mkdir -p "${derived}/_history"
write_task t-arch "${derived}/_history"
printf -- '---\nid: t-arch\ntitle: "archived"\npriority: 5\nstatus: merged\n---\n\n```bash\ntrue\n```\n' \
    > "${derived}/_history/t-arch.md"
write_task t-live "${derived}"
cat > "${tmp}/derived-issues.json" <<'JSON'
[{"number":30,"state":"open","body":"`arsenal-task: t-arch`"},
 {"number":31,"state":"closed","state_reason":"completed","body":"`arsenal-task: t-live`"}]
JSON
rows=$(python3 "${STATUS}" --tasks-dir "${derived}" --issues "${tmp}/derived-issues.json" --json 2>/dev/null)
echo "${rows}" | grep >/dev/null '"id":"t-arch".*"terminal":true' \
    || fail "a file-archived task must read terminal even with an open issue: ${rows}"
echo "${rows}" | grep >/dev/null '"id":"t-live".*"terminal":true' \
    || fail "a task whose issue closed as completed must read terminal without a status: field: ${rows}"
echo "${rows}" | grep >/dev/null '"issue":31' || fail "--json should carry the issue number: ${rows}"
echo "PASS: --json reports terminality derived from either the issue or the file"

# Gate 12: the unattended caller surfaces what it held back. `missing_handles`
# takes a warnings list, and this planner passed none — so in the scheduled
# `sync-handles` job a task held back as a near-match produced no action, no
# diagnostic, and a "nothing to do" summary. The warning existed and was
# reachable only from the interactive path, where somebody is already watching.
near="${tmp}/near"
mkdir -p "${near}"
cat > "${near}/t-9999aaaa.md" <<'MD'
---
id: t-9999aaaa
title: "Broaden the corpus — annotations/<offer_id>.json, >=6 job families"
priority: 5
---

## Acceptance gate
```bash
true
```
MD
cat > "${tmp}/near-issues.json" <<'JSON'
[{"number": 70, "state": "open", "labels": [{"name": "arsenal:task"}],
  "title": "Broaden the corpus - annotations/.json, \u22656 job families"}]
JSON
plan=$(python3 "${HOOKS}" sync-handles --tasks-dir "${near}" --issues "${tmp}/near-issues.json" --dry-run)
if echo "${plan}" | grep >/dev/null '"task":"t-9999aaaa"'; then
    fail "a near-match must still not draw a second handle: ${plan}"
fi
echo "${plan}" | grep >/dev/null '"kind":"note"' \
    || fail "holding a task back unattended must produce a note, not silence: ${plan}"
echo "${plan}" | grep >/dev/null '#70' || fail "the note must name the issue to fix: ${plan}"
echo "PASS: a suppressed handle is reported by the unattended planner"

# --- a fork PR decides nothing about this queue (#265, #302) ----------------
# The workflow calling this runs on a closed PR with `issues: write`,
# and task identity comes from `head.ref` and the PR body — both of which a fork
# author writes. Without a head-repo check, a fork PR closed without merging
# reaches `release-claim` and strips a claim another session legitimately holds.
# An `arsenal/*` head ref proves nothing: fork authors name their own branches.
cat > "${tmp}/fork-event.json" <<'JSON'
{"repository": {"default_branch": "main", "full_name": "owner/repo"},
 "pull_request": {"number": 7, "html_url": "https://example/pull/7", "merged": false,
   "body": "`arsenal-task: t-aaaa1111`",
   "head": {"ref": "arsenal/t-aaaa1111-do-the-thing",
            "repo": {"full_name": "attacker/repo"}},
   "base": {"ref": "main", "repo": {"full_name": "owner/repo"}}}}
JSON
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --event "${tmp}/fork-event.json" --dry-run)
if echo "${plan}" | grep -E >/dev/null '"kind":"(release-claim|close-issue|archive-task)"'; then
    fail "a FORK PR reached a queue mutation: ${plan}"
fi
echo "${plan}" | grep >/dev/null 'opened from fork' || fail "the fork refusal does not say why: ${plan}"

# ...and the same PR from the repo itself still works, so the check is a fork
# check and not a blanket refusal.
cat > "${tmp}/same-event.json" <<'JSON'
{"repository": {"default_branch": "main", "full_name": "owner/repo"},
 "pull_request": {"number": 8, "html_url": "https://example/pull/8", "merged": false,
   "body": "", "head": {"ref": "arsenal/t-aaaa1111-do-the-thing",
            "repo": {"full_name": "owner/repo"}},
   "base": {"ref": "main", "repo": {"full_name": "owner/repo"}}}}
JSON
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --event "${tmp}/same-event.json" --dry-run)
echo "${plan}" | grep >/dev/null '"kind":"release-claim"' \
    || fail "a same-repo PR must still release its claim: ${plan}"
# A deleted or newly-private fork is sent as `head.repo: null`, which is not
# proof of a same-repo PR — it is the same fork with its provenance missing. A
# check keyed on the head repo being *present* fails open on exactly the payload
# an attacker can produce on demand by deleting their fork after opening the PR.
cat > "${tmp}/gone-fork-event.json" <<'JSON'
{"repository": {"default_branch": "main", "full_name": "owner/repo"},
 "pull_request": {"number": 9, "html_url": "https://example/pull/9", "merged": false,
   "body": "`arsenal-task: t-aaaa1111`",
   "head": {"ref": "arsenal/t-aaaa1111-do-the-thing", "repo": null},
   "base": {"ref": "main", "repo": {"full_name": "owner/repo"}}}}
JSON
plan=$(python3 "${HOOKS}" pr-closed --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
        --event "${tmp}/gone-fork-event.json" --dry-run)
if echo "${plan}" | grep -E >/dev/null '"kind":"(release-claim|close-issue|archive-task)"'; then
    fail "a fork PR with a deleted head repo reached a queue mutation: ${plan}"
fi

echo "PASS: a fork PR cannot close or release a task; a same-repo PR still can"

# --- the closing keyword must name THIS task's issue (#302, #265) -----------
# Accepting any `Closes #N` let a task PR pass the guard while pointing at an
# unrelated issue: that issue closed on merge and the task's own one stayed open
# and claimed — the drift the guard exists to prevent, with a green check on it.
guard() {  # guard <body> <commits-json> -> prints verdict, returns exit code
    cat > "${tmp}/guard-event.json" <<JSON
{"repository": {"default_branch": "main", "full_name": "owner/repo"},
 "pull_request": {"number": 9, "html_url": "https://example/pull/9",
   "body": $(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"),
   "head": {"ref": "arsenal/t-aaaa1111-do-the-thing",
            "repo": {"full_name": "owner/repo"}},
   "base": {"ref": "main", "repo": {"full_name": "owner/repo"}}}}
JSON
    printf '%s' "$2" > "${tmp}/guard-commits.json"
    python3 "${HOOKS}" keyword-guard --tasks-dir "${tasks}" \
        --issues "${tmp}/issues.json" --event "${tmp}/guard-event.json" \
        --commits "${tmp}/guard-commits.json" 2>&1
}

guard "Closes #10" '[]' >/dev/null || fail "a PR closing its own issue (#10) must pass"
out=$(guard "Closes #99" '[]') && fail "a PR closing an UNRELATED issue must not pass: ${out}"
grep -q '#10' <<<"${out}" || fail "the refusal must name the right issue: ${out}"
grep -q '#99' <<<"${out}" || fail "the refusal must name what was referenced instead: ${out}"

# GitHub's own colon form. Requiring whitespace failed a PR that would have
# closed the issue correctly — the guard refusing a correct PR, which is the
# expensive direction: it stops work that was right.
guard "Closes: #10" '[]' >/dev/null || fail "GitHub's 'Closes: #N' colon form must pass the guard"
guard "closes:#10" '[]' >/dev/null || fail "'closes:#N' must pass the guard"
out=$(guard "Closes#10" '[]') && fail "'Closes#N' closes nothing on GitHub and must not pass"

out=$(guard "no keyword here" '[]') && fail "a PR with no closing keyword must not pass"
grep -q 'Closes #10' <<<"${out}" || fail "the refusal must say what to add: ${out}"

# A stacked PR carries its keyword in a commit message rather than the body.
guard "" '["chore: wip", "feat: the thing\n\nCloses #10"]' >/dev/null \
    || fail "a keyword in a commit message must satisfy the guard"

# A branch that is not a known task is not this guard's business.
cat > "${tmp}/guard-event.json" <<'JSON'
{"repository": {"default_branch": "main", "full_name": "owner/repo"},
 "pull_request": {"number": 9, "html_url": "https://example/pull/9", "body": "",
   "head": {"ref": "arsenal/not-a-task", "repo": {"full_name": "owner/repo"}},
   "base": {"ref": "main", "repo": {"full_name": "owner/repo"}}}}
JSON
echo '[]' > "${tmp}/guard-commits.json"
python3 "${HOOKS}" keyword-guard --tasks-dir "${tasks}" --issues "${tmp}/issues.json" \
    --event "${tmp}/guard-event.json" --commits "${tmp}/guard-commits.json" >/dev/null 2>&1 \
    || fail "an unknown branch must pass the guard, not fail it"
echo "PASS: the closing keyword must name the task's own issue"

# Gate 13: a listing of EXACTLY 1,000 records is whole, not truncated. Ten full
# pages is what 1,001 records looks like and equally what 1,000 looks like, so
# inferring truncation from a full tenth page declared a complete board partial —
# and `_refuse_on_truncation` then refused sync-handles and sweep-claims on it.
# Page 11 is the only thing that tells the two apart.
out=$(HOOKS="${HOOKS}" python3 - <<'PY' 2>&1
import importlib.util, os, sys

spec = importlib.util.spec_from_file_location("queue_hooks", os.environ["HOOKS"])
mod = importlib.util.module_from_spec(spec)
sys.modules["queue_hooks"] = mod
spec.loader.exec_module(mod)
assert mod.Api.MAX_PAGES >= 100, "the listing cap is back to a size real boards reach (#767)"
mod.Api.MAX_PAGES = 10  # the probe logic, at a size the fake pages cover


def api_returning(total):
    api = mod.Api.__new__(mod.Api)
    api.repo, api.token, api.truncated = "o/r", "t", False
    pages = {}
    for page in range(1, 13):
        lo, hi = (page - 1) * 100, page * 100
        pages[page] = [{"number": n} for n in range(lo, min(hi, total))]
    api.request = lambda method, path, data=None: pages.get(
        int(path.rsplit("page=", 1)[1]), []
    )
    return api


exact = api_returning(1000)
rows = exact.paginate("/x")
print(f"exact1000 count={len(rows)} truncated={exact.truncated}")

over = api_returning(1200)
rows = over.paginate("/x")
print(f"over1000 count={len(rows)} truncated={over.truncated}")
PY
)
grep -q "exact1000 count=1000 truncated=False" <<<"${out}" \
    || fail "exactly 1,000 records must not be reported as truncated: ${out}"
grep -q "over1000 count=1000 truncated=True" <<<"${out}" \
    || fail "more than 1,000 records must still be reported as truncated: ${out}"
echo "PASS: truncation is proven by page 11, not guessed from a full page 10"

# Gate 13b: matching-refs ignores `page`, so it is read with ONE request. Paged,
# 121 claim refs came back as 1,210 records flagged truncated, and prune-claims
# 422'd on every duplicate DELETE.
out=$(HOOKS="${HOOKS}" python3 - <<'PY' 2>&1
import importlib.util, os, sys

spec = importlib.util.spec_from_file_location("queue_hooks", os.environ["HOOKS"])
mod = importlib.util.module_from_spec(spec)
sys.modules["queue_hooks"] = mod
spec.loader.exec_module(mod)

api = mod.Api.__new__(mod.Api)
api.repo, api.token, api.truncated = "o/r", "t", False
whole = [{"ref": f"refs/heads/arsenal/claims/t-{n:04x}"} for n in range(121)]
calls = []
api.request = lambda method, path, data=None: calls.append(path) or list(whole)
refs = api.matching_refs("arsenal/claims")
print(f"refs={len(refs)} calls={len(calls)} truncated={api.truncated}")
plan = mod.plan_prune_claims(
    whole + whole, [{"id": "t-0000", "status": "done"}], prefix="arsenal/claims"
)
print(f"deletes={len(plan)}")
PY
)
grep -q "refs=121 calls=1 truncated=False" <<<"${out}" \
    || fail "matching-refs must be one request, never paged: ${out}"
grep -q "deletes=1$" <<<"${out}" || fail "a ref listed twice must be deleted once: ${out}"
echo "PASS: matching-refs is read in one request; duplicate refs plan one delete"

# Gate 14: pr-closed never reads a truncated listing as "this task has no
# handle". The handle may simply have sat past the pagination cap, and treating
# it as absent leaves a merged task closing nothing and its issue open and
# claimed. Unlike sync-handles and sweep-claims this command cannot refuse and
# retry — its webhook fires once — so it must report and exit non-zero.
out=$(HOOKS="${HOOKS}" python3 - <<'PY' 2>&1
import importlib.util, os, sys

spec = importlib.util.spec_from_file_location("queue_hooks", os.environ["HOOKS"])
mod = importlib.util.module_from_spec(spec)
sys.modules["queue_hooks"] = mod
spec.loader.exec_module(mod)

event = {
    "repository": {"full_name": "o/r", "default_branch": "main"},
    "pull_request": {
        "number": 7,
        "html_url": "https://example/7",
        "merged": True,
        "body": "",
        "head": {"ref": "arsenal/t-aaaa1111-x", "repo": {"full_name": "o/r"}},
        "base": {"ref": "main", "repo": {"full_name": "o/r", "default_branch": "main"}},
    },
}
tasks = [{"id": "t-aaaa1111", "path": "arsenal/tasks/t-aaaa1111.md"}]

# The handle exists but sat past the cap, so the listing handed over is empty.
whole = mod.plan_pr_closed(event, tasks, [], truncated=False)
partial = mod.plan_pr_closed(event, tasks, [], truncated=True)
print("whole kinds=" + ",".join(a["kind"] for a in whole))
print("partial kinds=" + ",".join(a["kind"] for a in partial))
print("applied=" + str(mod.apply_action(partial[0], None, tasks_dir=None)))
PY
)
grep -q "whole kinds=archive-task,note" <<<"${out}" \
    || fail "a complete listing with no handle must still archive on merge: ${out}"
grep -q "partial kinds=unresolved" <<<"${out}" \
    || fail "a truncated listing must not report the handle as absent: ${out}"
grep -q "applied=False" <<<"${out}" \
    || fail "an unresolved handle must make the run exit non-zero: ${out}"
echo "PASS: pr-closed reports an unresolvable handle instead of ignoring the task"

# Gate 14b: the keyword guard passes a handle-less task PR on the stated grounds
# that `plan_pr_closed` "still reconciles on merge". That sentence has to be
# true. It was not: pr-closed returned a bare note, so the work merged and the
# task file stayed LIVE — and the next `handle_sync.py` proposed a fresh handle
# for work that had already landed, which is the drift the queue exists to
# prevent arriving through the door the guard was told to watch (#344).
#
# Reconciliation here is the ARCHIVE only. With no handle there is no issue to
# close, and none may be invented.
out=$(HOOKS="${HOOKS}" python3 - <<'GATE14B' 2>&1
import importlib.util, os, sys

spec = importlib.util.spec_from_file_location("queue_hooks", os.environ["HOOKS"])
mod = importlib.util.module_from_spec(spec)
sys.modules["queue_hooks"] = mod
spec.loader.exec_module(mod)

def event(merged=True, base="main"):
    return {
        "repository": {"full_name": "o/r", "default_branch": "main"},
        "pull_request": {
            "number": 9,
            "html_url": "https://example/9",
            "merged": merged,
            "body": "",
            "head": {"ref": "arsenal/t-aaaa1111-x", "repo": {"full_name": "o/r"}},
            "base": {"ref": base, "repo": {"full_name": "o/r", "default_branch": "main"}},
        },
    }

live = [{"id": "t-aaaa1111", "path": "arsenal/tasks/t-aaaa1111.md"}]
done = [{"id": "t-aaaa1111", "path": "arsenal/tasks/_history/t-aaaa1111.md"}]

for label, ev, tasks in (
    ("merged", event(), live),
    ("stacked", event(base="feature-x"), live),
    ("closed", event(merged=False), live),
    ("already-archived", event(), done),
):
    plan = mod.plan_pr_closed(ev, tasks, [], truncated=False)
    print(f"{label}=" + ",".join(a["kind"] for a in plan))
GATE14B
)
grep -q "merged=archive-task,note" <<<"${out}" \
    || fail "a merged handle-less task PR must archive its task file: ${out}"
! grep -q "close-issue" <<<"${out}" \
    || fail "no issue handle means no issue to close — none may be invented: ${out}"
grep -q "stacked=note" <<<"${out}" \
    || fail "a merge into a non-default branch must not archive the task: ${out}"
grep -q "closed=note" <<<"${out}" \
    || fail "a PR closed without merging must not archive the task: ${out}"
grep -q "already-archived=note" <<<"${out}" \
    || fail "an already-archived task must not be archived twice: ${out}"
echo "PASS: a handle-less task PR really is reconciled on merge, as the guard claims"

# Gate 15: keyword-guard does not fail open when truncation is WHY the handle
# could not be resolved. The fail-open reads "no handle exists yet", which only
# holds for a complete listing; past the cap the handle may exist, and then the
# PR's `Closes #N` names an unrelated issue that the merge closes for good. The
# guard must stay open for a genuinely absent handle, and must keep checking
# normally when the handle resolved despite the truncation.
out=$(HOOKS="${HOOKS}" python3 - <<'GATE15' 2>&1
import importlib.util, os, sys

spec = importlib.util.spec_from_file_location("queue_hooks", os.environ["HOOKS"])
mod = importlib.util.module_from_spec(spec)
sys.modules["queue_hooks"] = mod
spec.loader.exec_module(mod)

event = {
    "pull_request": {
        "number": 7,
        "html_url": "https://example/7",
        # The unrelated issue this PR would close if the guard waved it through.
        "body": "Closes #4321",
        "head": {"ref": "arsenal/t-aaaa1111-x"},
    },
}
tasks = [{"id": "t-aaaa1111", "path": "arsenal/tasks/t-aaaa1111.md"}]
handle = [{"number": 99, "title": "t", "body": "arsenal-task: t-aaaa1111", "labels": []}]

print("absent=" + str(mod.check_keyword(event, tasks, [], [], truncated=False)[0]))
print("truncated=" + str(mod.check_keyword(event, tasks, [], [], truncated=True)[0]))
print("resolved=" + str(mod.check_keyword(event, tasks, handle, [], truncated=True)[0]))
GATE15
)
grep -q "absent=True" <<<"${out}" \
    || fail "a complete listing with no handle must still fail open: ${out}"
grep -q "truncated=False" <<<"${out}" \
    || fail "an unresolvable handle under truncation must not pass the guard: ${out}"
grep -q "resolved=False" <<<"${out}" \
    || fail "a resolved handle is checked normally; #4321 is not its issue: ${out}"
echo "PASS: keyword-guard fails an unresolvable handle rather than waving the PR through"

# Gate 16: keyword-guard reads the truncation of the ISSUE listing only.
# `Api.truncated` is one sticky flag across every listing, and this command also
# pages through the PR's commits. Reading the flag after that fetch let a long
# commit list reject a PR whose issue listing was complete and whose handle is
# simply absent — a deliberate fail-open turned into a rejection the author
# cannot act on. Exercised through main(), because the defect is in the caller.
out=$(HOOKS="${HOOKS}" python3 - <<'GATE16' 2>&1
import importlib.util, json, os, sys, tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("queue_hooks", os.environ["HOOKS"])
mod = importlib.util.module_from_spec(spec)
sys.modules["queue_hooks"] = mod
spec.loader.exec_module(mod)

tmp = Path(tempfile.mkdtemp())
tasks_dir = tmp / "tasks"
tasks_dir.mkdir()
(tasks_dir / "t-aaaa1111.md").write_text(
    "---\nid: t-aaaa1111\ntitle: \"t\"\npriority: 5\n---\n\n## Acceptance gate\n```bash\ntrue\n```\n"
)
event = tmp / "event.json"
event.write_text(json.dumps({"pull_request": {
    "number": 7, "html_url": "https://example/7",
    "body": "Closes #4321", "head": {"ref": "arsenal/t-aaaa1111-x"},
}}))

class FakeApi:
    """Issue listing COMPLETE; the commit listing is what truncates."""
    def __init__(self, repo, token):
        self.repo, self.token, self.truncated = repo, token, False
    def issues(self, label, state="all"):
        return []                      # complete, and the handle genuinely absent
    def pr_commit_messages(self, number):
        self.truncated = True          # the long commit list, after the issues fetch
        return []

mod.Api = FakeApi
os.environ["GITHUB_TOKEN"] = "x"
rc = mod.main(["keyword-guard", "--repo", "o/r",
               "--tasks-dir", str(tasks_dir), "--event", str(event)])
print("rc=" + str(rc))
GATE16
)
grep -q "rc=0" <<<"${out}" \
    || fail "a truncated COMMIT list must not make the guard reject an absent handle: ${out}"
grep -q "sync-handles will open one" <<<"${out}" \
    || fail "the guard should fail open with its usual note here: ${out}"
echo "PASS: keyword-guard reads issue-listing truncation, not the sticky flag"

# --- the workflow's triggers stay narrow (#463) -------------------------------
# A job that never gets a runner bills nothing; one that does bills a minute at
# least. So the trigger block is pinned: every event a job needs is still there,
# a draft does not run the guard, a newer push supersedes the older guard run,
# and no job can hang for the six-hour default.
WF="${SCRIPT_DIR}/../skills/init/assets/workflows/arsenal-queue.yml"
wf_out=$(python3 - "${WF}" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
on = text.split("\non:\n", 1)[1].split("\nconcurrency:", 1)[0]
jobs = text.split("\njobs:\n", 1)[1]
problems = []
for event in ("pull_request:", "push:", "schedule:", "workflow_dispatch:"):
    if f"\n  {event}" not in "\n" + on:
        problems.append(f"trigger {event} dropped — a job still reads it")
if "pull_request_target" in on:
    problems.append("pull_request_target is blocked on public repos by GitHub's default policy: every run fails at startup")
if not re.search(r"pull_request:\n    types: \[[^]]*\bclosed\b", on):
    problems.append("pull_request must include closed, or pr-closed never runs")
if "ready_for_review" not in on:
    problems.append("pull_request must include ready_for_review, or a draft's guard never runs")
if "paths: ['arsenal/tasks/**']" not in on:
    problems.append("push must stay path-filtered to task files")
if "cancel-in-progress: ${{ github.event_name == 'pull_request' && github.event.action != 'closed' }}" not in text:
    problems.append("only the read-only pull_request guard may be cancelled by a newer run")
names = re.findall(r"^  ([a-z-]+):\n", jobs, re.MULTILINE)
timed = re.findall(r"^    timeout-minutes: \d+$", jobs, re.MULTILINE)
if len(timed) != len(names):
    problems.append(f"{len(names)} jobs but {len(timed)} timeout-minutes")
if "github.event.action == 'closed' && 'closed' || 'open'" not in text:
    problems.append("closed runs need their own concurrency group, or a reopen cancels pr-closed")
pr_closed = ("\n" + jobs).split("\n  pr-closed:\n", 1)[1].split("\n  sync-handles:\n", 1)[0]
guard = jobs.split("\n  keyword-guard:\n", 1)[1]
if "github.event.action == 'closed'" not in pr_closed:
    problems.append("pr-closed must run only on closed events")
if "github.event.action != 'closed'" not in guard:
    problems.append("keyword-guard must not run on closed events")
if "!github.event.pull_request.draft" not in jobs:
    problems.append("keyword-guard must skip draft PRs")
print("\n".join(problems) or "ok")
PY
)
[[ "${wf_out}" == "ok" ]] || fail "arsenal-queue.yml triggers: ${wf_out}"
echo "PASS: arsenal-queue.yml keeps every needed trigger and bills no idle run"

echo "PASS: queue_hooks_test — all gates passed"
