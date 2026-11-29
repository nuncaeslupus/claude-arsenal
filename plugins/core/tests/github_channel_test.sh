#!/usr/bin/env bash
# github_channel_test.sh — a channel that may read but not write is not a fault.
#
# On Claude Code on the web the REST probe (GET /rate_limit) answers 200 while a
# ref creation is refused 403 by the proxy. That made `detect` say `rest`, so the
# `none` branch never ran and the `manual` fallback — written for exactly this
# surface — was unreachable. claim_task.sh then exited 2 (`error:`), which
# AGENTS.md tells the orchestrator to stop the whole loop over.
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${SCRIPT_DIR}/../skills/init/assets/bin"
[[ -f "${SRC}/github_channel.sh" ]] || { echo "FAIL: github_channel.sh not found" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

BIN="${tmp}/bin"; mkdir -p "${BIN}"
cp "${SRC}/github_channel.sh" "${SRC}/claim_task.sh" "${BIN}/"

# A `gh` that is present but not authenticated. PATH below keeps /usr/bin — a
# developer machine has a real, logged-in `gh` there, so `detect` answered `gh`
# and none of the REST cases below ran. The suite passed in CI, where there is
# no such `gh`, and failed on the machine writing the code.
cat > "${BIN}/gh" <<'EOF'
#!/usr/bin/env bash
[[ "$1 $2" == "auth status" ]] && exit 1
exit 1
EOF
chmod +x "${BIN}/gh"

# A curl stub standing in for the proxy: 200 on the read probe, 403 on any
# write, and it records the Content-Type it was handed.
cat > "${BIN}/curl" <<'EOF'
#!/usr/bin/env bash
out=""; method="GET"; url=""; ctype=""
args=("$@")
for i in "${!args[@]}"; do
    case "${args[$i]}" in
        -o) out="${args[$((i+1))]}" ;;
        -X) method="${args[$((i+1))]}" ;;
        -H) [[ "${args[$((i+1))]}" == Content-Type:* ]] && ctype="${args[$((i+1))]}" ;;
        https://*) url="${args[$i]}" ;;
    esac
done
[[ -n "${ctype}" ]] && echo "${ctype}" >> "${CURL_LOG:-/dev/null}"
if [[ "${url}" == *"/user" || "${url}" == *"/rate_limit" ]]; then
    [[ -n "${out}" ]] && echo '{"ok":true}' > "${out}"
    printf '200'; exit 0
fi
[[ -n "${out}" ]] && echo '{"message":"Write access to this GitHub API path is not permitted through this proxy."}' > "${out}"
printf '403'; exit 0
EOF
chmod +x "${BIN}/curl"

REPO="${tmp}/repo"; mkdir -p "${REPO}"
cd "${REPO}"
git init -q -b main .
git config user.email t@e.x; git config user.name T; git config commit.gpgsign false
git commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git

# `gh` must not be picked up from the real environment; PATH is stubbed so the
# detector sees only our curl.
export PATH="${BIN}:/usr/bin:/bin"
export GITHUB_TOKEN=fake
export CURL_LOG="${tmp}/ctype.log"

# --- 1: the read probe still reports a reachable channel ---
[[ "$(bash "${BIN}/github_channel.sh" --detect)" == "rest" ]] \
    || fail "a 200 on the read probe should still detect 'rest'"

# --- 2: a refused WRITE hands the call back instead of reporting a fault ---
out=$(bash "${BIN}/github_channel.sh" --api POST "/repos/o/r/git/refs" '{"ref":"x"}' 2>/dev/null); rc=$?
[[ ${rc} -eq 5 ]] || fail "a refused write must exit 5 (hand back to the model), got ${rc}"
grep -q "channel:none" <<<"${out}" || fail "the handed-back call should name the none channel: ${out}"
grep -q "POST /repos/o/r/git/refs" <<<"${out}" || fail "the handed-back call must be fully formed: ${out}"

