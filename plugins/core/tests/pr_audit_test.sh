#!/usr/bin/env bash
# pr_audit_test.sh — the two shortcuts that merge a fleet on no evidence.
#
# Every session that merged used to write its own `gh ... --jq` for "is this
# head green, gated and read?", and the bugs were not random. Both are the
# reading the shell makes easy:
#
#   * no failing checks read as green, when what the repo produced was NO
#     CHECKS AT ALL — during a runner outage that merges everything;
#   * a review's summary state read as the finding list, when a bot reports
#     "review completed" with three threads still open.
#
# A third came from the fleet: conditions evaluated against the PR rather than
# against its HEAD, so a check run and a review from two pushes ago both counted.
#
# Exit: 0 PASS, 1 FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUDIT="${SCRIPT_DIR}/../skills/init/assets/scripts/pr_audit.py"
[[ -f "${AUDIT}" ]] || { echo "FAIL: pr_audit.py not found at ${AUDIT}" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

HEAD=1111111111111111111111111111111111111111
OLD=2222222222222222222222222222222222222222

# `--repo-root` points at an empty dir so no stray arsenal/config.toml is read.
run() { python3 "${AUDIT}" --repo-root "${tmp}/empty" --prs "${tmp}/prs.json" "$@"; }
mkdir -p "${tmp}/empty"

pr() {  # pr <extra-json-fields>
    cat > "${tmp}/prs.json" <<JSON
[{"number":7,"title":"T12","created_at":"2026-09-14T00:00:00Z",
  "head":{"sha":"${HEAD}","ref":"arsenal/task/T12"}, $1}]
JSON
}
state() { python3 -c "import json,sys;d=json.load(sys.stdin)['prs'][0];print(d[sys.argv[1]])" "$1"; }

# --- absent is not green -----------------------------------------------------
# A repo out of runner minutes, with no workflows, or whose jobs die before a
# runner is assigned has produced no evidence. "No failures" is not a pass.
pr '"checks":[],"reviews":[],"threads":[]'
[[ "$(run --policy after-ci --json | state ci)" == "absent" ]] \
    || fail "zero checks must report absent, not green"
run --policy after-ci --require-ready >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "a PR with no checks must not be ready under after-ci"
run --policy after-ci | grep -i >/dev/null "absent is not green" \
    || fail "the report should say why no checks blocks"
echo "PASS: no checks at all is blocked, not green"

# --- a check that reported on an earlier push is about that push -------------
pr "\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"${OLD}\"}],\"reviews\":[],\"threads\":[]"
[[ "$(run --policy after-ci --json | state ci)" == "stale" ]] \
    || fail "a check run on an older sha must not count as green on the head"
echo "PASS: checks are evidence about the sha they ran on"

# --- pending is not green, and a failure names itself ------------------------
pr "\"checks\":[{\"name\":\"ci\",\"status\":\"in_progress\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
[[ "$(run --policy after-ci --json | state ci)" == "pending" ]] || fail "a running check is pending"
pr "\"checks\":[{\"name\":\"lint\",\"status\":\"completed\",\"conclusion\":\"failure\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
[[ "$(run --policy after-ci --json | state ci)" == "failing" ]] || fail "a failed check is failing"
run --policy after-ci | grep >/dev/null "lint" || fail "the next action should name the failing check"
# ...but `skipped` and `neutral` are how a matrix job says "not applicable".
pr "\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"${HEAD}\"},{\"name\":\"win\",\"status\":\"completed\",\"conclusion\":\"skipped\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
[[ "$(run --policy after-ci --json | state ci)" == "green" ]] \
    || fail "skipped/neutral must not read as a red PR forever"
# ...yet a head where NOTHING succeeded has no evidence: the queue workflow's
# skipped jobs are on every PR, and read green before real CI registered (#762).
pr "\"checks\":[{\"name\":\"win\",\"status\":\"completed\",\"conclusion\":\"skipped\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
[[ "$(run --policy after-ci --json | state ci)" == "absent" ]] \
    || fail "only skipped checks must not read as green CI"
# A required check that has not reported holds CI at pending (#762).
pr "\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"${HEAD}\"}],\"required_checks\":[\"tests\"],\"reviews\":[],\"threads\":[]"
[[ "$(run --policy after-ci --json | state ci)" == "pending" ]] \
    || fail "a required check that has not reported must hold CI at pending"
echo "PASS: CI is green only with a success on the head and every required check reported"
echo "PASS: pending, failing, skipped each read as themselves"

# --- a summary line is not the finding list ----------------------------------
pr "\"checks\":[],\"reviews\":[{\"state\":\"APPROVED\",\"commit_id\":\"${HEAD}\",\"author_association\":\"MEMBER\",\"user\":{\"login\":\"rev\"}}],\"threads\":[{\"id\":\"t1\",\"resolved\":false}]"
[[ "$(run --policy after-review --json | state review)" == "unresolved" ]] \
    || fail "an approval over an open thread must not read as clear"
run --policy after-review --require-ready >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "an open thread is an unmet policy, not a judgement call"
echo "PASS: open threads beat an approval"

# --- a review of an earlier tree is not a review of this one -----------------
pr "\"checks\":[],\"reviews\":[{\"state\":\"APPROVED\",\"commit_id\":\"${OLD}\",\"author_association\":\"MEMBER\",\"user\":{\"login\":\"rev\"}}],\"threads\":[]"
[[ "$(run --policy after-review --json | state review)" == "stale" ]] \
    || fail "a review on an older sha must report stale"
run --policy after-review | grep >/dev/null "claim_review.sh" \
    || fail "the next action for a stale review should point at the review claim"
echo "PASS: review evidence is bound to the head it was given"

# --- a COMMENTED review is somebody talking, not a verdict -------------------
pr "\"checks\":[],\"reviews\":[{\"state\":\"COMMENTED\",\"commit_id\":\"${HEAD}\"}],\"threads\":[]"
[[ "$(run --policy after-review --json | state review)" == "absent" ]] \
    || fail "a COMMENTED review must not satisfy after-review"
echo "PASS: only APPROVED/CHANGES_REQUESTED count as a review"

# --- an unfetchable field is not an unsatisfiable gate -----------------------
# Thread resolution is GraphQL-only. On a REST-or-nothing surface `threads` is
# absent, and a condition no channel here can satisfy is a wall, not a gate —
# that is exactly the `review_reader check` failure this queue already has.
# It must still SAY so, or the report is quietly claiming something it did not
# check.
pr "\"checks\":[],\"reviews\":[{\"state\":\"APPROVED\",\"commit_id\":\"${HEAD}\",\"author_association\":\"MEMBER\",\"user\":{\"login\":\"rev\"}}]"
[[ "$(run --policy after-review --json | state review)" == "clear" ]] \
    || fail "an absent threads key must not block forever"
run --policy after-review | grep -i >/dev/null "thread state unavailable" \
    || fail "an unread thread list must be reported as unread"
# ...while an EMPTY list is a real answer and carries no caveat.
pr "\"checks\":[],\"reviews\":[{\"state\":\"APPROVED\",\"commit_id\":\"${HEAD}\",\"author_association\":\"MEMBER\",\"user\":{\"login\":\"rev\"}}],\"threads\":[]"
run --policy after-review | grep -i >/dev/null "thread state unavailable" \
    && fail "an empty thread list is an answer, not a missing one"
echo "PASS: absent threads is reported, not counted as zero and not a wall"

# --- distinct-session with no trailer says why the review is unreachable ----
pr '"checks":[],"reviews":[],"threads":[],"commits":[{"message":"feat: x"}]'
run --policy after-review | grep -i >/dev/null "no Claude-Session trailer" \
    || fail "absent review under distinct-session must name the missing trailer"
pr '"checks":[],"reviews":[],"threads":[],"commits":[{"message":"feat: x\n\nClaude-Session: https://x/session_01AB"}]'
run --policy after-review | grep -i >/dev/null "no Claude-Session trailer" \
    && fail "a PR with a trailer must not get the missing-trailer explanation"
echo "PASS: a missing Claude-Session trailer is named when review is absent"

# --- policy routing ----------------------------------------------------------
pr "\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"failure\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
run --policy always --require-ready >/dev/null 2>&1
[[ $? -eq 0 ]] || fail "under `always` the gates open_task_pr.sh ran are the whole gate"
run --policy after-review --require-ready >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "after-review still needs a review"
pr "\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
run --policy after-ci --require-ready >/dev/null 2>&1
[[ $? -eq 0 ]] || fail "after-ci must not consult reviews"
# `never` is the host saying no agent merges here — not a verdict about the PR.
# Reporting it as "not ready" sends a session off to fix conditions already met.
run --policy never --require-ready >/dev/null 2>&1
[[ $? -eq 3 ]] || fail "merge-policy never should exit 3, distinct from not-ready"
echo "PASS: each policy consults exactly what it names"

# --- a draft and a conflict outrank everything else --------------------------
pr "\"draft\":true,\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
run --policy after-ci | grep -i >/dev/null "draft" || fail "a green draft's next action is to un-draft it"
pr "\"mergeable\":false,\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
run --policy after-ci | grep -i >/dev/null "conflict" || fail "a conflict must be the named next action"
run --policy after-ci --require-ready >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "a conflicted PR is not ready however green it is"
echo "PASS: draft and conflict are reported before the gates"

# --- behind, dirty and unknown are not mergeable either ----------------------
# A `behind` head ran CI on an old base: squash it and the merged code was never
# tested together. `unknown` is GitHub not having computed it yet.
GREEN="\"checks\":[{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"${HEAD}\"}],\"reviews\":[],\"threads\":[]"
for st in behind:update dirty:conflict unknown:wait; do
    pr "\"mergeable\":true,\"mergeable_state\":\"${st%%:*}\",${GREEN}"
    run --policy after-ci --require-ready >/dev/null 2>&1
    [[ $? -eq 1 ]] || fail "a ${st%%:*} PR is not ready however green it is"
    run --policy after-ci | grep -i >/dev/null "${st##*:}" || fail "${st%%:*}: next action should say ${st##*:}"
done
pr "\"mergeable\":true,\"mergeable_state\":\"clean\",${GREEN}"
run --policy after-ci --require-ready >/dev/null 2>&1
[[ $? -eq 0 ]] || fail "a clean green PR is ready"
echo "PASS: behind, dirty and unknown block; clean does not"

# --- claims nothing is working on -------------------------------------------
# A sandboxed session cannot delete a claim ref, so the ref outlives the work
# and nothing anywhere says "claimed, and no session is on it".
pr "\"checks\":[],\"reviews\":[],\"threads\":[]"
cat > "${tmp}/claims.json" <<'JSON'
[{"ref":"arsenal/claims/T12","task_id":"T12","created_at":"2020-01-01T00:00:00Z"},
 {"ref":"arsenal/claims/T99","task_id":"T99","created_at":"2020-01-01T00:00:00Z"},
 {"ref":"arsenal/claims/T50","task_id":"T50","created_at":"2999-01-01T00:00:00Z"}]
JSON
# Read the JSON, not the table: the PR row prints its own title, so grepping the
# whole report for a task id finds the PR and reports a stale claim that is not.
named=$(run --policy after-ci --claims "${tmp}/claims.json" --json \
    | python3 -c "import json,sys;print(' '.join(c['task_id'] for c in json.load(sys.stdin)['stale_claims']))")
[[ "${named}" == "T99" ]] \
    || fail "only the old claim with no open PR is stale, got '${named}'"
run --policy after-ci --claims "${tmp}/claims.json" | grep >/dev/null "no open PR" \
    || fail "the table should carry the stale-claim section too"
echo "PASS: stale claims are the ones with no open PR and no recency"

# A task's PR is on `arsenal/<id>-<slug>` (open_task_pr.sh) or a retry `<id>.a<N>`,
# so the last segment is not the bare id, and a retry claim carries the `.a<N>`.
cat > "${tmp}/prs.json" <<JSON
[{"number":7,"title":"x","created_at":"2026-09-14T00:00:00Z",
  "head":{"sha":"${HEAD}","ref":"arsenal/t-1-fix-x"},"checks":[],"reviews":[],"threads":[]},
 {"number":8,"title":"y","created_at":"2026-09-14T00:00:00Z",
  "head":{"sha":"${HEAD}","ref":"arsenal/t-2.a2"},"checks":[],"reviews":[],"threads":[]}]
JSON
cat > "${tmp}/claims.json" <<'JSON'
[{"ref":"arsenal/claims/t-1","task_id":"t-1","created_at":"2020-01-01T00:00:00Z"},
 {"ref":"arsenal/claims/t-2.a2","task_id":"t-2.a2","created_at":"2020-01-01T00:00:00Z"},
 {"ref":"arsenal/claims/t-10","task_id":"t-10","created_at":"2020-01-01T00:00:00Z"}]
JSON
named=$(run --policy after-ci --claims "${tmp}/claims.json" --json \
    | python3 -c "import json,sys;print(' '.join(c['task_id'] for c in json.load(sys.stdin)['stale_claims']))")
[[ "${named}" == "t-10" ]] \
    || fail "slugged and retry branches are live claims; only t-10 is stale, got '${named}'"
echo "PASS: stale_claims matches slugged and retry branches"

# --- risk tiers: who has to approve (review.preset) ----------------------------
mkdir -p "${tmp}/tiered/arsenal"
trun() { python3 "${AUDIT}" --repo-root "${tmp}/tiered" --prs "${tmp}/prs.json" --policy after-review "$@"; }
small='"files":[{"filename":"src/app.py","additions":3,"deletions":1}]'
big='"files":[{"filename":"src/app.py","additions":500,"deletions":1}]'
bot="{\"state\":\"APPROVED\",\"commit_id\":\"${HEAD}\",\"user\":{\"login\":\"rb[bot]\",\"type\":\"Bot\"},\"author_association\":\"NONE\"}"
self="{\"state\":\"APPROVED\",\"commit_id\":\"${HEAD}\",\"user\":{\"login\":\"me\",\"type\":\"User\"},\"author_association\":\"OWNER\"}"
old_h="{\"state\":\"APPROVED\",\"commit_id\":\"${OLD}\",\"user\":{\"login\":\"ana\",\"type\":\"User\"},\"author_association\":\"COLLABORATOR\"}"
human="{\"state\":\"APPROVED\",\"commit_id\":\"${HEAD}\",\"user\":{\"login\":\"ana\",\"type\":\"User\"},\"author_association\":\"COLLABORATOR\"}"
printf '[review]\npreset = "solo-gated"\n' > "${tmp}/tiered/arsenal/config.toml"

pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}]"
[[ "$(trun --json | state tier)" == "medium" ]] || fail "a small code diff should be medium"
[[ "$(trun --json | state humans_on_head)" == "[]" ]] || fail "test_bot_approval_counts_zero_humans"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "solo-gated medium must wait for a human"
out="$(trun)"
grep -q "waits on 1 human approval" <<<"${out}" || fail "the next action should name the missing human"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot},${self}]"
[[ "$(trun --json | state humans_on_head)" == "[]" ]] || fail "test_same_session_approval_counts_zero_humans"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot},${old_h}]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "test_human_approval_on_old_sha_is_stale"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot},${human}]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 0 ]] || fail "a human approval on the head should make it ready"
# Captured, not piped into grep -q: an early grep exit races the writer under pipefail.
out="$(trun --json)"
grep -q "Approved-by: human ana@1111111" <<<"${out}" || fail "provenance should name the human and the sha"
echo "PASS: tiers — bots, the author and old commits count zero humans; a human on the head counts"

