#!/usr/bin/env bash
# merge_ready_test.sh — one fetch, one evaluator, and no silent pass.
#
# The point of this script is that the three merge conditions stop being
# re-derived by hand in every session that merges. So what is worth pinning is
# not the verdict logic — pr_audit_test.sh owns that — but the seams where a
# wrapper quietly loses the question:
#
#   * checks fetched for the PR instead of for its HEAD SHA;
#   * a failed fetch degrading into an empty payload, which then reads as a
#     clean PR with nothing outstanding;
#   * a surface with no GitHub channel being skipped rather than handed the
#     calls to make — the failure mode `github_channel.sh` exists for.
#
# Exit: 0 PASS, 1 FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ASSETS="${SCRIPT_DIR}/../skills/init/assets"
SRC="${ASSETS}/bin/merge_ready.sh"
[[ -f "${SRC}" ]] || { echo "FAIL: merge_ready.sh not found at ${SRC}" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

HEAD=1111111111111111111111111111111111111111
OLD=2222222222222222222222222222222222222222

# Stage the real layout — bin/ beside scripts/ — with a stub channel, because
# merge_ready.sh resolves both by position relative to itself.
mkdir -p "${tmp}/bin" "${tmp}/scripts" "${tmp}/repo/arsenal"
cp "${SRC}" "${tmp}/bin/merge_ready.sh"
cp "${ASSETS}/scripts/pr_audit.py" "${tmp}/scripts/"
cp "${ASSETS}/scripts/arsenal_config.py" "${tmp}/scripts/" 2>/dev/null || true
cp "${ASSETS}/scripts/review_policy.py" "${tmp}/scripts/" 2>/dev/null || true
READY="${tmp}/bin/merge_ready.sh"

# The stub answers each REST path from a file, so a test sets the world by
# writing three files. `--detect` says `rest` so the GraphQL branch stays off.
stub() {
    cat > "${tmp}/bin/github_channel.sh" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    --slug)   echo "o/r" ;;
    --detect) echo "${STUB_CHANNEL:-rest}" ;;
    --api)
        [[ "${STUB_CHANNEL:-rest}" == "none" ]] && exit 5
        case "$3" in
            */pulls/[0-9]*/reviews*)
                case "$3" in *page=2*) cat "${STUB_DIR}/reviews.p2.json" 2>/dev/null || echo '[]' ;;
                             *) cat "${STUB_DIR}/reviews.json" ;; esac ;;
            */issues/[0-9]*/comments*) cat "${STUB_DIR}/comments.json" 2>/dev/null || exit 4 ;;
            */pulls/[0-9]*/commits*)   cat "${STUB_DIR}/commits.json" 2>/dev/null || exit 4 ;;
            */pulls/[0-9]*/files*)     cat "${STUB_DIR}/files.json" 2>/dev/null || exit 4 ;;
            */pulls/[0-9]*)         cat "${STUB_DIR}/pr.json" ;;
            */check-runs*)
                case "$3" in *page=2*) cat "${STUB_DIR}/checks.p2.json" 2>/dev/null || echo '{"check_runs":[]}' ;;
                             *) cat "${STUB_DIR}/checks.json" 2>/dev/null || exit 4 ;; esac ;;
            */commits/*/statuses*)
                [[ -f "${STUB_DIR}/status.unreadable" ]] && exit 4
                cat "${STUB_DIR}/status.json" 2>/dev/null || echo '[]' ;;
            */rules/branches/*)   cat "${STUB_DIR}/rules.json" 2>/dev/null || exit 4 ;;
            */branches/*)         cat "${STUB_DIR}/branch.json" 2>/dev/null || exit 4 ;;
            *) exit 4 ;;
        esac
        ;;
esac
STUB
    chmod +x "${tmp}/bin/github_channel.sh"
}
stub

cd "${tmp}/repo" || exit 1
git init -q -b main . && git remote add origin https://github.com/o/r.git
printf 'merge-policy = "after-ci"\n' > arsenal/config.toml

world() {  # world <head-sha-for-the-check-run>
    cat > "${tmp}/pr.json" <<JSON
{"number":42,"title":"T12","draft":false,"mergeable":true,
 "created_at":"2026-09-14T00:00:00Z","head":{"sha":"${HEAD}","ref":"arsenal/task/T12"}}
JSON
    cat > "${tmp}/checks.json" <<JSON
{"check_runs":[{"name":"ci","status":"completed","conclusion":"success","head_sha":"$1"}]}
JSON
    printf '[]\n' > "${tmp}/reviews.json"
}
run() { STUB_DIR="${tmp}" bash "${READY}" "$@" 2>&1; }

# --- the happy path, under the policy the repo actually set ------------------
world "${HEAD}"
out=$(run 42); rc=$?
[[ ${rc} -eq 0 ]] || fail "a green PR under after-ci should exit 0, got ${rc}: ${out}"
grep -q "READY" <<<"${out}" || fail "the verdict should be visible: ${out}"
echo "PASS: a green head under after-ci is ready"

# --- commit statuses and the base branch's required checks count (#762) -------
printf '[{"context":"ext-ci","state":"failure"},{"context":"ext-ci","state":"success"}]\n' > "${tmp}/status.json"
out=$(run 42); rc=$?
[[ ${rc} -ne 0 ]] || fail "a failed commit status (newest for its context) must block the merge: ${out}"
rm -f "${tmp}/status.json"
touch "${tmp}/status.unreadable"
out=$(run 42); rc=$?
[[ ${rc} -ne 0 ]] || fail "unreadable commit statuses must not read as none: ${out}"
rm -f "${tmp}/status.unreadable"
sed -i.bak 's/"created_at"/"base":{"ref":"main"},"created_at"/' "${tmp}/pr.json" && rm -f "${tmp}/pr.json.bak"
printf '{"protection":{"required_status_checks":{"contexts":["tests"]}}}\n' > "${tmp}/branch.json"
out=$(run 42); rc=$?
[[ ${rc} -ne 0 ]] || fail "a required check that has not reported must block the merge: ${out}"
grep -q "tests" <<<"${out}" || fail "the missing required check should be named: ${out}"
rm -f "${tmp}/branch.json"
world "${HEAD}"
echo "PASS: commit statuses and the branch's required checks are read"

# --- the merge commit body is printed only for a PR that may be merged -------
grep -q "merge commit body" <<<"$(run 42 --body)" || fail "--body should print the body"
body="$(run 42 --body)"
grep -q "Risk-tier" <<<"${body}" && fail "test_body_without_preset_unchanged: ${body}"
echo "PASS: --body carries the head and the policy it merged under"

# --- with review.preset, the body carries tier and review provenance -----------
printf 'merge-policy = "after-ci"\n[review]\npreset = "solo-trust"\n' > arsenal/config.toml
printf '[{"filename":"src/app.py","additions":2,"deletions":1}]\n' > "${tmp}/files.json"
printf '[{"state":"APPROVED","commit_id":"%s","user":{"login":"rb[bot]","type":"Bot"},"author_association":"NONE"}]\n' \
    "${HEAD}" > "${tmp}/reviews.json"
body="$(run 42 --body)"
grep -q "^Risk-tier: medium" <<<"${body}" && grep -q "^Reviewed-by: agent" <<<"${body}" \
    || fail "test_body_carries_tier_and_review_trailers: ${body}"
printf 'merge-policy = "after-ci"\n' > arsenal/config.toml
rm -f "${tmp}/files.json"; printf '[]\n' > "${tmp}/reviews.json"
echo "PASS: --body carries Risk-tier and Reviewed-by trailers under a review preset"

# --- checks are fetched for the head, so a stale run does not pass -----------
world "${OLD}"
out=$(run 42); rc=$?
[[ ${rc} -eq 1 ]] || fail "a check run from an earlier push must not pass the head: ${out}"
echo "PASS: the conditions are evaluated against the head sha"

# --- a fetch that fails must not become an empty, clean-looking payload ------
world "${HEAD}"
rm -f "${tmp}/checks.json"        # the stub then exits 4 for check-runs
out=$(run 42); rc=$?
[[ ${rc} -eq 1 ]] || fail "an unreadable check list must block, not read as clean: ${out}"
grep -qi "absent is not green" <<<"${out}" || fail "it should say what is missing: ${out}"
echo "PASS: a failed checks fetch blocks instead of passing silently"

# --- mergeable_state reaches the evaluator, and unknown is asked twice -------
world "${HEAD}"
sed -i.bak 's/"mergeable":true,/"mergeable":true,"mergeable_state":"behind",/' "${tmp}/pr.json"
out=$(run 42); rc=$?
[[ ${rc} -eq 1 ]] && grep -qi "behind" <<<"${out}" \
    || fail "a behind PR must not pass merge_ready: ${out}"
sed -i.bak 's/"behind"/"unknown"/' "${tmp}/pr.json"
out=$(MERGE_READY_RETRY_SLEEP=0 run 42); rc=$?
[[ ${rc} -eq 1 ]] || fail "a PR still unknown after the retry must block: ${out}"
echo "PASS: behind and unknown block through merge_ready"

# --- the policy comes from the repo, not from the script --------------------
world "${HEAD}"
printf 'merge-policy = "never"\n' > arsenal/config.toml
out=$(run 42); rc=$?
[[ ${rc} -eq 3 ]] || fail "merge-policy never should exit 3, got ${rc}: ${out}"
printf 'merge-policy = "after-ci-and-review"\n' > arsenal/config.toml
out=$(run 42); rc=$?
[[ ${rc} -eq 1 ]] || fail "after-ci-and-review with no review should exit 1: ${out}"
printf 'merge-policy = "after-ci"\n' > arsenal/config.toml
echo "PASS: the host's merge-policy decides, and never is its own exit code"

# --- a reviewer marker on the author's login reaches the evaluator (#495) ---
#     The comments and the commits' trailers have to be fetched for the reader
#     to apply reviewer-identity at all; pr_audit_test owns the rule itself.
world "${HEAD}"
python3 - "${tmp}" "${HEAD}" <<'PY'
import json, sys
d, head = sys.argv[1], sys.argv[2]
pr = json.load(open(f"{d}/pr.json"))
pr["user"] = {"login": "owner"}
json.dump(pr, open(f"{d}/pr.json", "w"))
json.dump([{"id": 5, "author_association": "OWNER", "user": {"login": "owner", "type": "User"},
            "body": f"<!-- arsenal-review: verdict=CLEAR head={head} session=session_R -->"}],
          open(f"{d}/comments.json", "w"))
json.dump([{"sha": head, "commit": {"message": "x\n\nClaude-Session: https://claude.ai/code/session_I"}}],
          open(f"{d}/commits.json", "w"))
PY
printf 'merge-policy = "after-ci-and-review"\n[review]\nreviewer-identity = "distinct-session"\n' > arsenal/config.toml
out=$(run 42); rc=$?
[[ ${rc} -eq 0 ]] || fail "a distinct-session CLEAR on the head should make the PR ready: ${out}"
grep -q "distinct-session" <<<"${out}" || fail "the reason must say which rule cleared it: ${out}"
printf 'merge-policy = "after-ci-and-review"\n[review]\nreviewer-identity = "distinct-login"\n' > arsenal/config.toml
out=$(run 42); rc=$?
[[ ${rc} -eq 1 ]] || fail "under distinct-login the author's own marker must not clear: ${out}"
printf 'merge-policy = "after-ci-and-review"\n' > arsenal/config.toml
out=$(run 42); rc=$?
[[ ${rc} -eq 0 ]] || fail "with the key unset (distinct-session) the distinct-session CLEAR should clear: ${out}"
printf 'merge-policy = "after-ci-and-review"\n[review]\nreviewer-identity = "anyone"\n' > arsenal/config.toml
run 42 >/dev/null; rc=$?
[[ ${rc} -eq 2 ]] || fail "an unknown reviewer-identity must exit 2, got ${rc}"
rm -f "${tmp}/comments.json" "${tmp}/commits.json"
printf 'merge-policy = "after-ci"\n' > arsenal/config.toml
echo "PASS: merge_ready fetches the markers and trailers reviewer-identity needs"

# --- a response over the 128 KiB environment-string limit still evaluates ---
#     Review bots post comments of tens of KiB each; passed through the
#     environment, they made execve fail with "Argument list too long" (exit 2).
#     The verdict hangs on the comments (a review marker among them), so a
#     response that went missing would fail this rather than pass it.
world "${HEAD}"
printf 'merge-policy = "after-ci-and-review"\n[review]\nreviewer-identity = "distinct-login"\n' > arsenal/config.toml
python3 - "${tmp}" "${HEAD}" <<'PY'
import json, sys
d, head = sys.argv[1], sys.argv[2]
pr = json.load(open(f"{d}/pr.json"))
pr["user"] = {"login": "owner"}
json.dump(pr, open(f"{d}/pr.json", "w"))
comments = [{"id": i, "user": {"login": "bot[bot]", "type": "Bot"}, "body": "x" * 4096}
            for i in range(59)]
comments.append({"id": 59, "author_association": "MEMBER",
                 "user": {"login": "reviewer", "type": "User"},
                 "body": f"<!-- arsenal-review: verdict=CLEAR head={head} session=s -->"})
json.dump(comments, open(f"{d}/comments.json", "w"))
PY
out=$(run 42); rc=$?
[[ ${rc} -eq 0 ]] || fail "test_large_comments_still_evaluated: got ${rc}: ${out}"
rm -f "${tmp}/comments.json"
printf 'merge-policy = "after-ci"\n' > arsenal/config.toml
echo "PASS: a payload over the environment limit is read from files"

# --- no scriptable channel is handed the calls, not skipped -----------------
out=$(STUB_CHANNEL=none STUB_DIR="${tmp}" bash "${READY}" 42 2>&1); rc=$?
[[ ${rc} -eq 5 ]] || fail "no channel should exit 5, got ${rc}"
grep -q "/repos/o/r/pulls/42" <<<"${out}" || fail "the manual route must print the calls: ${out}"
grep -q "pr_audit.py" <<<"${out}" || fail "...and how to get the verdict from them: ${out}"
echo "PASS: a surface without gh is told exactly what to ask"

# --- usage ------------------------------------------------------------------
STUB_DIR="${tmp}" bash "${READY}" >/dev/null 2>&1
[[ $? -eq 2 ]] || fail "a missing pr number should exit 2"
STUB_DIR="${tmp}" bash "${READY}" not-a-number >/dev/null 2>&1
[[ $? -eq 2 ]] || fail "a non-numeric pr should exit 2"
echo "PASS: usage errors exit 2, distinct from not-ready"

# --- every page is read, and a failed thread query fails closed --------------
# A matrix CI has more than 30 runs; a failing one on page 2 read as green. And a
# GraphQL query that failed read as "no thread state", which does not block.
world "${HEAD}"
python3 - "${tmp}" "${HEAD}" <<'PY'
import json, sys
tmp, head = sys.argv[1:3]
ok = {"name": "ci", "status": "completed", "conclusion": "success", "head_sha": head}
json.dump({"check_runs": [dict(ok, name=f"m{i}") for i in range(100)]}, open(f"{tmp}/checks.json", "w"))
json.dump({"check_runs": [dict(ok, name="m100", conclusion="failure")]}, open(f"{tmp}/checks.p2.json", "w"))
PY
out=$(run 42); rc=$?
[[ ${rc} -eq 1 ]] && grep -qi "fail" <<<"${out}" \
    || fail "a failing check run on page 2 must block: rc=${rc} ${out}"
world "${HEAD}"; rm -f "${tmp}/checks.p2.json"
python3 - "${tmp}" "${HEAD}" <<'PY'
import json, sys
tmp, head = sys.argv[1:3]
rv = {"state": "COMMENTED", "commit_id": head, "user": {"login": "a"}}
json.dump([dict(rv) for _ in range(100)], open(f"{tmp}/reviews.json", "w"))
json.dump([{"state": "CHANGES_REQUESTED", "commit_id": head, "author_association": "MEMBER", "user": {"login": "b"}}],
          open(f"{tmp}/reviews.p2.json", "w"))
PY
out=$(run 42); rc=$?
grep -q "review: changes-requested" <<<"${out}" \
    || fail "a changes-requested review on page 2 must be read: rc=${rc} ${out}"
rm -f "${tmp}/reviews.p2.json"; printf '[]\n' > "${tmp}/reviews.json"
world "${HEAD}"
mkdir -p "${tmp}/fakebin"
cat > "${tmp}/fakebin/gh" <<'GH'
#!/usr/bin/env bash
[[ -n "${FAKE_GH_FAIL:-}" ]] && exit 1
printf '%s\n' '{"id":"T1","resolved":true}' '{"id":"T2","resolved":false}'
GH
chmod +x "${tmp}/fakebin/gh"
out=$(PATH="${tmp}/fakebin:${PATH}" STUB_CHANNEL=gh run 42); rc=$?
grep -q "review: unresolved" <<<"${out}" \
    || fail "an open thread read through GraphQL must be read: rc=${rc} ${out}"
out=$(FAKE_GH_FAIL=1 PATH="${tmp}/fakebin:${PATH}" STUB_CHANNEL=gh run 42); rc=$?
[[ ${rc} -eq 2 ]] && grep -qi "review threads" <<<"${out}" \
    || fail "a failed thread query must fail closed, not read as no threads: rc=${rc} ${out}"
out=$(STUB_CHANNEL=rest run 42); rc=$?
[[ ${rc} -eq 0 ]] || fail "no GraphQL channel must stay non-blocking: rc=${rc} ${out}"
echo "PASS: merge_ready reads every page and fails closed on threads"

echo "PASS: merge_ready_test — one fetch, one evaluator, no silent pass"
exit 0
