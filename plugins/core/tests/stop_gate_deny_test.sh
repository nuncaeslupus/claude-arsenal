#!/usr/bin/env bash
# stop_gate_deny_test.sh — the session-end gate and the starter deny rules.
#
# stop_gate.sh: blocks (exit 2) only when the tree has changes the declared gate
# fails on; passes and caches otherwise; gives up after MAX_BLOCKS on one state;
# `stop-gate = "off"` silences it. init.py: writes the starter deny rules beside
# the host's own, removes only its own when `deny-rules = false`, and registers
# the Stop hook.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
assets="$here/../skills/init/assets"
init_py="$here/../skills/init/scripts/init.py"
tmp="$(mktemp -d)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

# --- stop_gate.sh on a minimal repo with the bundle copied in ---------------
repo="$tmp/repo"; mkdir -p "$repo/arsenal" "$repo/claude-arsenal"
cp -R "$assets/bin" "$assets/scripts" "$repo/claude-arsenal/"
cd "$repo" || fail "cd"
git init -q -b main . && git config user.email t@t && git config user.name t
printf 'tmp/\n' > .gitignore
mkdir -p tmp
printf 'host-gate = "echo run >> tmp/runs; test ! -f broken"\n' > arsenal/config.toml
git add -A && git commit -qm init
stop() { printf '{"session_id":"s","stop_hook_active":false}' | bash claude-arsenal/bin/stop_gate.sh 2>"$tmp/err"; }

stop || fail "clean tree must not block (rc=$?)"
echo "PASS: no changes -> no gate run"

echo x > broken
stop; rc=$?
[ "$rc" -eq 2 ] || fail "failing gate must exit 2, got $rc"
grep -q "gate failed" "$tmp/err" || fail "block message missing"
echo "PASS: failing gate blocks the stop with exit 2"

stop; [ $? -eq 2 ] || fail "second block expected"
stop || fail "third stop on the same state must go through (MAX_BLOCKS)"
echo "PASS: gives up after MAX_BLOCKS on one tree state"

rm broken; echo ok > fine
stop || fail "passing gate must allow the stop"
[ -f tmp/arsenal-gate/stop-pass ] || fail "pass not recorded"
runs=$(wc -l < tmp/runs)
stop || fail "a recorded pass on the same state must allow the stop"
[ "$(wc -l < tmp/runs)" -eq "$runs" ] || fail "gate re-ran on a state that already passed"
echo "PASS: pass recorded and reused"

printf 'host-gate = "false"\nstop-gate = "off"\n' > arsenal/config.toml
stop || fail "stop-gate = off must never block"
echo "PASS: stop-gate = off"

# --- init.py deny rules + Stop hook -----------------------------------------
r2="$tmp/r2"; mkdir -p "$r2/.claude"
printf '{"permissions":{"deny":["Bash(rm -rf /)"]}}\n' > "$r2/.claude/settings.json"
python3 "$init_py" --repo-path "$r2" >/dev/null 2>&1 || fail "init exited non-zero"
python3 - "$r2/.claude/settings.json" <<'PY' || fail "deny rules / Stop hook wrong after init"
import json, sys
s = json.load(open(sys.argv[1]))
deny = s["permissions"]["deny"]
assert deny[0] == "Bash(rm -rf /)", deny
assert "Bash(git reset --hard *)" in deny and "Read(./.env)" in deny, deny
assert not any("force-with-lease" in r for r in deny), deny
assert len(deny) == len(set(deny)), deny
assert any("stop_gate.sh" in json.dumps(e) for e in s["hooks"]["Stop"]), s["hooks"]
PY
python3 "$init_py" --repo-path "$r2" >/dev/null 2>&1 || fail "re-run exited non-zero"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["permissions"]["deny"]; assert len(d)==len(set(d)), d' \
    "$r2/.claude/settings.json" || fail "re-run duplicated deny rules"
echo "PASS: init writes starter deny rules beside the host's, idempotently, and registers Stop"

# top-level key: prepend, since the scaffolded file ends inside a [table]
python3 -c 'import sys,pathlib; p=pathlib.Path(sys.argv[1]); p.write_text("deny-rules = false\n" + p.read_text())' \
    "$r2/arsenal/config.toml"
python3 "$init_py" --repo-path "$r2" >/dev/null 2>&1 || fail "init with deny-rules=false exited non-zero"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["permissions"]["deny"]; assert d==["Bash(rm -rf /)"], d' \
    "$r2/.claude/settings.json" || fail "deny-rules=false must remove only init's rules"
echo "PASS: deny-rules = false removes only the starter set"