printf '[review]\npreset = "solo-trust"\n' > "${tmp}/tiered/arsenal/config.toml"
pr "\"user\":{\"login\":\"me\"},${big},\"threads\":[],\"reviews\":[${bot}]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 0 ]] || fail "solo-trust high merges on agent review"
[[ "$(trun --json | state ratify)" == "True" ]] || fail "test_human_after_ready_with_agent_clear_sets_ratify"
pr "\"user\":{\"login\":\"me\"},\"threads\":[],\"reviews\":[${bot}]"
[[ "$(trun --json | state tier)" == "high" ]] || fail "unreadable files must classify high"
echo "PASS: solo-trust high merges on agent review and flags ratification; unknown files are high"

# Review findings: a legacy config is not newly validated; humans alone do not
# stand in for the agent review under human:N; a truncated file list is high.
printf 'merge-policy = "after-review"\nrisk-lines = 0\n' > "${tmp}/tiered/arsenal/config.toml"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 0 ]] || fail "a config with no preset must keep its legacy verdict"
printf '[review]\npreset = "team"\n' > "${tmp}/tiered/arsenal/config.toml"
human2="{\"state\":\"APPROVED\",\"commit_id\":\"${HEAD}\",\"user\":{\"login\":\"bo\",\"type\":\"User\"},\"author_association\":\"MEMBER\"}"
pr "\"user\":{\"login\":\"me\"},${big},\"threads\":[],\"reviews\":[${human},${human2}]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "human:2 without an agent review must wait"
pr "\"user\":{\"login\":\"me\"},${big},\"threads\":[],\"reviews\":[${bot},${human},${human2}]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 0 ]] || fail "human:2 with an agent review and two humans is ready"
printf '[review]\npreset = "solo-trust"\n' > "${tmp}/tiered/arsenal/config.toml"
pr "\"user\":{\"login\":\"me\"},\"changed_files\":250,${small},\"threads\":[],\"reviews\":[${bot}]"
[[ "$(trun --json | state tier)" == "high" ]] || fail "a truncated file list must classify high"
echo "PASS: legacy configs untouched; human:N still needs the agent review; truncated lists are high"

