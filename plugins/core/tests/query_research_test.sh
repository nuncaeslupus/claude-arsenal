#!/usr/bin/env bash
# query_research_test.sh — explore-idea's import mode maps a research file before reading it.
#
# The fixture is made up: a guide in front (with an instruction aimed at Claude),
# then a Research Buddy document. The outline must find the research's own front
# matter below the guide, list the ids a decision log cites, and skip headings
# that sit inside a quoted answer's code fence.
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO="${SCRIPT_DIR}/../skills/explore-idea/scripts/query_research.py"
FX="${SCRIPT_DIR}/fixtures/research-import/sample-research.md"
fail() { echo "FAIL: $1" >&2; exit 1; }

out=$(python3 "${RO}" "${FX}") || fail "outline exited non-zero"
want() { grep -qxF -- "$1" <<<"${out}" || fail "missing line: $1"$'\n'"${out}"; }

want "research: Shared shopping list for a small household · v1.3 · deliverable: software"
want "goal: A shared list two people can edit offline and sync later"
echo "PASS: front matter is found below a guide put in front of it"

want "rules (2 live, 1 superseded): R-SYNC-1 VALIDATED, R-UI-1 PROPOSED"
want "discarded (1): DA-Q001-1"
want "open queue (2): Q-003 Sync conflicts; Q-004 Hosting cost"
echo "PASS: rules carry their status, superseded ones are counted, not listed"

want "researched (2): Q-001, Q-002"
[[ $(grep -c "Adopted Rules  ~" <<<"${out}") -eq 1 ]] || fail "a fenced heading was counted as a section"
echo "PASS: headings inside a code fence are not sections or sessions"

want "read first: Project Specification, Deliverable Synthesis, Adopted Rules, Discarded Alternatives, Open Research Queue"
grep -qE '^  L[0-9]+-[0-9]+  Session Notes  ~[0-9]+$' <<<"${out}" || fail "sections lack line ranges"
echo "PASS: sections carry line ranges and the read-first list"

tmp=$(mktemp -d); trap 'rm -rf "${tmp}"' EXIT
printf -- '---\ntitle: How to use this file\nversion: 1\n---\n# Guide\n---\ndoc_format_version: 2\ntitle: "C# notes for #1 team"\nversion: 2  # bumped\nproject:\n    deliverable_type: software\n    final_goal: see https://x.example/a#frag\n---\n## Session Notes\n**DA-X-1.** quoted\n**R-X-1 PROPOSED.** quoted\n```yaml rule\nid: R-Q-9\nstatus: VALIDATED\n```\n## Deliverable Synthesis\n```\nunclosed\n' > "${tmp}/wrapped.md"
out=$(python3 "${RO}" "${tmp}/wrapped.md") || fail "wrapped file exited non-zero"
want "research: C# notes for #1 team · v2 · deliverable: software"
want "goal: see https://x.example/a#frag"
echo "PASS: the research's own block beats a guide's; # in a value and deep indents survive"
grep -qE "^(discarded|rules)" <<<"${out}" && fail "a quoted rule or DA outside its section was listed"
grep -q "^warning: code fence opened at L22 never closes" <<<"${out}" || fail "an unclosed fence went unreported"
echo "PASS: quoted ids outside their section are ignored; an unclosed fence is reported"

python3 "${RO}" "${SCRIPT_DIR}/no-such-file.md" >/dev/null 2>&1; [[ $? -eq 2 ]] || fail "a missing file must exit 2"
echo "PASS: a missing file exits 2"