# --- 3: writes are sent as JSON, not form-encoded ---
#     curl -d defaults to application/x-www-form-urlencoded. github.com parses
#     the raw body as JSON anyway, so this stayed invisible until a proxy in
#     front of the API refused it.
grep -q "Content-Type: application/json" "${CURL_LOG}" \
    || fail "a request body must be sent as application/json, got: $(cat "${CURL_LOG}")"

# --- 4: claim_task.sh reaches `manual`, so the session continues ---
out=$(ARSENAL_DEFAULT_BRANCH=main bash "${BIN}/claim_task.sh" t-web1 2>/dev/null); rc=$?
[[ ${rc} -eq 5 ]] || fail "claim_task.sh must exit 5 (manual), not ${rc} — exit 2 stops the whole loop"
grep -q '^manual POST /repos/o/r/git/refs' <<<"${out}" \
    || fail "claim_task.sh should print the exact call to make: ${out}"

# --- 5: a genuine server error is still a fault, not a hand-back ---
cat > "${BIN}/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
args=("$@")
for i in "${!args[@]}"; do
    case "${args[$i]}" in
        -o) out="${args[$((i+1))]}" ;;
        https://*) url="${args[$i]}" ;;
    esac
done
if [[ "${url}" == *"/user" || "${url}" == *"/rate_limit" ]]; then
    [[ -n "${out}" ]] && echo '{"ok":true}' > "${out}"; printf '200'; exit 0
fi
[[ -n "${out}" ]] && echo '{"message":"boom"}' > "${out}"
printf '500'; exit 0
EOF
chmod +x "${BIN}/curl"
bash "${BIN}/github_channel.sh" --api POST "/repos/o/r/git/refs" '{"ref":"x"}' >/dev/null 2>&1; rc=$?
[[ ${rc} -eq 4 ]] || fail "a 500 must stay a fault (exit 4), got ${rc}"

# --- 6: a proxy that answers the reachability probe itself is not a channel ---
#     On Claude Code on the web the agent proxy answers GET /rate_limit 200
#     without the request reaching GitHub with the session's credential. The
#     probe printed `rest`, and every real call afterwards came back 403 —
#     which is neither `won` nor `lost` for a claim. `none` is a handled
#     outcome; a forged `rest` is not.
cat > "${BIN}/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
args=("$@")
for i in "${!args[@]}"; do
    case "${args[$i]}" in
        -o) out="${args[$((i+1))]}" ;;
        https://*) url="${args[$i]}" ;;
    esac
done
if [[ "${url}" == *"/rate_limit" ]]; then
    [[ -n "${out}" ]] && echo '{"ok":true}' > "${out}"; printf '200'; exit 0
fi
[[ -n "${out}" ]] && echo '{"message":"Resource not accessible"}' > "${out}"
printf '403'; exit 0
EOF
chmod +x "${BIN}/curl"
[[ "$(bash "${BIN}/github_channel.sh" --detect)" == "none" ]] \
    || fail "a proxy answering the reachability probe must not read as a usable channel"

# --- 7: repo_slug survives every URL shape and never echoes a credential ---
check_slug() {  # <remote-url> <expected slug, or FAIL>
    git remote set-url origin "$1"
    local got rc; got="$(bash "${BIN}/github_channel.sh" --slug 2>/dev/null)"; rc=$?
    if [[ "$2" == FAIL ]]; then
        [[ ${rc} -ne 0 && -z "${got}" ]] || fail "slug for '$1' should fail, got '${got}'"
    else
        [[ "${got}" == "$2" ]] || fail "slug for '$1' should be '$2', got '${got}'"
    fi
}
check_slug https://github.com/o/r.git o/r
check_slug https://github.com/o/r/ o/r
check_slug https://x-access-token:SECRET@github.com/o/r.git o/r
check_slug ssh://git@ssh.github.com:443/o/r.git o/r
check_slug git@github.com:o/r.git o/r
# Any other host would be written to the same-named repo on github.com.
# An ssh alias resolves through `ssh -G`; a stub stands in for ~/.ssh/config.
SSHSTUB="$(mktemp -d)"
cat > "${SSHSTUB}/ssh" <<'STUB'
#!/bin/bash
# `Match user git` stand-in: gh-user only resolves when the remote's user is passed.
host="${@: -1}"; [[ "$*" == *"-l git"* ]] && user=git
case "${host}" in
    gh-user) [[ "${user:-}" == git ]] && echo "hostname github.com" ;;
    gh-work) echo "hostname ssh.github.com" ;;
    ghe-alias|ghe.example.com) echo "hostname ghe.example.com" ;;