# Digest approvals (P2): a decision marker on the head counts as one human only
# when [review] digest-decisions is on, and never for an older commit.
dec() { printf '{"body":"<!-- arsenal-decision: approve head=%s via=digest -->","author_association":"%s","user":{"login":"me","type":"User"}}' "$1" "${2:-OWNER}"; }
printf '[review]\npreset = "solo-gated"\ndigest-decisions = true\n' > "${tmp}/tiered/arsenal/config.toml"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}],\"comments\":[$(dec "${HEAD}")]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 0 ]] || fail "test_digest_marker_counts_when_enabled"
out="$(trun --json)"; grep -q "Approved-by: human via digest@1111111" <<<"${out}" || fail "provenance should say via digest"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}],\"comments\":[$(dec "${OLD}")]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "test_digest_marker_old_sha_counts_zero"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}],\"comments\":[$(dec 1111111)]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "a short-SHA marker must not count"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}],\"comments\":[$(dec "${HEAD}" COLLABORATOR)]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "a collaborator's marker must not count"
quoted="{\"body\":\"quoting the PR: <!-- arsenal-decision: approve head=${HEAD} via=digest -->\",\"author_association\":\"OWNER\",\"user\":{\"login\":\"me\",\"type\":\"User\"}}"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}],\"comments\":[${quoted}]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "a marker quoted mid-comment must not count"
printf '[review]\npreset = "solo-gated"\n' > "${tmp}/tiered/arsenal/config.toml"
pr "\"user\":{\"login\":\"me\"},${small},\"threads\":[],\"reviews\":[${bot}],\"comments\":[$(dec "${HEAD}")]"
trun --require-ready >/dev/null 2>&1; [[ $? -eq 1 ]] || fail "test_digest_marker_off_counts_zero"
echo "PASS: digest approvals count only when enabled and only on the head"

