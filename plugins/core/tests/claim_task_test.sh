#!/usr/bin/env bash
# claim_task_test.sh — the claim ref IS the lock, so the key must not be movable.
#
# The attempt suffix exists because a sandboxed session cannot delete a claim
# ref, so a crashed claim would otherwise block a task forever. But the escape
# hatch and the lock shared a key: any attempt other than 1 targets a ref nobody
# contends for, so GitHub's 422-on-existing-ref — the entire arbitration — is
# evaluated against the wrong name and a retry reports `won` while another
# session holds the task.
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAIM="${SCRIPT_DIR}/../skills/init/assets/bin/claim_task.sh"
[[ -f "${CLAIM}" ]] || { echo "FAIL: ${CLAIM} not found" >&2; exit 1; }

tmpdir=$(mktemp -d)
trap 'rm -rf "${tmpdir}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

# A stub channel: --slug answers, and every ref creation is a collision (422 →
# exit 3), which is what GitHub returns when the ref already exists.
# claim_task.sh finds its channel beside itself, so stage a bin dir with the
# real script and a stub channel rather than adding a test-only hook to it.
BIN="${tmpdir}/bin"
mkdir -p "${BIN}"
cp "${CLAIM}" "${BIN}/claim_task.sh"
CLAIM="${BIN}/claim_task.sh"
STUB="${BIN}/github_channel.sh"
cat > "${STUB}" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    --slug)   echo "o/r" ;;
    --detect) echo "rest" ;;
    --api)    printf '%s' "${4:-}" > "${CLAIM_STUB_PAYLOAD:-/dev/null}"
              echo '{"message":"Reference already exists"}'; exit 3 ;;
esac
EOF
chmod +x "${STUB}"

REPO="${tmpdir}/repo"
git init -q -b main "${REPO}"
cd "${REPO}"
git config user.email t@e.x; git config user.name T; git config commit.gpgsign false
git commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git

run() { ARSENAL_DEFAULT_BRANCH=main bash "${CLAIM}" "$@" 2>&1; }

# --- 1: a contended base ref is reported lost, not won ---
out=$(run t-lock1); rc=$?
[[ "${out}" == "lost" ]] || fail "a colliding claim must report lost, got '${out}' (exit ${rc})"

# --- 2: a bare retry must NOT sidestep the lock ---
out=$(run t-lock1 2); rc=$?
grep -q '^won' <<<"${out}" && fail "attempt 2 must not win a task another session holds: ${out}"
[[ ${rc} -eq 2 ]] || fail "a refused retry should exit 2 (misconfiguration), got ${rc}"
grep -qi "stale" <<<"${out}" || fail "the refusal should say what to establish first: ${out}"

# --- 3: the escape hatch still exists, but has to be asked for ---
#     A crashed claim must not block a task forever; the point is that stepping
#     past a live claim is now a deliberate act rather than a second argument.
out=$(ARSENAL_CLAIM_STALE_OK=1 ARSENAL_DEFAULT_BRANCH=main \
        bash "${CLAIM}" t-lock1 2 2>&1)
grep -qi "bypassing the base claim" <<<"${out}" || fail "the bypass should announce itself: ${out}"

# --- the ref payload is JSON, whatever the task id contains -----------------
#     Built with `printf '{"ref":"%s",...}'`, an id carrying a quote or a
#     backslash produced malformed JSON. open_task_pr.sh already builds the
#     equivalent payload with json.dumps and adversarial_review.sh charset-checks
#     the same TASK_ID, so this was the one place that did not guard the value.
payload="${tmpdir}/payload.json"
CLAIM_STUB_PAYLOAD="${payload}" run 't-quo"te' >/dev/null 2>&1
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if "quo\"te" in d["ref"] else 1)' \
    "${payload}" \
    || fail "the ref payload is not valid JSON carrying the id: $(cat "${payload}" 2>/dev/null)"
echo "PASS: the claim payload survives a task id with a quote in it"

