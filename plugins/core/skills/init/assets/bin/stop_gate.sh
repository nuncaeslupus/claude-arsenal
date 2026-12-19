#!/usr/bin/env bash
# Stop hook, registered by /init: run the declared gate before a session stops.
#
# A session that edits code and ends its turn without running the gate leaves
# "done" resting on the model's memory. This makes it a check: when the tree
# holds changes the gate has not passed on, it runs fast_gate.sh (preflight-gate,
# else host-gate) and, on failure, blocks the stop with exit 2 and the tail of
# the output, so the session fixes it or says why it cannot. Exit 1 would not
# block — Claude Code treats only 2 as "keep going".
#
# Cheap when there is nothing to check:
#   - `stop-gate = "off"` in arsenal/config.toml          -> exit 0
#   - no change against the base branch, committed or not -> exit 0
#   - the gate already passed on this exact tree state    -> exit 0
#   - no gate declared (fast_gate prints `gate: none`)    -> exit 0
# A pass is recorded in tmp/arsenal-gate/stop-pass, keyed on HEAD, the diff
# against it and the untracked files, so a turn that changed nothing since the
# last pass does not rerun the suite.
#
# Never a trap: after MAX_BLOCKS consecutive blocks on the same tree state the
# stop goes through, so a gate that cannot pass here (a missing toolchain, a
# flaky test) costs two retries, not the session.
#
# Exit: 0 to allow the stop; 2 to block it with the reason on stderr.

set -uo pipefail

MAX_BLOCKS=2

payload="$(cat 2>/dev/null || true)"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
cd "${root}" || exit 0

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v cygpath >/dev/null 2>&1 && here="$(cygpath -m "${here}")"
command -v python3 >/dev/null 2>&1 || exit 0

mode="$(python3 "${here}/../scripts/arsenal_config.py" --repo-root "${root}" --get stop-gate 2>/dev/null)" || mode="auto"
[[ "${mode}" == "off" ]] && exit 0

# Anything changed against the base branch, committed, staged, unstaged or new?
base=""
for ref in origin/HEAD origin/main origin/master; do
    base="$(git merge-base HEAD "${ref}" 2>/dev/null)" && break
done
untracked="$(git ls-files --others --exclude-standard 2>/dev/null)"
if [[ -n "${base}" ]]; then
    changed="$(git diff --name-only "${base}" 2>/dev/null)"
else
    changed="$(git diff --name-only HEAD 2>/dev/null)"
fi
[[ -z "${changed}${untracked}" ]] && exit 0

state="$( { git rev-parse HEAD; git diff HEAD; printf '%s\n' "${untracked}"; } 2>/dev/null \
    | git hash-object --stdin)"
dir="${root}/tmp/arsenal-gate"
pass_file="${dir}/stop-pass"
block_file="${dir}/stop-blocks"
[[ -f "${pass_file}" && "$(cat "${pass_file}")" == "${state}" ]] && exit 0

# Same state blocked MAX_BLOCKS times already: let the stop through.
blocks=0
if [[ -f "${block_file}" ]] && [[ "$(sed -n 1p "${block_file}")" == "${state}" ]]; then
    blocks="$(sed -n 2p "${block_file}")"
    [[ "${blocks}" =~ ^[0-9]+$ ]] || blocks=0
fi
if (( blocks >= MAX_BLOCKS )); then
    exit 0
fi

out="$(bash "${here}/fast_gate.sh" 2>&1)"
rc=$?
mkdir -p "${dir}"
if (( rc == 0 )); then
    printf '%s\n' "${state}" > "${pass_file}"
    rm -f "${block_file}"
    exit 0
fi

printf '%s\n%s\n' "${state}" "$((blocks + 1))" > "${block_file}"
{
    echo "stop_gate: the repo's gate failed (exit ${rc}) on the changes in this tree."
    echo "Fix what it reports and stop again, or say plainly why it cannot pass here."
    echo "(Block $((blocks + 1)) of ${MAX_BLOCKS} on this tree state; set stop-gate = \"off\" in arsenal/config.toml to disable.)"
    echo "--- last lines of the gate output ---"
    printf '%s\n' "${out}" | tail -n 40
} >&2
: "${payload}"
exit 2