# --- bad input is an error, not an empty report ------------------------------
printf 'not json\n' > "${tmp}/prs.json"
run --policy after-ci >/dev/null 2>&1
[[ $? -eq 2 ]] || fail "unparseable input should exit 2"
printf '{"number":1}\n' > "${tmp}/prs.json"
run --policy after-ci >/dev/null 2>&1
[[ $? -eq 2 ]] || fail "a JSON object is not an array of PR records"
echo "PASS: bad payloads exit 2"

# --- the latest review per reviewer decides ---------------------------------
# CHANGES_REQUESTED then APPROVED from one reviewer is an approval, as on GitHub;
# the converse is a block; a dismissal withdraws the earlier verdict.
rv() { printf '{"state":"%s","commit_id":"%s","author_association":"MEMBER","user":{"login":"%s"}}' "$1" "${HEAD}" "$2"; }
pr "\"checks\":[],\"threads\":[],\"reviews\":[$(rv CHANGES_REQUESTED alice),$(rv APPROVED alice)]"
[[ "$(run --policy after-ci --json | state review)" == "clear" ]] \
    || fail "an approval after changes-requested from the same reviewer must clear"
pr "\"checks\":[],\"threads\":[],\"reviews\":[$(rv APPROVED alice),$(rv CHANGES_REQUESTED alice)]"
[[ "$(run --policy after-ci --json | state review)" == "changes-requested" ]] \
    || fail "changes-requested after an approval from the same reviewer must block"