esac
STUB
chmod +x "${SSHSTUB}/ssh"
PATH="${SSHSTUB}:${PATH}"
check_slug git@gh-work:o/r.git o/r
check_slug git@gh-user:o/r.git o/r          # the remote's user reaches ssh -G
check_slug ssh://git@gh-user/o/r.git o/r
check_slug git://gh-work/o/r.git FAIL       # an ssh alias never applies to git://
check_slug git@ghe-alias:o/r.git FAIL
check_slug git@unknown-alias:o/r.git FAIL
check_slug ssh://git@ghe.example.com:2222/o/r.git FAIL
check_slug https://ghe.example.com/o/r.git FAIL
check_slug https://github.com/justowner FAIL

# --- 8: only "already exists" is a lost claim; any other 422 is a fault ---
write_curl422() {
    cat > "${BIN}/curl" <<EOF2
#!/usr/bin/env bash
out=""; url=""
args=("\$@")
for i in "\${!args[@]}"; do
    case "\${args[\$i]}" in
        -o) out="\${args[\$((i+1))]}" ;;
        https://*) url="\${args[\$i]}" ;;
    esac
done
if [[ "\${url}" == *"/rate_limit" || "\${url}" == *"/user" ]]; then
    [[ -n "\${out}" ]] && echo '{"ok":true}' > "\${out}"; printf '200'; exit 0
fi
[[ -n "\${out}" ]] && echo '$1' > "\${out}"
printf '422'; exit 0
EOF2
    chmod +x "${BIN}/curl"
}
git remote set-url origin https://github.com/o/r.git
write_curl422 '{"message":"Reference already exists"}'
bash "${BIN}/github_channel.sh" --api POST "/repos/o/r/git/refs" '{"ref":"x"}' >/dev/null 2>&1; rc=$?
[[ ${rc} -eq 3 ]] || fail "'Reference already exists' must stay exit 3, got ${rc}"
write_curl422 '{"message":"Object does not exist"}'
bash "${BIN}/github_channel.sh" --api POST "/repos/o/r/git/refs" '{"ref":"x"}' >/dev/null 2>&1; rc=$?
[[ ${rc} -eq 4 ]] || fail "an invalid-sha 422 must be a fault (exit 4), got ${rc}"
out=$(ARSENAL_DEFAULT_BRANCH=main bash "${BIN}/claim_task.sh" t-422 2>&1); rc=$?
[[ ${rc} -eq 2 ]] && ! grep -q '^lost' <<<"${out}" \
    || fail "claim_task.sh must report an error, not 'lost', for a non-collision 422 (rc=${rc}): ${out}"

# --- bash 3.2: macOS runs these under /bin/bash 3.2, where ${v,,} / ${v^^} are a
#     "bad substitution" that kills the call (it broke the macOS CI leg once) ---
if grep -nE '\$\{[A-Za-z_][A-Za-z0-9_]*(,,|\^\^)' "${SCRIPT_DIR}/../skills/init/assets/bin/github_channel.sh"; then
    fail "github_channel.sh uses bash-4 case conversion; use tr for bash 3.2"
fi

echo "PASS: github_channel_test — all gates passed"
