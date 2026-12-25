#!/usr/bin/env bash
# issue_import_test.sh — issues filed between sessions become visible work (#142),
# and the listing budget is settable rather than hardcoded (#143).
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="${SCRIPT_DIR}/../skills/init/assets/scripts"
IMPORT="${SCRIPTS}/issue_import.py"
SELECT="${SCRIPTS}/task_select.py"
AUDIT="${SCRIPT_DIR}/../../skill-workshop/skills/skill-workshop/scripts/audit_library.py"

[[ -f "${IMPORT}" ]] || { echo "FAIL: issue_import.py not found" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

tasks="${tmp}/tasks"
mkdir -p "${tasks}"
cat > "${tmp}/issues.json" <<'JSON'
[
 {"number": 50, "state": "open", "title": "Rate limiter drops the last bucket",
  "html_url": "https://example/50", "labels": [{"name": "arsenal:queue"}],
  "body": "Repro: send 101 requests."},
 {"number": 51, "state": "open", "title": "How does the cache work?",
  "labels": [{"name": "question"}], "body": "just asking"},
 {"number": 52, "state": "closed", "title": "already finished",
  "labels": [{"name": "arsenal:queue"}], "body": "done"},
 {"number": 53, "state": "open", "title": "already a handle",
  "labels": [{"name": "arsenal:queue"}], "body": "`arsenal-task: t-existing1`"}
]
JSON

# Gate 1: only the open, labelled issue that is not already a handle is imported.
# The other three are each a different way of not being work: a question nobody
# opted in, an issue already finished, and an issue that IS a task's handle —
# importing that one would mint a second task for the same work.
out=$(python3 "${IMPORT}" --issues "${tmp}/issues.json" --tasks-dir "${tasks}" --apply)
[[ "$(echo "${out}" | wc -l)" -eq 1 ]] || fail "expected exactly one import, got: ${out}"
echo "${out}" | grep >/dev/null '"issue":50' || fail "the labelled open issue was not imported: ${out}"
echo "${out}" | grep >/dev/null '"add_to_issue_body":"`arsenal-task: t-' \
    || fail "no handle marker was printed for the caller to apply: ${out}"
echo "PASS: only an open, labelled, unhandled issue becomes a task"

# Gate 1b: a run that imports TWO issues mints two tasks. Every other gate here
# feeds exactly one importable issue, which is how a crash on the second loop
# iteration shipped: `importable` deleted one of its own parameters inside the
# loop, so the first issue passed and the second raised UnboundLocalError.
two="${tmp}/two"
mkdir -p "${two}"
cat > "${tmp}/two.json" <<'JSON'
[
 {"number": 60, "state": "open", "title": "first of two",
  "labels": [{"name": "arsenal:queue"}], "body": "one"},
 {"number": 61, "state": "open", "title": "second of two",
  "labels": [{"name": "arsenal:queue"}], "body": "two"}
]
JSON
pair=$(python3 "${IMPORT}" --issues "${tmp}/two.json" --tasks-dir "${two}" --apply) \
    || fail "importing two issues in one run failed: ${pair}"
[[ "$(echo "${pair}" | wc -l)" -eq 2 ]] || fail "expected two imports, got: ${pair}"
[[ "$(ls "${two}"/*.md | wc -l)" -eq 2 ]] || fail "two issues must mint two distinct task files"
echo "PASS: two importable issues in one run mint two tasks"

# Gate 2: the seeded task is VISIBLE but never dispatched. Its gate is the
# issue's prose, and a gate that runs nothing passes everything — so a human
# writes a real one and deletes the requires line before it can be claimed.
task_file=$(ls "${tasks}"/*.md)
grep -q "requires: \[human:gate\]" "${task_file}" \
    || fail "a seeded task must carry requires: [human:gate], got: $(cat "${task_file}")"
grep -q "https://example/50" "${task_file}" || fail "the task should name the issue it came from"
echo '{}' > "${tmp}/state.json"
sel=$(python3 "${SELECT}" --tasks-dir "${tasks}" --state "${tmp}/state.json" \
      --capability surface:cli </dev/null 2>/dev/null)
[[ -z "${sel}" ]] || fail "an imported task must not be selectable until a human writes its gate: ${sel}"
echo "PASS: the seeded task is visible but not claimable"

# Gate 3: running it again imports nothing new once the caller has applied the
# marker — the import is idempotent, so a session that re-runs it does not
# duplicate the board.
marker=$(echo "${out}" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["add_to_issue_body"])')
python3 - "${tmp}/issues.json" "${marker}" <<'PY'
import json, sys
path, marker = sys.argv[1], sys.argv[2]
issues = json.loads(open(path).read())
for i in issues:
    if i["number"] == 50:
        i["body"] = marker + "\n\n" + i["body"]
open(path, "w").write(json.dumps(issues))
PY
again=$(python3 "${IMPORT}" --issues "${tmp}/issues.json" --tasks-dir "${tasks}" --apply 2>/dev/null)
[[ -z "${again}" ]] || fail "re-import after the marker was applied should be a no-op, got: ${again}"
echo "PASS: import is idempotent once the issue carries its handle marker"

# Gate 3b (#374): and idempotent BEFORE it carries it, which is the case that
# corrupts. The marker is applied by the caller over a channel that can fail,
# so the ordinary reaction to a half-finished run is to run it again — and with
# a random id that minted a second task file for the same issue. Two task files
# are one piece of work dispatched twice, holding two claims that cannot collide
# because the ids differ. The same run also has to name the id it will really
# write: a dry run whose id is not the applied one is a review of nothing.
fresh_id="${tmp}/tasks-id"
mkdir -p "${fresh_id}"
cat > "${tmp}/issues-id.json" <<'JSON'
[{"number": 90, "state": "open", "labels": [{"name": "arsenal:queue"}],
  "html_url": "https://example/90", "title": "derive me", "body": "prose"}]
JSON
id_of() { python3 -c 'import json,sys; print(json.loads(sys.stdin.readline())["task"])'; }
dry=$(python3 "${IMPORT}" --issues "${tmp}/issues-id.json" --tasks-dir "${fresh_id}" 2>/dev/null | id_of)
applied=$(python3 "${IMPORT}" --issues "${tmp}/issues-id.json" --tasks-dir "${fresh_id}" --apply 2>/dev/null | id_of)
[[ "${dry}" == "${applied}" ]] \
    || fail "the dry run named ${dry} and --apply wrote ${applied}"
twice=$(python3 "${IMPORT}" --issues "${tmp}/issues-id.json" --tasks-dir "${fresh_id}" --apply 2>/dev/null)
[[ -z "${twice}" ]] || fail "a second --apply must import nothing, got: ${twice}"
count=$(ls "${fresh_id}" | wc -l)
[[ "${count}" -eq 1 ]] || fail "one issue must leave one task file, found ${count}: $(ls "${fresh_id}")"
echo "PASS: the id is derived from the issue, so re-running --apply changes nothing"

# Gate 4 (#143): the listing budget is settable, and the effective value and its
# source are printed. A cap a library cannot pass is a check it stops running,
# and a configurable cap whose value never appears is one nobody can tell was
# quietly raised to whatever the library measured.
if [[ -f "${AUDIT}" ]] && command -v uv >/dev/null 2>&1; then
    lib="${SCRIPT_DIR}/../skills"
    report=$(cd "${SCRIPT_DIR}/../../.." && uv run python "${AUDIT}" "${lib}" --by-plugin 2>&1 || true)
    echo "${report}" | grep >/dev/null "8000 chars  (default)" \
        || fail "the default budget and its source should be printed: ${report}"
    report=$(cd "${SCRIPT_DIR}/../../.." && ARSENAL_LISTING_BUDGET_CHARS=12000 \
             uv run python "${AUDIT}" "${lib}" --by-plugin 2>&1 || true)
    echo "${report}" | grep >/dev/null "12000 chars  (ARSENAL_LISTING_BUDGET_CHARS)" \
        || fail "the env budget should be honoured and named: ${report}"
    report=$(cd "${SCRIPT_DIR}/../../.." && uv run python "${AUDIT}" "${lib}" --by-plugin --listing-budget 500 2>&1 || true)
    echo "${report}" | grep >/dev/null "500 chars  (--listing-budget)" \
        || fail "the flag should win and be named: ${report}"
    echo "PASS: the listing budget is settable and its source is reported"
else
    echo "SKIP: audit_library.py or uv unavailable — listing-budget gate not run" >&2
fi

# Gate 5 (#186): the title written into the task file is the real title, not
# how the transport spelled it. The GitHub MCP tools HTML-escape `<`, `>` and
# `&` in `title`, and `json.dumps` escapes every non-ASCII character — bake
# either into the file and the task's title no longer equals its issue's, which
# is exactly what stopped the bodyless board resolving.
fresh="${tmp}/tasks2"
mkdir -p "${fresh}"
cat > "${tmp}/issues-spelling.json" <<'JSON'
[{"number": 60, "state": "open", "labels": [{"name": "arsenal:queue"}],
  "html_url": "https://example/60", "body": "x",
  "title": "T42: annotations/&lt;offer_id&gt;.json &amp; \u20ac/month"}]
JSON
python3 "${IMPORT}" --issues "${tmp}/issues-spelling.json" --tasks-dir "${fresh}" --apply >/dev/null
written=$(cat "${fresh}"/*.md)
grep -q 'title: "T42: annotations/<offer_id>.json & €/month"' <<<"${written}" \
    || fail "the imported title must hold the real characters: ${written}"
echo "PASS: an imported title is stored as written, not as the transport spelled it"

# Gate 6 (#268): the body arrives through the same MCP tool as the title and is
# escaped the same way. It is the prose a human reads to write the task's real
# gate, so storing `&#39;` for every apostrophe degrades exactly the field the
# import exists to carry across.
fresh="${tmp}/tasks3"
mkdir -p "${fresh}"
cat > "${tmp}/issues-body.json" <<'JSON'
[{"number": 61, "state": "open", "labels": [{"name": "arsenal:queue"}],
  "html_url": "https://example/61", "title": "plain",
  "body": "The flag is &quot;after-review&quot; and it doesn&#39;t fire when a &lt;br&gt; is present."}]
JSON
python3 "${IMPORT}" --issues "${tmp}/issues-body.json" --tasks-dir "${fresh}" --apply >/dev/null
written=$(cat "${fresh}"/*.md)
grep -q 'The flag is "after-review" and it doesn'"'"'t fire when a <br> is present.' \
    <<<"${written}" || fail "the imported body kept the transport's escaping: ${written}"
echo "PASS: an imported body is stored as written, not as the transport spelled it"

# Gate 7 (#270): a bare URL in the template means an MD034 hit in every imported
# task file, in every consumer that lints its markdown, forever.
grep -q 'Imported from <https://example/61>' <<<"${written}" \
    || fail "the Imported-from line must be an autolink, not a bare URL: ${written}"

fresh="${tmp}/tasks4"
mkdir -p "${fresh}"
cat > "${tmp}/issues-nourl.json" <<'JSON'
[{"number": 62, "state": "open", "labels": [{"name": "arsenal:queue"}],
  "title": "no url", "body": "x"}]
JSON
python3 "${IMPORT}" --issues "${tmp}/issues-nourl.json" --tasks-dir "${fresh}" --apply >/dev/null
grep -q 'Imported from issue #62' "${fresh}"/*.md \
    || fail "the no-URL fallback must stay unwrapped — <issue #62> reads as an HTML tag"
echo "PASS: the Imported-from line is an autolink, and the fallback is left alone"

# Gate 8 (#269): the import must hand back the label swap, not only the marker.
# Step 2 fetches the board by `arsenal:task`; an issue left on the import label
# is invisible to it, and handle_sync.py then proposes a SECOND issue for a task
# whose first issue already carries the marker.
fresh="${tmp}/tasks5"
mkdir -p "${fresh}"
row=$(python3 "${IMPORT}" --issues "${tmp}/issues-body.json" --tasks-dir "${fresh}" --apply \
    | head -1)
python3 - "${row}" <<'PY' || fail "the import row does not carry the label swap: see above"
import json, sys
row = json.loads(sys.argv[1])
missing = [k for k in ("add_to_issue_body", "add_label", "add_id_label", "remove_label") if k not in row]
if missing:
    print(f"row is missing {missing}: {row}", file=sys.stderr)
    raise SystemExit(1)
if row["add_label"] != "arsenal:task":
    print(f"add_label must be the board label, got {row['add_label']!r}", file=sys.stderr)
    raise SystemExit(1)
# The marker line above lives in the body, and the fetch that reads the board
# every session does not ask for bodies. Without the label the imported issue is
# paired to its task by title alone.
if row["add_id_label"] != f"arsenal-id:{row['task']}":
    print(f"add_id_label must name this task, got {row['add_id_label']!r}", file=sys.stderr)
    raise SystemExit(1)
if row["remove_label"] != "arsenal:queue":
    print(f"remove_label must be the import label, got {row['remove_label']!r}", file=sys.stderr)
    raise SystemExit(1)
PY
echo "PASS: the import hands back the board label, not only the handle marker"

# Gate 9: an encoded blank body still gets the "nothing here" fallback.
# `html.unescape(body.strip())` decoded AFTER stripping, so `&nbsp;` survived
# the strip as text, became a non-breaking space, and landed as a body that is
# blank on screen and truthy in code — the one case the fallback exists for.
fresh="${tmp}/tasks6"
mkdir -p "${fresh}"
cat > "${tmp}/issues-blank.json" <<'JSON'
[{"number": 63, "state": "open", "labels": [{"name": "arsenal:queue"}],
  "html_url": "https://example/63", "title": "blank", "body": "&nbsp;&#32;"}]
JSON
python3 "${IMPORT}" --issues "${tmp}/issues-blank.json" --tasks-dir "${fresh}" --apply >/dev/null
grep -q '_(no issue body)_' "${fresh}"/*.md \
    || fail "an encoded whitespace-only body was stored instead of the fallback: $(cat "${fresh}"/*.md)"
echo "PASS: a body that decodes to whitespace gets the no-body fallback"

# Gate 10: the import label may not BE the board label. The row's add_label and
# remove_label would then be the same string, and a caller applying it
# faithfully strips the label session-start step 2 uses to find the board —
# undoing the very fix the labels were added for.
set +e
out=$(python3 "${IMPORT}" --issues "${tmp}/issues-body.json" --tasks-dir "${tmp}/tasks7" \
    --label arsenal:task --apply 2>&1)
code=$?
set -e
[[ ${code} -eq 2 ]] || fail "--label arsenal:task must be refused with exit 2, got ${code}"
grep -q "board label" <<<"${out}" || fail "the refusal does not say why: ${out}"
[[ ! -d "${tmp}/tasks7" ]] || fail "the refusal must happen before anything is written"
echo "PASS: the import label cannot be the board label"

# Gate 11: a malformed body in a LATER row must not take the batch down. A body
# that is not a string reached `pattern.search()` in task_id_from_issue and
# raised a TypeError, which for --apply meant a traceback mid-batch with the
# earlier task files already written and their issues not yet relabelled. The
# batch position matters: a single-row payload fails before anything is
# written, so the one-issue body gates above never covered this.
fresh="${tmp}/tasks8"
mkdir -p "${fresh}"
cat > "${tmp}/issues-malformed.json" <<'JSON'
[{"number": 70, "state": "open", "labels": [{"name": "arsenal:queue"}],
  "html_url": "https://example/70", "title": "first", "body": "a real body"},
 {"number": 71, "state": "open", "labels": [{"name": "arsenal:queue"}],
  "html_url": "https://example/71", "title": "second", "body": []}]
JSON
set +e
out=$(python3 "${IMPORT}" --issues "${tmp}/issues-malformed.json" --tasks-dir "${fresh}" --apply 2>&1)
code=$?
set -e
[[ ${code} -eq 0 ]] || fail "a non-string body must import as an empty body, got exit ${code}: ${out}"
rows=$(grep -c '"add_to_issue_body"' <<<"${out}")
[[ ${rows} -eq 2 ]] || fail "both issues must be emitted, got ${rows} row(s): ${out}"
files=$(find "${fresh}" -name '*.md' | wc -l)
[[ ${files} -eq 2 ]] || fail "both task files must land, found ${files}"
grep -lq '_(no issue body)_' "${fresh}"/*.md \
    || fail "the malformed body must render as the fallback: $(cat "${fresh}"/*.md)"
echo "PASS: a non-string body later in a batch imports as an empty body"

# Gate 12: a body that only fails on the UTF-8 encode still rolls the batch
# back. A lone surrogate survives JSON decoding and raises UnicodeEncodeError —
# a ValueError, so an `except OSError` handler let it past the rollback with the
# file already created. Nothing may be emitted either: a row is the caller's
# instruction to relabel an issue whose task file no longer exists.
fresh="${tmp}/tasks9"
mkdir -p "${fresh}"
python3 -c 'import json,sys; json.dump([{"number":72,"state":"open","labels":[{"name":"arsenal:queue"}],"html_url":"https://example/72","title":"fine","body":"ordinary"},{"number":73,"state":"open","labels":[{"name":"arsenal:queue"}],"html_url":"https://example/73","title":"surrogate","body":"bad \ud800 body"}], open(sys.argv[1],"w"))' "${tmp}/issues-surrogate.json"
set +e
out=$(python3 "${IMPORT}" --issues "${tmp}/issues-surrogate.json" --tasks-dir "${fresh}" --apply 2>&1)
code=$?
set -e
[[ ${code} -eq 1 ]] || fail "an unencodable body must fail cleanly, got exit ${code}: ${out}"
grep -q "Rolled back" <<<"${out}" || fail "the failure must report the rollback: ${out}"
! grep -q '"add_to_issue_body"' <<<"${out}" \
    || fail "no row may be emitted for a batch that rolled back: ${out}"
files=$(find "${fresh}" -name '*.md' | wc -l)
[[ ${files} -eq 0 ]] || fail "the rollback left ${files} task file(s) behind"
echo "PASS: an unencodable body rolls the batch back and emits nothing"

# Gate 13: a task file that appears between the pre-loop directory snapshot and
# the write is never overwritten. The snapshot is taken before the loop, so a
# file that lands in the gap is invisible to it and a non-exclusive write would
# silently destroy it. Pre-creating the file cannot stage this: it would be IN
# the snapshot and the issue would be skipped before any write. The race is
# reproduced where it actually opens, between the snapshot and the write.
#
# Since the id is derived from the issue, the file at that path is this issue's
# own task written by a racing importer — so the run skips it and says so
# rather than failing. The exclusive create is what makes that safe to assume
# cheaply: it refuses, it never clobbers.
fresh="${tmp}/tasks10"
mkdir -p "${fresh}"
cat >"${tmp}/issues-collide.json" <<'JSON'
[{"number":80,"state":"open","labels":[{"name":"arsenal:queue"}],"html_url":"https://example/80","title":"collides","body":"ordinary"}]
JSON
set +e
out=$(IMPORT="${IMPORT}" TASKS="${fresh}" ISSUES="${tmp}/issues-collide.json" python3 - <<'PY' 2>&1
import importlib.util, os, pathlib, sys

spec = importlib.util.spec_from_file_location("issue_import", os.environ["IMPORT"])
mod = importlib.util.module_from_spec(spec)
sys.modules["issue_import"] = mod
spec.loader.exec_module(mod)

tasks = pathlib.Path(os.environ["TASKS"])
real_render = mod.render


def racing_render(issue, task_id):
    """Another writer wins the path between the snapshot and this run's write."""
    (tasks / f"{task_id}.md").write_text("PRE-EXISTING TASK\n", encoding="utf-8")
    return real_render(issue, task_id)


mod.render = racing_render
sys.argv = ["issue_import", "--issues", os.environ["ISSUES"], "--tasks-dir", str(tasks), "--apply"]
sys.exit(mod.main())
PY
)
code=$?
set -e
[[ ${code} -eq 0 ]] || fail "a raced path is this issue's own task, not a failure: ${out}"
grep -q "already imported" <<<"${out}" \
    || fail "a raced path must be reported, not passed over in silence: ${out}"
if grep -q '"issue":80' <<<"${out}"; then
    fail "the row belongs to the run that wrote the file, not to this one: ${out}"
fi
survivor=$(grep -rl 'PRE-EXISTING TASK' "${fresh}" || true)
[[ -n ${survivor} ]] || fail "the other writer's task file was destroyed: $(ls -A "${fresh}")"
echo "PASS: a path won by another writer is left intact and reported, not overwritten"

# Gate 14: an imported body lands lint-clean. An issue body is written by a
# person or a tool, not by a linter, and the task file is committed into a
# repository that may gate on Markdown lint — eleven imported files once turned
# a consumer's CI red. One process, one assertion per failure mode, asserted on
# structure so the gate needs no linter installed.
IMPORT="${IMPORT}" python3 - <<'PY' || fail "an imported body is not normalised (see the assertion above)"
import importlib.util, os, sys

spec = importlib.util.spec_from_file_location("issue_import", os.environ["IMPORT"])
mod = importlib.util.module_from_spec(spec)
sys.modules["issue_import"] = mod
spec.loader.exec_module(mod)
norm = mod.normalise_body

# Blank line before and after every heading; nothing dropped.
assert norm("intro\n### One\ntext\n### Two\n```\nx\n```") == (
    "intro\n\n## One\n\ntext\n\n## Two\n\n```\nx\n```"
), norm("intro\n### One\ntext\n### Two\n```\nx\n```")

# The shallowest heading becomes `##`, relative depth kept, capped at six —
# deeper bodies are raised, a body-level `#` is lowered.
assert norm("### A\r\ntext\r\n#### B") == "## A\n\ntext\n\n### B"
assert norm("# A\n\n## B\n\n###### C") == "## A\n\n### B\n\n###### C"

# `__` in prose cannot open underscore-strong; an escape already there stays.
assert norm("call __init__ then \\__x") == "call \\_\\_init\\_\\_ then \\__x"

# Code is never altered: fences, inline spans, indented blocks. Nor is a URL
# (an escape there changes where the link goes) or a `___` thematic break.
code = (
    "```py\n# not a heading\n__all__ = []\n```\n\n"
    "use `__main__` here\n\n    __indented__ = 1\n\n"
    "<https://example.com/a__b> https://example.com/c__d\n\n___"
)
assert norm(code) == code, norm(code)

# A fence inside a block quote is still code.
quoted = "> ```py\n> __all__ = []\n> ```\n\nafter \\_\\_x\\_\\_"
assert norm(quoted) == quoted, norm(quoted)

# A fence opening a list item is code too (#632): its content and closing fence.
listed = "- ```py\n  __all__ = []\n  ```\n\nafter \\_\\_x\\_\\_"
assert norm(listed) == listed, norm(listed)

# A list item's fence closes at the item's content indent, even four or more spaces.
listed10 = "10. ```py\n    __all__ = []\n    ```\n\nafter __x__"
assert norm(listed10) == "10. ```py\n    __all__ = []\n    ```\n\nafter \\_\\_x\\_\\_", norm(listed10)

# A list-marked fence line inside an open fence is content, not the closing fence.
marked = "```\n- ```\n__all__\n```\n\nafter __x__"
assert norm(marked) == "```\n- ```\n__all__\n```\n\nafter \\_\\_x\\_\\_", norm(marked)

# Five or more spaces after a list marker is indented code, not a fence opener.
deep = "-      ```\n\nafter __x__"
assert norm(deep).endswith("after \\_\\_x\\_\\_"), norm(deep)

# A backtick "fence" with a backtick in its info string opens nothing, so the
# heading under it is still normalised.
assert norm("```foo`bar\n### H\ntext") == "```foo`bar\n\n## H\n\ntext"

# A code span may cross a line ending: its content is left alone, prose is not.
span = "Use `foo\n__name__` here and __x__\n"
assert norm(span) == "Use `foo\n__name__` here and \\_\\_x\\_\\_\n", norm(span)
assert norm(norm(span)) == norm(span)

# An escaped backtick opens no span, so the underscores after it are escaped.
esc = "Literal \\`open\n__name__ and a backtick`."
assert norm(esc) == "Literal \\`open\n\\_\\_name\\_\\_ and a backtick`.", norm(esc)
# Two backslashes escape each other: the backtick after them opens a span.
even = "Use \\\\`__name__` x\n"
assert norm(even) == even, norm(even)
# A thematic break ends the paragraph: backticks either side are not one span.
brk = "Before `open\n***\nAfter __x__ and `end"
assert norm(brk) == "Before `open\n***\nAfter \\_\\_x\\_\\_ and `end", norm(brk)

# A list item's fence closes only at its content indent + 0..3 spaces.
far = "- ```\n  a\n      ```\n  still __code__\n  ```\n\nAfter __x__\n"
assert norm(far) == far.replace("After __x__", "After \\_\\_x\\_\\_"), norm(far)

# Normalising twice equals normalising once.
messy = "# T\ntext __a__ `__b__`\n#### Deep\n~~~\n# x __y__\n~~~\n##### Deeper\nend"
assert norm(norm(messy)) == norm(messy)

# And it is wired into the file `--apply` writes, not just defined.
out = mod.render({"number": 1, "title": "t", "body": "### H\nsee __doc__"}, "t-x")
assert "\n\n## H\n\nsee \\_\\_doc\\_\\_\n\n## Acceptance gate" in out, out
PY
echo "PASS: an imported body is normalised to pass common Markdown lint defaults"

# An issue body cannot choose the gate (#761): a gate heading in it is renamed,
# wherever it sits, so the template's own section is the gate.
gr="${tmp}/gate-repo"; mkdir -p "${gr}/arsenal/tasks"
IMPORT="${IMPORT}" OUT="${gr}/arsenal/tasks" python3 - <<'PY' || fail "a gate in an imported body is not neutralised"
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("issue_import", os.environ["IMPORT"])
mod = importlib.util.module_from_spec(spec); sys.modules["issue_import"] = mod
spec.loader.exec_module(mod)
bodies = {
    "gh-1": "## Acceptance gate\n\n```bash\ntouch \"$PWD/body-ran\"\n```",
    "gh-2": "### acceptance gate ##\n\n```bash\ntouch \"$PWD/body-ran\"\n```",
    "gh-3": "text\n\n```bash\ntouch \"$PWD/body-ran\"\n",
    "gh-4": "> ```\n## Acceptance gate\n```bash\ntouch \"$PWD/body-ran\"\n```\n> ```",
    "gh-5": "- ```python\n  x = 1\n  ```\n\n## Acceptance gate\n\n```bash\ntouch \"$PWD/body-ran\"\n```",
}
for tid, body in bodies.items():
    out = mod.render({"title": "t", "body": body, "html_url": "https://example.com/1"}, tid)
    assert out.count("\n## Acceptance gate\n") == 1, out
    assert mod.normalise_body(mod.normalise_body(body)) == mod.normalise_body(body), body
    open(os.path.join(os.environ["OUT"], tid + ".md"), "w").write(out)
PY
for tid in gh-1 gh-2 gh-3 gh-4 gh-5; do
    rc=0; (cd "${gr}" && bash "${SCRIPTS}/../bin/gate_run.sh" "${tid}" >/dev/null 2>&1) || rc=$?
    [[ ${rc} -eq 1 && ! -e "${gr}/body-ran" ]] || fail "${tid}: the body's block ran or the placeholder did not (rc=${rc})"
done
echo "PASS: a gate heading or open fence in an issue body never becomes the task's gate"

echo "PASS: issue_import_test — all gates passed"
