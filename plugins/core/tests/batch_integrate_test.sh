#!/usr/bin/env bash
# batch_integrate_test.sh — batch integration (#738): merge order, conflict
# fallback, merge=union for append-only files, the selector's batch-mode rule
# and /init's .gitattributes lines.
# Exit: 0 on PASS, 1 on FAIL.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ASSETS="${SCRIPT_DIR}/../skills/init/assets"
BATCH_PY="${ASSETS}/scripts/batch_integrate.py"
INIT_SCRIPTS="${SCRIPT_DIR}/../skills/init/scripts"

fail() { echo "FAIL: $*" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# --- a base with a registry line and an append-only listing -------------------
repo="${tmp}/repo"
git init -q -b main "${repo}"
cd "${repo}"
printf 'x\n' > reg.txt
printf -- '- a\n' > list.md
printf 'list.md merge=union\n' > .gitattributes
git add -A && git commit -qm base

branch() {  # branch <name> <message> <command...>
    local name="$1" msg="$2"; shift 2
    git checkout -q -b "${name}" main
    "$@"
    git add -A && git commit -qm "${msg}"
    git checkout -q main
}
t1() { printf 't1\n' > reg.txt; printf -- '- t1\n' >> list.md; }
t2() { touch f1 f2 f3; }
t3() { printf 't3\n' > reg.txt; }
t4() { printf -- '- t4\n' >> list.md; }
branch w1 "feat: t1" t1
branch w2 "feat: t2"$'\n\nCloses #12' t2
branch w3 "feat: t3" t3
branch w4 "feat: t4"$'\n\nCloses #14' t4

out="$(python3 "${BATCH_PY}" --name batch/r1 --start main t3=w3 t4=w4 t1=w1 t2=w2)" \
    || fail "batch_integrate exited non-zero: ${out}"
python3 - "${out}" <<'PY' || exit 1
import json, sys
r = json.loads(sys.argv[1])
want = {"merged": ["t2", "t1", "t4"], "deferred": ["t3"], "closes": ["#12", "#14"]}
bad = {k: r[k] for k in want if r[k] != want[k]}
if bad:
    sys.exit(f"FAIL: got {bad}, want {want}")
PY
echo "PASS: widest first, the conflicting task deferred, every Closes collected"

[[ "$(git rev-parse --abbrev-ref HEAD)" == batch/r1 ]] || fail "not left on the batch branch"
[[ -z "$(git status --porcelain)" ]] || fail "a deferred merge left the tree dirty"
[[ "$(cat reg.txt)" == t1 ]] || fail "reg.txt should hold t1's line, the first merged"
grep -qx -- '- t1' list.md && grep -qx -- '- t4' list.md \
    || fail "merge=union should keep both appends: $(cat list.md)"
echo "PASS: the append-only listing unions; the tree is clean after the abort"

git checkout -q main
printf 'dirty\n' >> reg.txt
python3 "${BATCH_PY}" --name batch/r2 --start main t1=w1 >/dev/null 2>&1 && fail "a dirty tree must refuse"
git checkout -q -- reg.txt
python3 "${BATCH_PY}" --name batch/r2 --start main t1=nope >/dev/null 2>&1 && fail "an unknown ref must refuse"
echo "PASS: a dirty tree or an unknown branch is a usage error"

# --- selector: append-only files are shared off batch mode, not in it ----------
python3 - "${ASSETS}/scripts" <<'PY' || exit 1
import sys
sys.path.insert(0, sys.argv[1])
import task_select as ts

def task(i):
    return {"id": i, "deps": [], "priority": 0, "workspace": None, "tags": [],
            "requires": [], "status": "open", "touches": ["docs/list.md"],
            "touches_declared": True}

tasks = [task("t-a"), task("t-b")]
pr, _ = ts.select(tasks, {}, capabilities=set(), limit=2)
batch, _ = ts.select(tasks, {}, capabilities=set(), limit=2, append_only=["./docs/list.md"])
if [t["id"] for t in pr] != ["t-a"]:
    sys.exit(f"FAIL: per-task PRs must serialize a shared listing, got {pr}")
if [t["id"] for t in batch] != ["t-a", "t-b"]:
    sys.exit(f"FAIL: batch mode must not hold an append-only file, got {batch}")
PY
echo "PASS: an append-only file is shared under per-task PRs and free in batch mode"

# --- /init writes merge=union for each declared append-only file, once ---------
host="${tmp}/host"
mkdir -p "${host}/arsenal"
printf '[queue]\nappend-only = ["docs/list.md", "llms.txt"]\n' > "${host}/arsenal/config.toml"
printf '*.png binary\n' > "${host}/.gitattributes"
for _ in 1 2; do
    python3 - "${INIT_SCRIPTS}" "${host}" <<'PY' >/dev/null || exit 1
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import init
host = Path(sys.argv[2])
init._add_union_attributes(host, host / "arsenal" / "config.toml")
PY
done
want=$'*.png binary\ndocs/list.md merge=union\nllms.txt merge=union'
[[ "$(cat "${host}/.gitattributes")" == "${want}" ]] \
    || fail "unexpected .gitattributes: $(cat "${host}/.gitattributes")"
echo "PASS: /init adds merge=union per append-only file, idempotently, keeping existing lines"

echo "PASS: batch_integrate_test — all gates passed"