# --- #546: serialized in-place mode refuses a dirty tree before claiming -----
#     In-place, the worker runs in this checkout and open_task_pr.sh commits it
#     with `git add -A`, so an edit of the user's already here would ride into
#     the task's PR. The precondition is checked before any claim ref exists.
SESSION="${tmpdir}/session"; mkdir -p "${SESSION}"
echo unavailable > "${SESSION}/worktree_isolation"
echo mine > "${REPO}/settings.json"
out=$(ARSENAL_SESSION_DIR="${SESSION}" CLAIM_STUB_PAYLOAD="${tmpdir}/dirty.json" run t-dirty); rc=$?
[[ ${rc} -eq 2 ]] || fail "#546: an in-place claim on a dirty tree should exit 2, got ${rc}: ${out}"
grep -q 'settings.json' <<<"${out}" || fail "#546: the refusal should name the stray path: ${out}"
[[ -e "${tmpdir}/dirty.json" ]] && fail "#546: no claim ref may be attempted on a dirty tree"
out=$(run t-dirty); rc=$?
[[ "${out}" == "lost" ]] || fail "#546: outside in-place mode a dirty tree must not block the claim: ${out}"
rm -f "${REPO}/settings.json"
out=$(ARSENAL_SESSION_DIR="${SESSION}" run t-dirty); rc=$?
[[ "${out}" == "lost" ]] || fail "#546: a clean in-place tree claims normally: ${out}"
echo "PASS: in-place mode refuses to claim over a dirty tree"

# --- #502: a refused write hands back a call whose 403 is explained ---------
#     `--detect` says `rest` when reads work; the claim POST is then refused and
#     handed back as `manual`. Repeating it with the same token answers 403, so
#     the hint has to say that is not an error and name the branch to create.
cat > "${STUB}" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    --slug)   echo "o/r" ;;
    --detect) echo "rest" ;;
    --api)    echo "channel:none"; exit 5 ;;
esac
EOF
stdout=$(ARSENAL_DEFAULT_BRANCH=main bash "${CLAIM}" t-manual 2>/dev/null); rc=$?
[[ ${rc} -eq 5 ]] || fail "#502: a handed-back claim should exit 5, got ${rc}"
grep -q '^manual POST /repos/o/r/git/refs ' <<<"${stdout}" \
    || fail "#502: stdout must stay the parseable manual line: ${stdout}"
hint=$(ARSENAL_DEFAULT_BRANCH=main bash "${CLAIM}" t-manual 2>&1 >/dev/null)
grep -q '403' <<<"${hint}" || fail "#502: the manual hint must explain a 403: ${hint}"
grep -q "branch '[^']*/t-manual'" <<<"${hint}" || fail "#502: the hint must name the branch: ${hint}"
echo "PASS: a manual claim explains 403 and names the branch to create"

# --- a missing default ref must not leak into the anchor -------------------
#     `git rev-parse <missing-ref>` echoes the ref name on stdout (rc=128), so
#     the HEAD fallback produced a two-line sha and an invalid request body.
git rev-parse --verify -q refs/remotes/origin/main >/dev/null && fail "setup: origin/main must be absent"
rm -f "${payload}"
cat > "${STUB}" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    --slug)   echo "o/r" ;;
    --detect) echo "rest" ;;
    --api)    printf '%s' "${4:-}" > "${CLAIM_STUB_PAYLOAD}"; echo '{}'; exit 0 ;;
esac
EOF
CLAIM_STUB_PAYLOAD="${payload}" run t-anchor >/dev/null 2>&1
python3 -c '
import json, re, sys
d = json.load(open(sys.argv[1]))
assert re.fullmatch(r"[0-9a-f]{40}", d["sha"]), d
' "${payload}" || fail "a missing default ref must still yield a one-line sha anchor: $(cat "${payload}")"
echo "PASS: missing default ref still yields one-line anchor"

echo "PASS: claim_task_test — all gates passed"
