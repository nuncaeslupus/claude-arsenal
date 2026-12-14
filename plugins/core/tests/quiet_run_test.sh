#!/usr/bin/env bash
# quiet_run_test.sh — quiet_run.sh must keep long output out of stdout, keep the
# command's exit status, and leave the full log on disk.
#
# The failure worth guarding is the one `| tail` has: a failing command whose
# summary reads as a pass. The other is the reverse cost: a short run that gets
# summarised loses nothing but now costs an extra read of the log.
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QR="${SCRIPT_DIR}/../skills/init/assets/bin/quiet_run.sh"
[[ -f "${QR}" ]] || { echo "FAIL: ${QR} not found" >&2; exit 1; }

tmpdir=$(mktemp -d)
trap 'rm -rf "${tmpdir}"' EXIT
export ARSENAL_LOG_DIR="${tmpdir}/logs"
fail() { echo "FAIL: $1" >&2; exit 1; }

# Short output: verbatim, exit preserved, stderr included.
out="$(bash "${QR}" short -- bash -c 'echo hello; echo oops >&2; exit 4')"; rc=$?
[[ ${rc} -eq 4 ]] || fail "short run: exit ${rc}, want 4"
[[ "${out}" == $'hello\noops' ]] || fail "short run not verbatim: ${out}"

# Long failing output: summary only, exit preserved, error line surfaced.
out="$(bash "${QR}" 'long run' -- bash -c 'for i in $(seq 1 500); do echo "line $i"; done; echo "FAILED test_x - AssertionError"; seq 501 520; exit 1')"; rc=$?
[[ ${rc} -eq 1 ]] || fail "long run: exit ${rc}, want 1"
log="${ARSENAL_LOG_DIR}/long_run.log"
[[ -f "${log}" ]] || fail "no log at ${log}"
[[ "$(wc -l < "${log}")" -eq 521 ]] || fail "log is not the full output"
grep -q "exit=1, 521 lines, [0-9]* bytes, full log: ${log}" <<<"${out}" || fail "missing header: ${out}"
grep -q "FAILED test_x" <<<"${out}" || fail "error line not surfaced"
grep -q "^line 250$" <<<"${out}" && fail "middle of the log leaked into stdout"
[[ "$(wc -l <<<"${out}")" -le 40 ]] || fail "summary too long: $(wc -l <<<"${out}") lines"

# One huge line (minified JSON) is long by bytes, not lines: summarised.
out="$(bash "${QR}" json -- bash -c 'printf "{\"k\":\"%s\"}\n" "$(head -c 20000 /dev/zero | tr "\\0" x)"')" || fail "json run failed"
[[ "${#out}" -lt 2000 ]] || fail "one-line blob printed whole (${#out} chars)"
grep -q "full log:" <<<"${out}" || fail "one-line blob not summarised"

# Stdin passes through (gate_run.sh pipes its script to `bash -s`).
out="$(echo 'echo from-stdin' | bash "${QR}" stdin -- bash -s)" || fail "stdin run failed"
[[ "${out}" == "from-stdin" ]] || fail "stdin not passed through: ${out}"

# Usage error.
bash "${QR}" nolabel 2>/dev/null; [[ $? -eq 2 ]] || fail "usage error should exit 2"

echo "PASS: quiet_run_test"
