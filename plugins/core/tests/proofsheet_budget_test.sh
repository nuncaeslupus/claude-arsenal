#!/usr/bin/env bash
# proofsheet size budget: the shared page core (page-core.css + page-core.js,
# unminified) stays within 64 KB, proofsheet.py within 900 lines, and proofsheet.py
# needs nothing at runtime beyond the standard library, `markdown` and the bundle's
# own scripts. Past either number the feature belongs to a richer review tool.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
S="$ROOT/plugins/core/skills/init/assets/scripts"
CORE_MAX=$((64 * 1024))
LINES_MAX=900
fail=0

core=$(($(wc -c <"$S/page-core.css") + $(wc -c <"$S/page-core.js")))
if [ "$core" -gt "$CORE_MAX" ]; then
  echo "FAIL page core is $core bytes; the budget is $CORE_MAX" >&2
  fail=1
fi
lines=$(wc -l <"$S/proofsheet.py")
if [ "$lines" -gt "$LINES_MAX" ]; then
  echo "FAIL proofsheet.py is $lines lines; the budget is $LINES_MAX" >&2
  fail=1
fi
extra=$(python3 - "$S" <<'PY'
import ast, sys
from pathlib import Path
s = Path(sys.argv[1])
own = {p.stem for p in s.glob("*.py")} | {"markdown"}
tree = ast.parse((s / "proofsheet.py").read_text(encoding="utf-8"))
mods = set()
for n in ast.walk(tree):
    if isinstance(n, ast.Import):
        mods |= {a.name.split(".")[0] for a in n.names}
    elif isinstance(n, ast.ImportFrom) and n.module and not n.level:
        mods.add(n.module.split(".")[0])
print(" ".join(sorted(m for m in mods if m not in own and m not in sys.stdlib_module_names)))
PY
)
if [ -n "$extra" ]; then
  echo "FAIL proofsheet.py imports a new runtime dependency: $extra" >&2
  fail=1
fi
[ "$fail" -eq 0 ] && echo "ok proofsheet budget: page core $core/$CORE_MAX bytes, proofsheet.py $lines/$LINES_MAX lines"
exit "$fail"
