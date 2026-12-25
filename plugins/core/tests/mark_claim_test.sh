#!/usr/bin/env bash
# mark_claim_test.sh — mark_claim.sh marks and frees a task's issue (#774), and a
# claim_task.sh win marks it without the session doing anything.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${here}/../skills/init/assets"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
mkdir -p "$tmp/bin" "$tmp/scripts"
cp "$SRC/bin/mark_claim.sh" "$SRC/bin/claim_task.sh" "$tmp/bin/"
cp "$SRC/scripts/issue_for_task.py" "$SRC/scripts/task_select.py" "$SRC/scripts/arsenal_config.py" "$tmp/scripts/"
export LOG="$tmp/calls.log"
cat > "$tmp/bin/github_channel.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    --slug) echo "o/r" ;;
    --api)  echo "$2 $3 ${4:-}" >> "$LOG"
            case "$2 $3" in
                "GET /user") echo '{"login":"bot"}' ;;
                "GET /repos/o/r/issues/7") echo '{"assignees":[{"login":"bot"}]}' ;;
                "POST /repos/o/r/git/refs") [[ -n "${CHANNEL_MODE:-}" ]] && exit 5; echo '{}' ;;
                *) [[ -n "${CHANNEL_MODE:-}" ]] && exit 5; echo '{}' ;;
            esac ;;
esac
EOF
chmod +x "$tmp/bin/github_channel.sh"
repo="$tmp/repo"; git init -q -b main "$repo"; cd "$repo"
git -c user.email=t@e -c user.name=t commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git
echo '[{"number":7,"title":"T","state":"open","body":"arsenal-task: t-1","labels":[{"name":"arsenal:task"}]}]' > "$tmp/issues.json"
unset CLAUDE_CODE_REMOTE_SESSION_ID
export ARSENAL_ISSUES_JSON="$tmp/issues.json" CLAUDE_CODE_SESSION_ID=s-1

out=$(bash "$tmp/bin/mark_claim.sh" claim t-1) || fail "claim failed: $out"
grep -q '^POST /repos/o/r/issues/7/labels {"labels": \["arsenal:claimed"\]}' "$LOG" || fail "no label: $(cat "$LOG")"
grep -q '^POST /repos/o/r/issues/7/assignees {"assignees": \["bot"\]}' "$LOG" || fail "no assignee"
grep -q 'issues/7/comments .*s-1' "$LOG" || fail "no session comment"
: > "$LOG"
bash "$tmp/bin/mark_claim.sh" release t-1 >/dev/null || fail "release failed"
grep -q '^DELETE /repos/o/r/issues/7/labels/arsenal%3Aclaimed' "$LOG" || fail "label not removed: $(cat "$LOG")"
grep -q '^DELETE /repos/o/r/issues/7/assignees {"assignees": \["bot"\]}' "$LOG" || fail "assignee not removed"
out=$(bash "$tmp/bin/mark_claim.sh" claim t-unknown) || fail "unknown task should not fail"
grep -q "nothing to mark" <<<"$out" || fail "unknown task: $out"
: > "$LOG"
out=$(CHANNEL_MODE=none bash "$tmp/bin/mark_claim.sh" release t-1 2>&1); rc=$?
[[ $rc -eq 5 ]] && grep -q '^manual DELETE' <<<"$out" || fail "no channel: expected manual calls, got rc=$rc $out"
echo "PASS: mark_claim.sh marks and frees the issue"

: > "$LOG"
out=$(ARSENAL_DEFAULT_BRANCH=main ARSENAL_CLAIM_PREFIX=arsenal/claims bash "$tmp/bin/claim_task.sh" t-1 2>&1)
grep -q '^won' <<<"$out" || fail "claim did not win: $out"
grep -q 'issues/7/labels' "$LOG" || fail "a win did not mark the issue: $(cat "$LOG")"
echo "PASS: a claim_task.sh win marks the issue"