pr "\"checks\":[],\"threads\":[],\"reviews\":[$(rv CHANGES_REQUESTED alice),$(rv APPROVED bob)]"
[[ "$(run --policy after-ci --json | state review)" == "changes-requested" ]] \
    || fail "another reviewer's approval must not clear alice's changes-requested"
pr "\"checks\":[],\"threads\":[],\"reviews\":[$(rv CHANGES_REQUESTED alice),$(rv DISMISSED alice),$(rv APPROVED bob)]"
[[ "$(run --policy after-ci --json | state review)" == "clear" ]] \
    || fail "a dismissed changes-requested must stop blocking"
echo "PASS: latest review per reviewer decides"

# --- an approval from outside the repo is not an approval (#760) -------------
# Anybody can review a public PR. Green checks plus one APPROVED from a NONE
# login used to print "READY → merge".
G='"checks":[{"name":"ci","status":"completed","conclusion":"success","head_sha":"'"${HEAD}"'"}],"threads":[]'
ext() { printf '{"state":"%s","commit_id":"%s","author_association":"%s","user":{"login":"%s","type":"User"}}' "$1" "${HEAD}" "$2" "$3"; }
pr "${G},\"reviews\":[$(ext APPROVED NONE eve)]"
[[ "$(run --policy after-ci-and-review --json | state review)" == "absent" ]] \
    || fail "an APPROVED from a NONE login must not count"
