#!/usr/bin/env python3
"""query_research.py — a short map of a research file, so a session reads only what it needs.

explore-idea's import mode starts from a Markdown research file: output from
several chatbots, gathered by a research tool (a Research Buddy document, or a
tool that wraps one) or by hand. Such a file runs to tens of thousands of
tokens, and most of it (session notes, references, changelog) is evidence a
session only needs when a question points at it. This prints the map instead:
title and goal, each `##` section with its line range and size, and the ids a
decision log cites — rules with their status, discarded alternatives, open
queue rows and researched topics.

    query_research.py <file>

It only reads: nothing in the file is run or followed. Code fences are skipped
when finding headings, so a heading inside a quoted answer is not a section.

Exit: 0 printed; 2 usage error (no such file).
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

# The sections to read before the first question, in this order, when present.
READ_FIRST = (
    "Project Specification",
    "Deliverable Synthesis",
    "Adopted Rules",
    "Discarded Alternatives",
    "Open Research Queue",
)

H1_RE = re.compile(r"^#\s+(.*\S)\s*$")
H2_RE = re.compile(r"^##\s+(.*\S)\s*$")
FENCE_RE = re.compile(r"^(`{3,}|~{3,})(.*)$")
KEY_RE = re.compile(r"^(\s*)([A-Za-z_]+):\s*(.*?)\s*(?:#.*)?$")
RULE_BOLD_RE = re.compile(
    r"^\*\*(R-[A-Z0-9]+(?:-[A-Z0-9]+)*-\d+)\b[^*]*?\b(VALIDATED|PROPOSED|SUPERSEDED)\b"
)
DA_RE = re.compile(r"^\*\*(DA-[A-Z0-9]+(?:-[A-Z0-9]+)*)\.\*\*\s*(.*)$")
QUEUE_ROW_RE = re.compile(r"^\|\s*(Q-\d+)\s*\|\s*([^|]*?)\s*\|")
SESSION_RE = re.compile(r"^###\s+(Q-\d+)\b")


def short(text: str, limit: int = 70) -> str:
    text = re.sub(r"\s+", " ", text).strip().strip('"')
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def front_matter(lines: list[str]) -> dict[str, str]:
    """Top-level and `project.` keys of the first `---` block holding a title or version.

    A wrapper (a guide put in front of the research) can push that block below
    line 1, so every `---` pair is tried, not only the first.
    """
    for start, line in enumerate(lines):
        if line.strip() != "---":
            continue
        end = next((j for j in range(start + 1, len(lines)) if lines[j].strip() == "---"), None)
        if end is None:
            return {}
        fields: dict[str, str] = {}
        parent = ""
        for raw in lines[start + 1 : end]:
            m = KEY_RE.match(raw)
            if not m:
                continue
            indent, key, value = m.groups()
            value = value.strip("'\"")
            if not indent:
                parent = key
                fields[key] = value
            elif parent == "project" and len(indent) <= 2:
                fields[f"project.{key}"] = value
        if "title" in fields or "version" in fields:
            return {k: v for k, v in fields.items() if v and v != "null"}
    return {}


def outline(path: Path) -> str:
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    meta = front_matter(lines)

    sections: list[tuple[str, int]] = []  # (heading, 1-based line)
    h1 = ""
    rules: dict[str, str] = {}
    rule_id = ""
    das: list[tuple[str, str]] = []
    queue: list[tuple[str, str]] = []
    sessions: list[str] = []
    fence = ""
    fence_kind = ""
    for number, line in enumerate(lines, 1):
        m = FENCE_RE.match(line.strip())
        if fence:
            closes = m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence)
            if closes and m and not m.group(2).strip():
                fence = fence_kind = ""
            elif fence_kind == "yaml rule":
                km = KEY_RE.match(line)
                if km and km.group(2) == "id":
                    rule_id = km.group(3).strip('"')
                elif km and km.group(2) == "status" and rule_id:
                    rules[rule_id] = km.group(3).strip('"').upper()
            continue
        if m:
            fence, fence_kind, rule_id = m.group(1), m.group(2).strip(), ""
            continue
        section = sections[-1][0] if sections else ""
        if hm := H2_RE.match(line):
            sections.append((hm.group(1), number))
        elif (hm := H1_RE.match(line)) and not h1:
            h1 = hm.group(1)
        elif rm := RULE_BOLD_RE.match(line):
            rules.setdefault(rm.group(1), rm.group(2))
        elif dm := DA_RE.match(line):
            das.append((dm.group(1), short(re.split(r"(?<=\.)\s", dm.group(2), maxsplit=1)[0])))
        elif (qm := QUEUE_ROW_RE.match(line)) and section == "Open Research Queue":
            queue.append((qm.group(1), short(qm.group(2), 50)))
        elif (sm := SESSION_RE.match(line)) and section == "Session Notes":
            sessions.append(sm.group(1))

    title = meta.get("title") or h1 or path.name
    first = [f"research: {short(title, 90)}"]
    if "version" in meta:
        first.append(f"v{meta['version']}")
    if kind := meta.get("project.deliverable_type"):
        first.append(f"deliverable: {kind}")
    head = [" · ".join(first)]
    if goal := meta.get("project.final_goal"):
        head.append(f"goal: {short(goal, 110)}")

    out = [*head, f"sections ({len(lines)} lines; ~tokens = chars/4):"]
    for i, (name, start) in enumerate(sections):
        end = sections[i + 1][1] - 1 if i + 1 < len(sections) else len(lines)
        tokens = sum(len(x) + 1 for x in lines[start - 1 : end]) // 4
        out.append(f"  L{start}-{end}  {name}  ~{tokens}")
    present = [name for name in READ_FIRST if any(s == name for s, _ in sections)]
    if present:
        out.append("read first: " + ", ".join(present))
    if rules:
        live = [f"{rid} {status}" for rid, status in rules.items() if status != "SUPERSEDED"]
        gone = len(rules) - len(live)
        count = f"{len(live)} live" + (f", {gone} superseded" if gone else "")
        out.append(f"rules ({count}): " + ", ".join(live))
    if das:
        out.append(f"discarded ({len(das)}): " + "; ".join(f"{d} {t}" for d, t in das))
    if queue:
        out.append(f"open queue ({len(queue)}): " + "; ".join(f"{q} {t}" for q, t in queue))
    if sessions:
        out.append(f"researched ({len(sessions)}): " + ", ".join(sessions))
    return "\n".join(out)


def main(argv: list[str]) -> int:
    if len(argv) != 1 or argv[0] in ("-h", "--help"):
        print(__doc__.split("\n\n")[2].strip(), file=sys.stderr)
        return 2
    path = Path(argv[0])
    if not path.is_file():
        print(f"query_research: {path}: no such file", file=sys.stderr)
        return 2
    print(outline(path))
    return 0


if __name__ == "__main__":
    # Windows consoles default to a legacy codepage; "·" and "…" must not crash it.
    for _stream in (sys.stdout, sys.stderr):
        if hasattr(_stream, "reconfigure"):
            _stream.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main(sys.argv[1:]))