run --policy after-ci-and-review --require-ready >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "green checks + an outsider's approval must not be ready"
pr "${G},\"user\":{\"login\":\"me\"},\"reviews\":[$(ext APPROVED OWNER me)]"
[[ "$(run --policy after-ci-and-review --json | state review)" == "absent" ]] \
    || fail "the PR author's own approval must not count"
pr "${G},\"reviews\":[$(ext APPROVED MEMBER ana),$(ext CHANGES_REQUESTED NONE eve)]"
[[ "$(run --policy after-ci-and-review --json | state review)" == "clear" ]] \
    || fail "an outsider's changes-requested is not a veto"
echo "PASS: only trusted reviewers' verdicts count"

# --- an outside contribution waits on a trusted human ------------------------
# A fork head, a deleted fork, or an untrusted author: the checks ran code the
# PR may have changed, and a bot or marker review is a session reading it.
botok='{"state":"APPROVED","commit_id":"'"${HEAD}"'","user":{"login":"rb[bot]","type":"Bot"}}'
for who in '"head":{"sha":"'"${HEAD}"'","repo":{"full_name":"eve/r"}},"base":{"repo":{"full_name":"o/r"}}' \
           '"head":{"sha":"'"${HEAD}"'","repo":null}' \
           '"author_association":"FIRST_TIME_CONTRIBUTOR"'; do
    pr "${G},${who},\"reviews\":[${botok}]"
    run --policy after-ci --require-ready >/dev/null 2>&1
    [[ $? -eq 1 ]] || fail "outside contribution must not be ready under after-ci: ${who}"
    run --policy after-ci-and-review | grep -q "outside contribution" \
        || fail "the next action must name the outside contribution: ${who}"
    pr "${G},${who},\"reviews\":[${botok},$(ext APPROVED COLLABORATOR ana)]"
    run --policy after-ci-and-review --require-ready >/dev/null 2>&1
    [[ $? -eq 0 ]] || fail "a trusted human's approval on the head must clear it: ${who}"
done
pr "${G},\"head\":{\"sha\":\"${HEAD}\",\"repo\":\"O/R\"},\"base\":{\"repo\":\"o/r\"},\"author_association\":\"MEMBER\",\"reviews\":[]"
run --policy after-ci --require-ready >/dev/null 2>&1
[[ $? -eq 0 ]] || fail "a same-repo head from a member is not an outside contribution"
pr "${G},\"user\":{\"login\":\"dep[bot]\",\"type\":\"Bot\"},\"author_association\":\"NONE\",\"reviews\":[]"
run --policy after-ci --require-ready >/dev/null 2>&1
[[ $? -eq 0 ]] || fail "a same-repo PR opened by a Bot is not an outside contribution"
echo "PASS: forks and untrusted authors need a trusted human approval"

# --- a relocated host tree is read, not skipped -----------------------------
# ARSENAL_HOME moves config.toml; reading only arsenal/ made a relocated
# `merge-policy = "never"` fall back to after-ci and clear the PR.
mkdir -p "${tmp}/moved/.arsenal"
printf 'merge-policy = "never"\n' > "${tmp}/moved/.arsenal/config.toml"
pr '"checks":[{"name":"ci","status":"completed","conclusion":"success","head_sha":"'"${HEAD}"'"}],"reviews":[],"threads":[]'
ARSENAL_HOME=.arsenal python3 "${AUDIT}" --repo-root "${tmp}/moved" --prs "${tmp}/prs.json" --require-ready >/dev/null 2>&1
[[ $? -eq 3 ]] || fail "a relocated merge-policy never must exit 3 under --require-ready"
echo "PASS: read_policy honours ARSENAL_HOME"

# --- review.unreadable-threads = block holds a PR whose threads were not read (#764)
cfgroot="${tmp}/cfg"; mkdir -p "${cfgroot}/arsenal"
printf '[review]\nunreadable-threads = "block"\n' > "${cfgroot}/arsenal/config.toml"
ok='"checks":[{"name":"ci","status":"completed","conclusion":"success","head_sha":"'"${HEAD}"'"}]'
appr='"reviews":[{"state":"APPROVED","commit_id":"'"${HEAD}"'","author_association":"MEMBER","user":{"login":"rev"}}]'
pr "${ok},${appr}"
[[ "$(run --policy after-ci-and-review --json | state review)" == "clear" ]] \
    || fail "by default, unreadable threads must not block"
[[ "$(python3 "${AUDIT}" --repo-root "${cfgroot}" --prs "${tmp}/prs.json" --policy after-ci-and-review --json | state review)" == "unresolvable" ]] \
    || fail "unreadable-threads = block must hold a PR whose threads were not read"
pr "${ok},${appr},\"threads\":[]"
[[ "$(python3 "${AUDIT}" --repo-root "${cfgroot}" --prs "${tmp}/prs.json" --policy after-ci-and-review --json | state review)" == "clear" ]] \
    || fail "unreadable-threads = block must not hold a PR whose threads were read"
# ...including when a reviewer marker, not a GitHub review, cleared the head.
printf '[review]\nunreadable-threads = "block"\nreviewer-identity = "distinct-login"\n' > "${cfgroot}/arsenal/config.toml"
marker='"comments":[{"id":1,"body":"<!-- arsenal-review: verdict=CLEAR head='"${HEAD}"' session=s2 -->","author_association":"MEMBER","user":{"login":"other","type":"User"}}]'
pr "${ok},\"reviews\":[],${marker},\"user\":{\"login\":\"author\"}"
st="$(python3 "${AUDIT}" --repo-root "${cfgroot}" --prs "${tmp}/prs.json" --policy after-ci-and-review --json | state review)"
[[ "${st}" != "clear" ]] || fail "unreadable-threads = block must also hold a head a marker cleared"
echo "PASS: review.unreadable-threads = block holds only a PR whose threads went unread"

# --- an `auto` tier merges on CI alone, as the presets table says (#766) ----
printf 'merge-policy = "after-ci-and-review"\n[review]\npreset = "solo-trust"\n' > "${cfgroot}/arsenal/config.toml"
pr "${ok},\"reviews\":[],\"threads\":[],\"changed_files\":1,\"files\":[{\"filename\":\"README.md\",\"additions\":1,\"deletions\":0}]"
[[ "$(python3 "${AUDIT}" --repo-root "${cfgroot}" --prs "${tmp}/prs.json" --json | state ready)" == "True" ]] \
    || fail "a low-tier PR under solo-trust (auto) must be ready on CI alone"
pr "${ok},\"reviews\":[],\"threads\":[],\"changed_files\":1,\"files\":[{\"filename\":\"src/app.py\",\"additions\":1,\"deletions\":0}]"
[[ "$(python3 "${AUDIT}" --repo-root "${cfgroot}" --prs "${tmp}/prs.json" --json | state ready)" == "False" ]] \
    || fail "a medium-tier PR under solo-trust must still wait for review"
# auto waives a review nobody wrote, never one that objects.
cr='"reviews":[{"state":"CHANGES_REQUESTED","commit_id":"'"${HEAD}"'","author_association":"MEMBER","user":{"login":"rev"}}]'
pr "${ok},${cr},\"threads\":[],\"changed_files\":1,\"files\":[{\"filename\":\"README.md\",\"additions\":1,\"deletions\":0}]"
[[ "$(python3 "${AUDIT}" --repo-root "${cfgroot}" --prs "${tmp}/prs.json" --json | state ready)" == "False" ]] \
    || fail "an auto tier must not merge past CHANGES_REQUESTED"
echo "PASS: an auto tier is ready on CI alone; other tiers still wait for review"

echo "PASS: pr_audit_test — conditions are evaluated against the head, once"
exit 0
