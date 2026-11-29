#!/usr/bin/env python3
"""create_reader.py — generate an annotatable HTML + Markdown reader from a spec or plan.

Auto-discovers spec source(s):
  1. --input FILE      single specification file
  2. --input-dir DIR   scans DIR/*/spec.md (workspace mode)
  3. auto (no flags): looks for arsenal/project/*/spec.md,
                      then falls back to status/specification.md

Outputs are named `<repo>-<doc>-v<N>-<YYYY-MM-DD-HHMM>` so a downloaded reader says what it
is: <repo> is the git toplevel's directory name, <doc> is `spec` / `plan` for the
canonical documents and the input stem for any other (so documents sharing a
directory keep separate readers), N is the document's `**Revision**:` header line
(1 without one), and the stamp is the local date and time of the run
($SOURCE_DATE_EPOCH, read as UTC, when set). Written to --output-dir (default: the
single input's directory, or docs/spec-reader/ in workspace mode):
  <name>-reader.html    self-contained HTML reader, one note field after each section
                        that has body text (none on a bare heading); notes auto-save
                        in the browser and the Export button saves a Markdown file
  <name>-annotated.md   same document as Markdown with the same note slots
  <name>-reader.md      the copy GitHub renders: the document, its pictures as files in
  <name>-img/           <name>-img/ (JPEG, downscaled to --picture-width when Pillow is
                        importable) and every seeded note as a GitHub alert under its
                        section. With --bake it is <name>-reviewed.md. This is the
                        link to give out; --no-markdown skips it.
--output FILE names the HTML explicitly instead (the Markdown goes beside it).
Earlier generated readers of the same document in that directory are removed, and
so is an earlier annotated file whose slots are all still empty.

The Export button names its download the same way, stamped with the export's time:
`<repo>-<doc>-v<N>-<YYYY-MM-DD-HHMM>-notes.md`.
Raw tags whose content a browser swallows (<title>, <script>, <style>, <textarea>…)
are escaped, so a bare placeholder like <title> shows as text instead of hiding the
rest of the document.
A fenced ```drawspec block (a drawspec JSON document) is validated and rendered to
inline SVG in the HTML; the annotated Markdown keeps the JSON source. The command is
$ARSENAL_DRAWSPEC when set, else `drawspec` on PATH, else `uvx --from
'drawspec>=0.2,<0.3' drawspec` (PyPI). A diagram that fails
validation, or no way to run drawspec, fails the run — nothing is written. A document
with no drawspec fence never runs it.
The HTML carries a digest of every source it rendered, which is how
`reader_check.py` tells a current reader from a stale one.
A returned export belongs in {output-dir} beside the reader — it is part of the
project, not a scratch file. Seed a rebuilt reader from one with
`--notes <that file>`; it is Markdown with the note data embedded in a trailing
comment, and a plain JSON object is accepted too ({output-dir}/notes.json is
still read when --notes is not given). Notes are keyed by stable section IDs and are
re-injected into both output artifacts.

Requires: pip install markdown   (or: uv run --with markdown python3 create_reader.py)

Usage (run from repo root):
    uv run --with markdown python3 claude-arsenal/scripts/create_reader.py
    uv run --with markdown python3 claude-arsenal/scripts/create_reader.py \\
        --input status/specification.md --output-dir status
    uv run --with markdown python3 claude-arsenal/scripts/create_reader.py \\
        --input-dir arsenal/project --output-dir docs/spec-reader
    uv run --with markdown python3 claude-arsenal/scripts/create_reader.py \\
        --input status/plan.md --output-dir status
"""

import argparse
import base64
import contextlib
import hashlib
import json
import mimetypes
import os
import re
import shlex
import shutil
import subprocess
import sys
import zipfile
import zlib
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path

try:
    import markdown
except ImportError:
    print(
        "✗ 'markdown' package not found. Install it: pip install markdown\n"
        "  or run: uv run --with markdown python3 create_reader.py",
        file=sys.stderr,
    )
    sys.exit(2)

_md = markdown.Markdown(extensions=["tables", "fenced_code", "sane_lists", "attr_list"])

HEADING_RE = re.compile(r"^(#{2,3})\s+(.*)$")
NUM_RE = re.compile(r"^(\d+(?:\.\d+)*)[.)]?\s+(.*)$")
HR_RE = re.compile(r"^-{3,}\s*$")


# ---------------------------------------------------------------- Markdown parsing


def normalize_list_indent(text: str) -> str:
    """Promote 1-3 space list indents to 4 spaces for python-markdown (HTML path only)."""
    out = []
    in_code_block = False
    for ln in text.split("\n"):
        if ln.strip().startswith("```"):
            in_code_block = not in_code_block
        if not in_code_block:
            m = re.match(r"^( {1,3})([-*+]|\d+[.)])(\s)", ln)
            if m:
                ln = "    " + ln[len(m.group(1)) :]
        out.append(ln)
    return "\n".join(out)


# ---------------------------------------------------------------- drawspec diagrams

# A spec or plan draws its pictures as drawspec documents — JSON that says what the
# diagram means, laid out and rendered by the tool — rather than as hand-written SVG
# or ASCII art. The HTML reader shows the render; the Markdown keeps the source.
DRAWSPEC_ENV = "ARSENAL_DRAWSPEC"
# PyPI, pinned to a known-good range so a host's reader does not change under it.
DRAWSPEC_PACKAGE = "drawspec>=0.2,<0.3"
DRAWSPEC_OPEN_RE = re.compile(r"^(?P<ind>[ \t]*)(?P<fence>`{3,}|~{3,})[ \t]*drawspec[ \t]*$")
_drawspec_cmd: list[str] | None = None
# What render_diagrams.py writes around a fence for GitHub: an image of the diagram and
# a collapsed wrapper for the source. The reader draws the fence itself, so it drops both.
SOURCE_OPEN = "<details><summary>Diagram source</summary>"
GITHUB_RENDER_RE = re.compile(
    r"^[ \t]*(!\[[^\]]*\]\([^)]*\)[ \t]*<!-- drawspec-render -->|"
    + re.escape(SOURCE_OPEN)
    + r")[ \t]*$"
)


class DrawspecError(Exception):
    """A diagram that cannot be drawn: the run fails and writes nothing."""


def drawspec_command() -> list[str]:
    """$ARSENAL_DRAWSPEC, else `drawspec` on PATH, else uvx from PyPI (pinned range)."""
    global _drawspec_cmd
    if _drawspec_cmd is not None:
        return _drawspec_cmd
    override = os.environ.get(DRAWSPEC_ENV, "").strip()
    if override:
        cmd = shlex.split(override)
        if not shutil.which(cmd[0]):
            raise DrawspecError(f"${DRAWSPEC_ENV} is set to {override!r}, which is not runnable")
    elif shutil.which("drawspec"):
        cmd = ["drawspec"]
    elif shutil.which("uvx"):
        cmd = ["uvx", "--quiet", "--from", DRAWSPEC_PACKAGE, "drawspec"]
    else:
        raise DrawspecError(
            "this document has ```drawspec diagrams, and drawspec cannot be run here. "
            f"Install uv (uvx runs {DRAWSPEC_PACKAGE!r} from PyPI), `pip install drawspec` "
            f"to put it on PATH, or set ${DRAWSPEC_ENV} to the command"
        )
    _drawspec_cmd = cmd
    return cmd


def run_drawspec(action: str, source: str, where: str) -> str:
    """Run `drawspec <action> -` on source; stdout on success, DrawspecError otherwise."""
    cmd = drawspec_command()
    try:
        proc = subprocess.run(
            [*cmd, action, "-"],
            input=source,
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=600,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise DrawspecError(f"{where}: `{' '.join(cmd)} {action}` did not run — {exc}") from None
    if proc.returncode != 0:
        detail = (proc.stdout + proc.stderr).strip() or f"exit {proc.returncode}"
        raise DrawspecError(f"{where}: drawspec {action} refused it —\n{detail}")
    return proc.stdout


def extract_drawspec(text: str) -> tuple[str, list[tuple[str, str]]]:
    """Swap each ```drawspec fence for a placeholder line; return (text, [(token, json)])."""
    lines = text.split("\n")
    out: list[str] = []
    blocks: list[tuple[str, str]] = []
    i = 0
    while i < len(lines):
        m = DRAWSPEC_OPEN_RE.match(lines[i])
        if not m:
            out.append(lines[i])
            i += 1
            continue
        fence = m.group("fence")
        j = i + 1
        while j < len(lines):
            close = lines[j].strip()
            if close and set(close) == {fence[0]} and len(close) >= len(fence):
                break
            j += 1
        token = f"DRAWSPEC-FIGURE-{len(blocks)}-END"
        body = [
            ln[len(m.group("ind")) :] if ln.startswith(m.group("ind")) else ln
            for ln in lines[i + 1 : j]
        ]
        blocks.append((token, "\n".join(body)))
        # Drop what render_diagrams.py wrote around the fence for GitHub: the image
        # before it, and the collapsed wrapper whose close follows it.
        wrapped = False
        while out and (not out[-1].strip() or GITHUB_RENDER_RE.match(out[-1])):
            wrapped |= SOURCE_OPEN in out.pop()
        if wrapped:
            k = j + 1
            while k < len(lines) and not lines[k].strip():
                k += 1
            if k < len(lines) and lines[k].strip() == "</details>":
                j = k
        out += ["", m.group("ind") + token, ""]
        i = j + 1
    return "\n".join(out), blocks


# Elements whose content the browser does not render as body text: a bare
# `<title>` placeholder in prose became the page's title and hid everything after
# it (#517). Code spans and fences are already escaped by markdown; this catches
# the raw tags it passes through. Applied before drawspec SVG goes in, so a
# diagram's own <title>/<style> survive.
SWALLOWING_TAG_RE = re.compile(
    r"<(/?)(title|script|style|textarea|iframe|noscript|noembed|noframes|xmp|plaintext)\b",
    re.IGNORECASE,
)


def escape_swallowing_tags(html: str) -> str:
    return SWALLOWING_TAG_RE.sub(r"&lt;\1\2", html)


FIELD_LINE_RE = re.compile(r"^\*\*[^*\n]+\*\*:")


def break_field_lines(text: str) -> str:
    """Keep a run of `**Key**: value` header lines one per line in HTML.

    Markdown joins consecutive lines into one paragraph, so a spec's
    `**Revision**` / `**Status**` lines rendered as a single run-on sentence.
    """
    lines = text.split("\n")
    for i in range(len(lines) - 1):
        if FIELD_LINE_RE.match(lines[i]) and FIELD_LINE_RE.match(lines[i + 1]):
            lines[i] = lines[i].rstrip() + "  "
    return "\n".join(lines)


# The reader is light only; an SVG's own dark-mode ink would go pale on its white page.
DARK_MEDIA_RE = re.compile(
    r"@media\s*\(prefers-color-scheme:\s*dark\)\s*\{(?:[^{}]*\{[^{}]*\})*[^{}]*\}"
)


def render_md(text: str, where: str = "", svgs: list[str] | None = None) -> str:
    """Markdown to HTML, drawspec fences drawn inline; each SVG is also appended to `svgs`."""
    text, diagrams = extract_drawspec(text)
    _md.reset()
    html = escape_swallowing_tags(_md.convert(normalize_list_indent(break_field_lines(text))))
    for n, (token, source) in enumerate(diagrams, 1):
        label = f"{where}, drawspec block {n}" if where else f"drawspec block {n}"
        run_drawspec("validate", source, label)
        svg = run_drawspec("render", source, label).strip()
        if not svg.startswith("<svg"):
            raise DrawspecError(f"{label}: drawspec render produced no SVG")
        if svgs is not None:
            svgs.append(svg)
        figure = f'<figure class="drawspec">{DARK_MEDIA_RE.sub("", svg)}</figure>'
        html = html.replace(f"<p>{token}</p>", figure).replace(token, figure)
    return html


def render_inline(text: str) -> str:
    _md.reset()
    out = escape_swallowing_tags(_md.convert(text).strip())
    if out.startswith("<p>") and out.endswith("</p>"):
        out = out[3:-4]
    return out


def strip_inline_md(text: str) -> str:
    text = re.sub(r"`(.*?)`", r"\1", text)
    text = re.sub(r"\*\*(.*?)\*\*", r"\1", text)
    text = re.sub(r"\*(.*?)\*", r"\1", text)
    text = re.sub(r"_(.*?)_", r"\1", text)
    return text.strip()


def slug(text: str) -> str:
    """A filename-safe stem. Never empty, and never the same for two titles.

    It names the export file and the reader's storage namespace, so a title
    that is entirely non-ASCII or punctuation ("项目") stripped down to nothing
    produced `-spec-notes-….md`. Falling back to a fixed `doc` fixed the empty
    name and gave every such title the SAME name: two readers then shared an
    export filename and a localStorage namespace, so one project's notes came
    up under another's headings. The digest keeps the fallback stable across
    runs — the namespace has to survive regeneration — while telling two of
    them apart.
    """
    text_slug = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    if text_slug:
        return text_slug
    return "doc-" + hashlib.sha1(text.encode("utf-8")).hexdigest()[:8]  # a name, not a signature


def parse_doc(raw: str) -> tuple[str, str, list[dict]]:
    """Return (h1_title, intro_md, [sections])."""
    lines = raw.split("\n")
    h1 = ""
    i = 0
    h1_found = False
    in_code_block = False
    while i < len(lines):
        line = lines[i]
        if line.strip().startswith("```"):
            in_code_block = not in_code_block
        if not in_code_block:
            m = re.match(r"^#\s+(.*)$", line)
            if m:
                h1 = m.group(1).strip()
                i += 1
                h1_found = True
                break
        i += 1
    if not h1_found:
        i = 0
    intro_lines: list[str] = []
    in_code_block = False
    while i < len(lines):
        line = lines[i]
        if line.strip().startswith("```"):
            in_code_block = not in_code_block
        if not in_code_block and HEADING_RE.match(line):
            break
        intro_lines.append(line)
        i += 1
    sections: list[dict] = []
    cur: dict | None = None
    while i < len(lines):
        line = lines[i]
        if line.strip().startswith("```"):
            in_code_block = not in_code_block
        m = HEADING_RE.match(line) if not in_code_block else None
        if m:
            if cur:
                sections.append(cur)
            cur = {"level": len(m.group(1)), "heading": m.group(2).strip(), "body": []}
        else:
            if cur is not None:
                cur["body"].append(line)
        i += 1
    if cur:
        sections.append(cur)

    def clean(block_lines: list[str]) -> str:
        kept = [ln for ln in block_lines if not HR_RE.match(ln)]
        while kept and kept[0].strip() == "":
            kept.pop(0)
        while kept and kept[-1].strip() == "":
            kept.pop()
        return "\n".join(kept)

    intro_md = clean(intro_lines)
    for s in sections:
        s["body_md"] = clean(s["body"])
    return h1, intro_md, sections


IMG_SRC_RE = re.compile(r'(<img\b[^>]*?\ssrc=")([^"]+)(")')


def inline_images(html: str, base: Path, where: str) -> str:
    """Embed each local image as a data: URI, so the reader stays one file.

    A screens review is opened from a Downloads folder or a phone, where a relative
    `shots/s01.png` resolves to nothing. Remote and data: sources are left alone; a
    missing file is warned about and left as written.
    """

    def swap(m: re.Match[str]) -> str:
        src = m.group(2)
        if re.match(r"^(?:[a-z][a-z0-9+.-]*:|//)", src, re.I):
            return m.group(0)
        f = base / src.replace("%20", " ")
        if not f.is_file():
            print(f"⚠  {where}: image {src} not found — left as a link", file=sys.stderr)
            return m.group(0)
        mime = mimetypes.guess_type(f.name)[0] or "application/octet-stream"
        data = base64.b64encode(f.read_bytes()).decode("ascii")
        return f"{m.group(1)}data:{mime};base64,{data}{m.group(3)}"

    return IMG_SRC_RE.sub(swap, html)


def build_part(file_md: str, code: str, part_label: str, title: str, source: str = "") -> dict:
    """Parse one document into a structured part with stable ids/labels."""
    where = source or title
    base = Path(source).parent if source else Path.cwd()
    h1, intro_md, sections = parse_doc(file_md)
    items: list[dict] = []
    used: set[str] = set()

    def mk(domid_base: str) -> str:
        d = "s-" + slug(domid_base)
        n = d
        k = 1
        while n in used:
            k += 1
            n = f"{d}-{k}"
        used.add(n)
        return n

    if intro_md.strip():
        domid = mk(f"{code}-intro")
        svgs: list[str] = []
        items.append(
            {
                "domid": domid,
                "key": f"{code} · intro",
                "chip": "overview",
                "title_html": "Preamble &amp; scope",
                "label": "Preamble & scope",
                "level": 2,
                "body_html": inline_images(
                    render_md(intro_md, f"{where} § preamble", svgs), base, where
                ),
                "toc": "Preamble & scope",
                "raw_body": intro_md,
                "svgs": svgs,
                "base": base,
            }
        )
    for s in sections:
        heading = s["heading"]
        m = NUM_RE.match(heading)
        if m:
            num, rest = m.group(1), m.group(2)
            chip = f"§{num}"
            key = f"{code} §{num}"
            title_html = render_inline(rest)
            label = f"§{num} {strip_inline_md(rest)}"
            toc = f"§{num} {strip_inline_md(rest)}"
            domid = mk(f"{code}-{num}")
        else:
            chip = "▸"
            title_html = render_inline(heading)
            plain = strip_inline_md(heading)
            key = f"{code} › {plain}"
            label = plain
            toc = plain
            domid = mk(f"{code}-{slug(plain)[:32]}")
        svgs = []
        items.append(
            {
                "domid": domid,
                "key": key,
                "chip": chip,
                "title_html": title_html,
                "label": label,
                "level": s["level"],
                "body_html": inline_images(
                    render_md(s["body_md"], f"{where} § {strip_inline_md(heading)}", svgs),
                    base,
                    where,
                ),
                "toc": toc,
                "raw_body": s["body_md"],
                "svgs": svgs,
                "base": base,
            }
        )
    return {
        "code": code,
        "part_label": part_label,
        "title": title,
        "h1": h1,
        "items": items,
    }


# ---------------------------------------------------------------- Source discovery

# The input stem decides which document this is, the same way it already decides the
# title. A plan and a spec want different badges and different output filenames, and
# nothing else about the reader changes between them.
DOC_KINDS = {"plan": ("PLAN", "Plan", "plan"), "screens": ("SCREENS", "Screens", "screens")}
# The header line `specify` / `design` write, read only above the first section.
REVISION_RE = re.compile(r"^\*\*Revision\*\*:\s*r?(\d+)\b", re.MULTILINE)


def doc_revision(raw: str) -> int | None:
    """The document's `**Revision**: N`, or None when its header has none."""
    header = re.split(r"^## ", raw, maxsplit=1, flags=re.MULTILINE)[0]
    m = REVISION_RE.search(header)
    return int(m.group(1)) if m else None


def source_digest(raw: str) -> str:
    """What `reader_check.py` compares against: sha256 of the text as read."""
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


DEFAULT_DOC_KIND = ("SPEC", "Specification", "spec")
# Stems whose reader is `<kind>-reader.html`; any other stem gets `<stem>-reader.html`.
CANONICAL_STEMS = {"spec", "specification", "plan", "screens"}


def doc_kind(stem: str) -> tuple[str, str, str]:
    """Return (badge code, part label, output basename) for a document stem."""
    return DOC_KINDS.get(stem.lower().replace("_", "-"), DEFAULT_DOC_KIND)


def doc_version(parts: list[tuple[str, dict]]) -> int:
    """The `**Revision**` of a single document, else 1.

    A workspace reader renders several documents, so it has no one revision.
    """
    revision = parts[0][1].get("revision") if len(parts) == 1 else None
    return revision or 1


def repo_name(cwd: Path) -> str:
    """The repository's name for filenames: the git toplevel's directory, else cwd's."""
    try:
        top = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            cwd=cwd,
            capture_output=True,
            text=True,
            check=False,
        ).stdout.strip()
    except OSError:
        top = ""
    return Path(top).name if top else cwd.resolve().name


def generation_time() -> datetime:
    """Now, local time — or $SOURCE_DATE_EPOCH (UTC) when set, for reproducible output."""
    epoch = os.environ.get("SOURCE_DATE_EPOCH", "").strip()
    if epoch.isdigit():
        return datetime.fromtimestamp(int(epoch), tz=UTC)
    return datetime.now()


def output_stem(repo: str, doc: str, version: int, stamp: str) -> str:
    """`<repo>-<doc>-v<N>-<YYYY-MM-DD-HHMM>`: what a reader is, readable from a
    Downloads folder. The time, not just the date, keeps two documents reviewed the
    same day (one per workspace) and a regenerated reader apart (#517)."""
    return f"{slug(repo)}-{slug(doc)}-v{version}-{stamp}"


GENERATED_SUFFIXES = ("-reader.html", "-annotated.md", "-reader.md")
NOTE_SLOT_RE = re.compile(r"^> \*\*✎ Notes\*\*", re.MULTILINE)
EMPTY_SLOT = "> _(your notes here — replace this line)_"


def superseded(out_dir: Path, prefix: str, legacy: str, keep: set[Path]) -> list[Path]:
    """Earlier readers of the same document in out_dir: other versions and stamps
    (`YYYY-MM-DD-HHMM`, or the date-only `YYYY-MM-DD` used before), and the undated
    `<legacy>-reader.html` / `-annotated.md` names used before that."""
    dated = re.compile(
        rf"^{re.escape(prefix)}-v\d+-\d{{4}}-\d{{2}}-\d{{2}}(?:-\d{{4}})?"
        r"-(?:reader\.html|reader\.md|annotated\.md)$"
    )
    found = {f for f in out_dir.glob(f"{prefix}-v*") if dated.match(f.name)}
    found |= {
        out_dir / f"{legacy}{s}" for s in GENERATED_SUFFIXES if (out_dir / f"{legacy}{s}").is_file()
    }
    kept = {k.resolve() for k in keep}
    return sorted(f for f in found if f.is_file() and f.resolve() not in kept)


def remove_superseded(paths: list[Path]) -> None:
    """Delete earlier generated readers — but never an annotated file someone typed into.

    The HTML is pure output (its notes live in the browser, keyed by a namespace
    that does not change with the filename). An annotated Markdown file is where a
    reviewer may have written notes by hand, so it goes only while every slot is
    still the placeholder.
    """
    for f in paths:
        if f.name.endswith("-reader.md"):
            # The GitHub copy is pure output too; its pictures go with it unless a
            # committed reviewed copy of the same run still links them.
            stem = f.name.removesuffix("-reader.md")
            img = f.parent / f"{stem}-img"
            if img.is_dir() and not (f.parent / f"{stem}-reviewed.md").exists():
                shutil.rmtree(img)
        elif f.suffix == ".md":
            text = f.read_text(encoding="utf-8", errors="replace")
            slots = len(NOTE_SLOT_RE.findall(text))
            if not slots or text.count(EMPTY_SLOT) != slots:
                print(
                    f"ℹ  kept {f}: notes were typed into it — move them, then delete it",
                    file=sys.stderr,
                )
                continue
        f.unlink()
        print(f"ℹ  removed superseded {f}", file=sys.stderr)


def collect_parts_single(spec_path: Path) -> list[tuple[str, dict]]:
    """Single-file mode: one part from the document at spec_path."""
    code, label, basename = doc_kind(spec_path.stem)
    raw = spec_path.read_text(encoding="utf-8")
    part = build_part(raw, code, label, spec_path.stem.replace("-", " ").title(), str(spec_path))
    part["source_sha256"] = source_digest(raw)
    part["revision"] = doc_revision(raw)
    return [(basename, part)]


def collect_parts_workspace(workspace_dir: Path) -> list[tuple[str, dict]]:
    """Workspace mode: scan workspace_dir/*/spec.md alphabetically."""
    parts = []
    for spec_file in sorted(workspace_dir.glob("*/spec.md")):
        ws_name = spec_file.parent.name
        code = ws_name.upper()[:8]
        raw = spec_file.read_text(encoding="utf-8")
        part = build_part(raw, code, "Workspace", ws_name.replace("-", " ").title(), str(spec_file))
        part["source_sha256"] = source_digest(raw)
        parts.append(("workspace", part))
    return parts


def auto_discover(cwd: Path) -> tuple[str, list[tuple[str, dict]]]:
    """Detect mode and collect parts; returns (mode, parts)."""
    # arsenal/ first: that is where specs live now, in the host's own tree. The
    # old location is still checked so a repo that has not run the migration yet
    # gets its spec read rather than a "no spec found" that looks like an empty
    # project.
    for ws_dir in (cwd / "arsenal" / "project", cwd / "claude-arsenal" / "project"):
        if ws_dir.is_dir() and any(ws_dir.glob("*/spec.md")):
            return "workspace", collect_parts_workspace(ws_dir)
    single = cwd / "status" / "specification.md"
    if single.is_file():
        return "single", collect_parts_single(single)
    print(
        "✗ No spec found. Run from the repo root with a status/specification.md or "
        "arsenal/project/*/spec.md present, or pass --input / --input-dir.",
        file=sys.stderr,
    )
    sys.exit(1)


def infer_title(cwd: Path) -> str:
    """Infer project title from git remote name or directory name."""
    try:
        import subprocess

        remote = subprocess.check_output(
            ["git", "remote", "get-url", "origin"], cwd=cwd, stderr=subprocess.DEVNULL, text=True
        ).strip()
        match = re.search(r"([^/:]+?)(?:\.[gG][iI][tT])?/?$", remote)
        name = match.group(1) if match else ""
        if name:
            return name.replace("-", " ").replace("_", " ").title()
    except Exception:
        pass
    return cwd.name.replace("-", " ").replace("_", " ").title()


# The Export button writes Markdown for a human to read, with the note data
# embedded verbatim in a trailing HTML comment so that the same file can be read
# back. Seeding used to demand a `notes.json` nothing produces — a reviewer who
# followed the instructions with the file the page had just handed them got a
# JSON decode error.
# Anchored to the start of a line, because that is what separates the block the
# export writes from a QUOTATION of it. Both places a marker can be quoted put it
# mid-line — a note is rendered as `> …` prose, and a note that mentions the
# marker also carries it inside a JSON string, which cannot hold a raw newline.
MARKER_RE = re.compile(r"^[ \t]*<!--[ \t]*SPEC-NOTES-DATA\s*", re.MULTILINE)
DOC_LINE_RE = re.compile(r"^<!-- SPEC-NOTES-DOC (\S+) -->$", re.MULTILINE)
VERSION_RE = re.compile(r"-v\d+$")
# What a reviewed copy must not carry into git history unread: an email address, or
# a home directory that names its user. Names of people cannot be matched; the
# reference asks for a read of the notes as well.
PERSONAL_RE = re.compile(
    r"[\w.+-]+@[\w-]+\.[\w.-]+|/home/[^/\s]+|/Users/[^/\s]+|[A-Za-z]:\\Users\\[^\\\s]+"
)


# An export with pictures is a .zip of `<base>.md` + `<base>-img/NN.ext`; the
# Markdown maps note keys to those paths in this block, beside SPEC-NOTES-DATA.
PICTURES_RE = re.compile(r"^[ \t]*<!--[ \t]*SPEC-NOTES-PICTURES\s*", re.MULTILINE)
PICTURE_MIME = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".gif": "image/gif",
    ".webp": "image/webp",
}
NOTES_EXTS = (".md", ".markdown", ".json")


def notes_text(path: Path) -> str:
    """The export's Markdown (or JSON): the file itself, or the notes file inside a .zip."""
    if path.suffix.lower() != ".zip":
        return path.read_text(encoding="utf-8")
    try:
        with zipfile.ZipFile(path) as z:
            names = [n for n in z.namelist() if n.lower().endswith(NOTES_EXTS)]
            if not names:
                raise ValueError("the .zip holds no notes file (.md)")
            return z.read(names[0]).decode("utf-8")
    except zipfile.BadZipFile as exc:
        raise ValueError(f"not a readable .zip — {exc}") from None


def read_note_pictures(path: Path) -> tuple[dict[str, list[str]], list[str]]:
    """({note key: [data URL, …]}, [missing paths]) from an export's SPEC-NOTES-PICTURES block.

    A .zip export resolves each path inside the archive; an unzipped `.md`
    resolves it beside itself, never outside that folder.
    """
    text = notes_text(path)
    matches = list(PICTURES_RE.finditer(text))
    if not matches:
        return {}, []
    try:
        loaded, _ = json.JSONDecoder().raw_decode(text, matches[-1].end())
    except ValueError:
        return {}, ["(the SPEC-NOTES-PICTURES block is not valid JSON)"]
    if not isinstance(loaded, dict):
        return {}, []
    zf = zipfile.ZipFile(path) if path.suffix.lower() == ".zip" else None
    base = path.parent.resolve()

    def fetch(rel: str) -> bytes | None:
        if zf is not None:
            names = zf.namelist()
            leaf = "/" + rel.rsplit("/", 1)[-1]
            hit = rel if rel in names else next((n for n in names if n.endswith(leaf)), None)
            if not hit:
                return None
            try:
                return zf.read(hit)
            except (zipfile.BadZipFile, zlib.error, RuntimeError, NotImplementedError):
                # A damaged member (failed CRC, bad deflate stream): this picture
                # is reported, the notes and the other pictures still seed.
                return None
        f = (base / rel).resolve()
        return f.read_bytes() if f.is_file() and f.is_relative_to(base) else None

    out: dict[str, list[str]] = {}
    missing: list[str] = []
    try:
        for key, rels in loaded.items():
            if not isinstance(rels, list):
                continue
            for rel in rels:
                data = fetch(rel) if isinstance(rel, str) else None
                mime = PICTURE_MIME.get(Path(str(rel)).suffix.lower())
                if data is None or mime is None:
                    missing.append(str(rel))
                    continue
                url = f"data:{mime};base64,{base64.b64encode(data).decode()}"
                out.setdefault(key, []).append(url)
    finally:
        if zf is not None:
            zf.close()
    return out, missing


def read_notes(path: Path) -> dict:
    """Notes from an exported reader file: raw JSON, or the block the export embeds."""
    text = notes_text(path)
    try:
        loaded = json.loads(text)
    except ValueError:
        # The LAST marker, not the first: the block is trailing, and the notes
        # above it are the reviewer's own prose. Searching forward found a note
        # that quoted the marker, decoded nothing there, and rejected the whole
        # export — so the reader was regenerated without the notes it was handed
        # (#239).
        matches = list(MARKER_RE.finditer(text))
        if not matches:
            raise ValueError(
                "no notes found — expected a JSON object, or a Markdown export "
                "carrying its SPEC-NOTES-DATA block"
            ) from None
        # Where the object ENDS is the decoder's answer, not a regex's. Matching
        # `{.*?}` up to a `-->` ended the block at the first `}` a note happened
        # to contain, and truncated JSON reads as unparseable — so a reviewer
        # whose note quoted a `-->` got their notes dropped, silently enough
        # that the regenerated file overwrote them.
        try:
            loaded, _ = json.JSONDecoder().raw_decode(text, matches[-1].end())
        except ValueError as exc:
            raise ValueError(f"the SPEC-NOTES-DATA block is not valid JSON — {exc}") from None
    if not isinstance(loaded, dict):
        raise ValueError("the notes are not a JSON object")
    # Every note is text, and `build_markdown` calls `.strip()` on it. A file
    # spelling one as a number or an object raised an AttributeError out of the
    # build; it is bad input, and it gets the message every other bad input gets.
    bad = [k for k, v in loaded.items() if not isinstance(v, str)]
    if bad:
        raise ValueError(f"note values must be strings; not for: {', '.join(sorted(bad)[:5])}")
    return loaded


# ---------------------------------------------------------------- HTML build


def has_note_field(
    it: dict, seed_notes: dict, seed_pictures: dict[str, list[str]] | None = None
) -> bool:
    """One note field per section with something to comment on — never on a bare heading.

    Splitting on ## and ### gives each option its own slot, but a heading
    followed straight by a subheading has no body of its own: a field there sat
    under a title with nothing to annotate, and read as a field placed at
    random. A seeded note keeps its field, so a note written against an earlier
    revision is never dropped by a rebuild. A picture-only note counts too: its
    text is empty, and without a field the picture would land under "Unplaced
    notes" although its section still exists.
    """
    return (
        bool(it["body_html"].strip())
        or bool(seed_notes.get(it["domid"], "").strip())
        or bool((seed_pictures or {}).get(it["domid"]))
    )


def esc(t: str) -> str:
    return t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def build_html(
    parts: list[tuple[str, dict]],
    title: str,
    gen_date: str,
    seed_notes: dict | None = None,
    single_label: str = "Specification",
    doc_slug: str = "spec",
    ns_key: str | None = None,
    export_stem: str | None = None,
    baked: bool = False,
    seed_pictures: dict[str, list[str]] | None = None,
) -> str:
    """The self-contained HTML reader.

    `baked` renders the seed notes as read-only boxes in place of note fields:
    the reviewed copy committed beside the export (`--bake`).

    `export_stem` is `<repo>-<doc>-v<N>`, the part of the reader's own filename
    before the stamp; the Export button appends the export's own stamp and `-notes.md`.
    """
    seed_notes = seed_notes or {}
    total_notes = sum(
        has_note_field(it, seed_notes, seed_pictures) for _, p in parts for it in p["items"]
    )
    # `ns_key` is the output stem when it is not the kind: two design docs in
    # one folder are two readers, and a namespace keyed on the kind alone let
    # one's notes surface under the other's headings.
    # The revision is part of it too. Every file:// page shares one localStorage
    # origin, so a namespace fixed at `-v1` brought revision N's notes, already
    # applied, back into revision N+1's empty fields. A rebuild of the same
    # revision keeps its notes; carrying unapplied ones forward is `--notes`.
    ls_ns = slug(title) + f"-{ns_key or doc_slug}-v{doc_version(parts)}:"

    # One document is one part: its sections go straight into the contents and
    # under the page title, without a part band repeating the title a third time.
    single = len(parts) == 1
    toc = ['<details class="toc"><summary>Contents</summary>']
    if single:
        toc.append('<ul class="toc-flat">')
        for it in parts[0][1]["items"]:
            cls = "" if it["level"] == 2 else ' class="sub"'
            toc.append(f'<li{cls}><a href="#{it["domid"]}">{esc(it["toc"])}</a></li>')
        toc.append("</ul>")
    for _kind, p in [] if single else parts:
        head = esc(p["title"])
        if p["part_label"] != single_label:
            head = f"{esc(p['part_label'])} — {head}"
        toc.append('<details class="toc-part">')
        toc.append(f"<summary>{head}</summary><ul>")
        for it in p["items"]:
            toc.append(f'<li><a href="#{it["domid"]}">{esc(it["toc"])}</a></li>')
        toc.append("</ul></details>")
    toc.append("</details>")
    toc_html = "\n".join(toc)

    body = []
    for kind, p in parts:
        part_head = esc(p["title"])
        if p["part_label"] != single_label:
            part_head = f"{esc(p['part_label'])} — {part_head}"
        badge_cls = kind
        badge_label = p["part_label"]
        body.append('<section class="part">')
        if not single:
            body.append(
                f'<h2 class="part-title"><span class="badge {badge_cls}">{esc(badge_label)}</span>'
                f"{part_head}</h2>"
            )
        for it in p["items"]:
            tag = "h3" if it["level"] == 2 else "h4"
            noted = has_note_field(it, seed_notes, seed_pictures)
            cls = f"sec l{it['level']}" + ("" if noted else " bare")
            # Block notes (✎ beside each paragraph, list item or table) are
            # created in the browser; the article carries the label they take.
            body.append(
                f'<article class="{cls}" id="{it["domid"]}" data-ref="{esc(it["key"])}" '
                f'data-label="{esc(it["label"])}" data-part="{part_head}">'
            )
            body.append(
                f'<{tag} class="sec-h"><span class="chip">{esc(it["chip"])}</span>'
                f'<span class="sec-title">{it["title_html"]}</span></{tag}>'
            )
            # A heading with no body of its own gets neither a body wrapper nor
            # a note field (see has_note_field): the field goes after the
            # content it is about, once per section.
            if it["body_html"]:
                body.append(f'<div class="sec-body">{it["body_html"]}</div>')
            if noted:
                body.append(
                    f'<div class="note" data-for="{it["domid"]}">'
                    f'<label class="note-head" for="n-{it["domid"]}">'
                    f'<span class="note-ico" aria-hidden="true">✎</span>'
                    f'<span class="note-label">Your note</span>'
                    f'<span class="note-ref">{esc(it["key"])}</span></label>'
                    f'<textarea class="note-ta" data-key="{esc(it["domid"])}" id="n-{it["domid"]}" '
                    f'data-label="{esc(it["label"])}" data-part="{part_head}" '
                    f'rows="1" placeholder="Add a note on this section…"></textarea>'
                    f"</div>"
                )
            body.append("</article>")
        body.append("</section>")
    body_html = "\n".join(body)

    page = HTML_TEMPLATE
    page = page.replace("__TITLE__", esc(title))
    page = page.replace(
        "__SOURCE_SHA__", " ".join(p["source_sha256"] for _, p in parts if "source_sha256" in p)
    )
    page = page.replace("__GEN_DATE__", gen_date)
    page = page.replace("__TOTAL__", str(total_notes))
    page = page.replace("__TOC__", toc_html)
    page = page.replace("__BODY__", body_html)
    page = page.replace("__CSS__", CSS)
    page = page.replace("__DOC_LABEL__", esc(single_label))
    # The export lands in the reviewer's Downloads beside everything else they saved
    # that week, so its name says what it annotates the way the reader's does:
    # `yourproject-spec-v3-2026-10-12-1735-notes.md`, not a bare `spec-notes-…`.
    if export_stem is None:
        export_stem = f"{slug(title)}-{doc_slug}-v{doc_version(parts)}"
    page = page.replace(
        "__JS__",
        JS.replace("__LS_NS__", ls_ns)
        .replace("__EXPORT_STEM__", export_stem)
        .replace("__DOC_LABEL__", single_label)
        .replace("__BAKED__", "true" if baked else "false"),
    )
    if baked:
        page = page.replace("(annotatable)</title>", "(reviewed)</title>")
        page = page.replace("annotatable reader ·", "reviewed copy ·")
        page = page.replace(
            "<p>Read at your own pace and leave a note on any point you want to discuss.</p>",
            "<p>Reviewed copy: the notes returned on this revision, in place beside what "
            "they are about. Read-only.</p>",
        )
    # Pictures returned with the notes are data URLs: a rebuilt reader shows
    # them, and a reviewed copy keeps them beside the note they belong to.
    # Both values go in one pass: replacing one and then the other would scan
    # the first's text for the second's token, and a note that quotes the token
    # would be rewritten (and, with pictures, break the script).
    seeds = {
        "__SEED_NOTES__": json.dumps(seed_notes, ensure_ascii=False).replace("<", "\\u003c"),
        "__SEED_PICTURES__": json.dumps(seed_pictures or {}).replace("<", "\\u003c"),
    }
    return re.sub("__SEED_NOTES__|__SEED_PICTURES__", lambda m: seeds[m.group(0)], page)


# ---------------------------------------------------------------- Markdown build


def build_markdown(
    parts: list[tuple[str, dict]],
    title: str,
    gen_date: str,
    seed_notes: dict | None = None,
    single_label: str = "Specification",
) -> str:
    """Render the annotated Markdown edition: the document, with a note slot per section.

    The counterpart to the HTML reader, for a reviewer who would rather annotate
    in an editor than a browser. A heading with no body of its own gets no slot,
    the same rule the HTML follows. `seed_notes` re-seeds slots from a previous
    export, keyed by DOM id, so a rebuilt reader does not discard the notes
    someone already wrote against an earlier revision.
    """
    seed_notes = seed_notes or {}
    out = [f"# {title} — {single_label} (annotated edition)", ""]
    out.append(
        f"> Generated {gen_date}. This is the document with a **note slot** after every "
        "section that has text of its own. Read it in any Markdown app. To annotate, replace the `_(your notes…)_` "
        "placeholder under any section. When done, send the file back — notes are acted on."
    )
    out += ["", "---", ""]
    for _, p in parts:
        title_line = (
            f"# {p['part_label']} — {p['title']}"
            if p["part_label"] != single_label
            else f"# {p['title']}"
        )
        out.append(title_line)
        out.append("")
        for it in p["items"]:
            hashes = "##" if it["level"] == 2 else "###"
            out.append(f"{hashes} {it['label']}")
            out.append("")
            if not has_note_field(it, seed_notes):
                continue
            out.append(it["raw_body"])
            out.append("")
            # A section whose body ends in a blockquote would sit one blank line
            # above the note blockquote, which markdownlint reads as one quote
            # broken in half (MD028) rather than two. An HTML comment separates
            # them for the linter and renders as nothing.
            out.append("<!-- -->")
            out.append("")
            out.append(f"> **✎ Notes** · `{it['key']}`")
            note_text = seed_notes.get(it["domid"], "").strip()
            if note_text:
                for line in note_text.split("\n"):
                    out.append(f"> {line}")
            else:
                out.append("> _(your notes here — replace this line)_")
            for _key, quote, note in block_notes(seed_notes, it["domid"]):
                out.append(">")
                out.append(f"> ¶ _“{quote}”_" if quote else "> ¶ _(text changed since this note)_")
                for line in note.split("\n"):
                    out.append(f"> {line}")
            out.append("")
        out.append("")
    # Block notes whose section is gone (heading renamed or removed) — the reader
    # shows them under "Unplaced notes"; so does this edition.
    known = {it["domid"] for _, p in parts for it in p["items"]}
    lost = sorted(
        {k.split("~")[0] for k in seed_notes if "~" in k and k.split("~")[0] not in known}
    )
    rows = [row for domid in lost for row in block_notes(seed_notes, domid)]
    if rows:
        out += ["## Unplaced notes — their section changed", "", "> **✎ Notes** · `unplaced`"]
        for _key, quote, note in rows:
            out.append(">")
            out.append(f"> ¶ _“{quote}”_" if quote else "> ¶ _(text changed since this note)_")
            for line in note.split("\n"):
                out.append(f"> {line}")
        out.append("")
    return "\n".join(out)


def block_notes(
    notes: dict, domid: str, pictures: dict[str, list[str]] | None = None
) -> list[tuple[str, str, str]]:
    """(key, quoted anchor, note) for the block notes of one section, in key order.

    A block note's key is `<domid>~<hash of the block's text>`; its anchor text
    travels beside it as `<key>~q`, so the export still says which paragraph a
    note is about after the paragraph itself changed.
    """
    rows = []
    for key, note in notes.items():
        if not key.startswith(domid + "~") or key.endswith("~q"):
            continue
        if not note.strip() and not (pictures and pictures.get(key)):
            continue
        rows.append((key, notes.get(key + "~q", "").strip(), note.strip()))
    return sorted(rows)


# ---------------------------------------------------------------- GitHub Markdown copy

# The reader and the reviewed copy are HTML, which GitHub shows as source, with
# every picture base64 inside the page. So each run also writes a Markdown copy
# GitHub renders at its link: the document, its pictures as files beside it, and
# every note as an alert under the section it is about. The HTML stays the tool;
# the `.md` is the link to give out.
MD_IMAGE_RE = re.compile(r"(!\[[^\]]*\]\()(<[^>]+>|[^)\s]+)((?:\s+\"[^\"]*\")?\))")
REMOTE_RE = re.compile(r"^(?:[a-z][a-z0-9+.-]*:|//|#)", re.I)
RASTER_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".tif", ".tiff"}
PICTURE_WIDTH = 1400
PICTURE_QUALITY = 82


# What `Pictures._name` can produce: `NN-<label><ext>`, whatever the source extension
# was (a linked .avif is copied as it is). Matching the shape, not an extension list,
# keeps a copy of any format prunable.
GENERATED_PICTURE_RE = re.compile(r"^\d{2,}-.+\.[^./]+$")


class Pictures:
    """Writes each picture once into `<stem>-img/` and hands back its relative path.

    Raster images are downscaled to `width` and saved as JPEG when Pillow is
    importable — a 35-screen record is a few MB instead of tens; without it they
    are copied as they are. SVG and anything else is copied unchanged.
    """

    def __init__(self, img_dir: Path, width: int, quality: int) -> None:
        self.dir, self.width, self.quality = img_dir, width, quality
        self.written: set[str] = set()
        self.done: dict[Path, str] = {}
        self.count = 0
        self.warned = False

    def _name(self, label: str, ext: str) -> Path:
        self.count += 1
        base = f"{self.count:02d}-{slug(label)[:48].rstrip('-')}"
        self.dir.mkdir(parents=True, exist_ok=True)
        self.written.add(f"{base}{ext}")
        return self.dir / f"{base}{ext}"

    def prune(self) -> None:
        """Delete files this copy generated earlier and no longer links.

        A re-bake after a screenshot was redacted must not leave the old file
        beside the new Markdown, where `git add` would commit it. Only names this
        class generates (`NN-<label>.<ext>`) in this copy's own directory
        are touched, and only those not written by this run.
        """
        if not self.dir.is_dir():
            return
        for f in self.dir.iterdir():
            if f.is_file() and f.name not in self.written and GENERATED_PICTURE_RE.match(f.name):
                f.unlink()
        with contextlib.suppress(OSError):  # still holds something that is not ours
            self.dir.rmdir()

    def rel(self, f: Path) -> str:
        return f"{self.dir.name}/{f.name}"

    def svg(self, svg: str, label: str) -> str:
        out = self._name(label, ".svg")
        out.write_text(svg if svg.endswith("\n") else svg + "\n", encoding="utf-8")
        return self.rel(out)

    def data(self, url: str, label: str) -> str | None:
        """A note's picture (a data URL, already downscaled by the reader) as a file."""
        m = re.match(r"data:image/([a-z0-9.+-]+);base64,(.*)$", url, re.I | re.S)
        if not m:
            return None
        ext = "." + m.group(1).lower().replace("jpeg", "jpg")
        if ext not in PICTURE_MIME:
            return None
        out = self._name(label, ext)
        out.write_bytes(base64.b64decode(m.group(2)))
        return self.rel(out)

    def file(self, src: Path, label: str) -> str:
        key = src.resolve()
        if key in self.done:
            return self.done[key]
        ext = src.suffix.lower()
        out = None
        if ext in RASTER_EXTS:
            try:
                from PIL import Image  # type: ignore[import-not-found]
            except ImportError:
                if not self.warned:
                    print(
                        "⚠  Pillow not installed: pictures copied at full size "
                        "(run with `--with pillow` to downscale them)",
                        file=sys.stderr,
                    )
                    self.warned = True
            else:
                out = self._name(label, ".jpg")
                with Image.open(src) as im:
                    if im.width > self.width:
                        size = (self.width, round(im.height * self.width / im.width))
                        im = im.resize(size, Image.Resampling.LANCZOS)
                    if im.mode in ("RGBA", "LA", "P"):
                        im = im.convert("RGBA")
                        flat = Image.new("RGB", im.size, "white")
                        flat.paste(im, mask=im.getchannel("A"))
                        im = flat
                    im.convert("RGB").save(out, "JPEG", quality=self.quality, optimize=True)
        if out is None:
            out = self._name(label, ext)
            shutil.copyfile(src, out)
        self.done[key] = self.rel(out)
        return self.done[key]


FENCE_RE = re.compile(
    r"^ {0,3}(`{3,}(?!.*`)|~{3,})"
)  # a backtick fence's info string has no backtick
CODE_SPAN_RE = re.compile(
    r"(?<![`\\])(`+)(?!`)(?:(?!\n[ \t]*\n).)*?(?<!`)\1(?!`)", re.S
)  # one paragraph, unescaped opener
REF_IMAGE_RE = re.compile(r"!\[([^\]]*)\](?:\[([^\]]*)\])?(?!\()")
REF_DEF_RE = re.compile(r"^( {0,3}\[)([^\]]+)(\]:[ \t]*)(<[^>]+>|\S+)", re.M)


def _prose_chunks(text: str) -> list[tuple[str, bool]]:
    """Split Markdown into (chunk, is_code) pieces: fenced blocks are code, the rest is prose."""
    out: list[tuple[str, bool]] = []
    cur: list[str] = []
    fence = ""
    for line in text.splitlines(keepends=True):
        m = FENCE_RE.match(line)
        if not fence and m:
            if cur:
                out.append(("".join(cur), False))
            cur, fence = [line], m.group(1)
        elif (
            fence
            and m
            and m.group(1)[0] == fence[0]
            and len(m.group(1)) >= len(fence)
            and not line.strip().strip(fence[0])
        ):
            cur.append(line)
            out.append(("".join(cur), True))
            cur, fence = [], ""
        else:
            cur.append(line)
    if cur:
        out.append(("".join(cur), bool(fence)))  # an unclosed fence runs to the end
    return out


def _outside_code_spans(text: str, fn: Callable[[str], str]) -> str:
    """`fn` over the parts of a prose chunk that are not inline code spans."""
    parts, pos = [], 0
    for m in CODE_SPAN_RE.finditer(text):
        parts += [fn(text[pos : m.start()]), m.group(0)]
        pos = m.end()
    return "".join(parts) + fn(text[pos:])


def github_body(it: dict, pics: Pictures) -> str:
    """A section's Markdown with drawspec fences and local pictures swapped for files."""
    text, diagrams = extract_drawspec(it["raw_body"])
    base: Path = it.get("base", Path.cwd())

    def local(src: str) -> str | None:
        src = src.strip("<>")
        if REMOTE_RE.match(src):
            return None
        f = base / src.replace("%20", " ")
        return pics.file(f, it["label"]) if f.is_file() else None

    def md_img(m: re.Match[str]) -> str:
        new = local(m.group(2))
        return f"{m.group(1)}{new}{m.group(3)}" if new else m.group(0)

    def html_img(m: re.Match[str]) -> str:
        new = local(m.group(2))
        return f"{m.group(1)}{new}{m.group(3)}" if new else m.group(0)

    def images(seg: str) -> str:
        return IMG_SRC_RE.sub(html_img, MD_IMAGE_RE.sub(md_img, seg))

    # Pictures, never code: a literal `![x](a.png)` in a fence or a span is an example.
    # Reference-style pictures (`![alt][ref]`) are rewritten at their `[ref]: path` definition.
    wanted: set[str] = set()

    def note_refs(seg: str) -> str:
        for m in REF_IMAGE_RE.finditer(seg):
            wanted.add(" ".join((m.group(2) or m.group(1)).split()).casefold())
        return seg

    def ref_defs(chunk: str) -> str:
        def swap(m: re.Match[str]) -> str:
            if " ".join(m.group(2).split()).casefold() not in wanted:
                return m.group(0)
            new = local(m.group(4))
            return f"{m.group(1)}{m.group(2)}{m.group(3)}{new}" if new else m.group(0)

        return REF_DEF_RE.sub(swap, chunk)

    chunks = _prose_chunks(text)
    for chunk, is_code in chunks:
        if not is_code:
            _outside_code_spans(chunk, note_refs)
    text = "".join(
        c if is_code else _outside_code_spans(c, lambda seg: images(ref_defs(seg)))
        for c, is_code in chunks
    )
    # After the pictures, so a diagram's own file is not taken for one of them.
    for (token, _), svg in zip(diagrams, it.get("svgs", []), strict=False):
        text = text.replace(token, f"![diagram]({pics.svg(svg, it['label'] + ' diagram')})")
    return text


def note_alert(label: str, quote: str | None, text: str, pictures: list[str] | None = None) -> str:
    """One note as a GitHub alert; an anchored note says which passage it is on."""
    if quote is None:
        head = f"**Review note** · {label}"
    elif quote:
        head = f"**Review note** on _“{' '.join(quote.split())}”_"
    else:
        head = f"**Review note** · {label} _(its passage changed since)_"
    lines = ["[!NOTE]", head, ""]
    if text.strip():
        lines += [ln.rstrip() for ln in text.strip().split("\n")]
    for i, rel in enumerate(pictures or [], 1):
        lines += ([""] if len(lines) > 3 else []) + [f"![note picture {i}]({rel})"]
    return "\n".join(("> " + ln).rstrip() for ln in lines)


def section_notes(
    notes: dict, domid: str, pictures: dict[str, list[str]] | None = None
) -> list[tuple[str, str | None, str]]:
    """(key, quote or None for the section note, text), the section note first.

    A note holding only pictures counts, so its pictures are not dropped.
    """
    pictures = pictures or {}
    rows: list[tuple[str, str | None, str]] = []
    if notes.get(domid, "").strip() or pictures.get(domid):
        rows.append((domid, None, notes.get(domid, "")))
    rows += [(key, quote, note) for key, quote, note in block_notes(notes, domid, pictures)]
    return rows


def build_github_markdown(
    parts: list[tuple[str, dict]],
    title: str,
    gen_date: str,
    notes: dict,
    single_label: str,
    html_name: str,
    pics: Pictures,
    reviewed: bool,
    note_pictures: dict[str, list[str]] | None = None,
) -> tuple[str, int]:
    """The Markdown copy GitHub renders; returns (text, notes placed)."""
    note_pictures = note_pictures or {}
    known = {it["domid"] for _, p in parts for it in p["items"]}
    placed = sum(len(section_notes(notes, d, note_pictures)) for d in known)

    def alert(label: str, key: str, quote: str | None, text: str) -> str:
        files = [pics.data(src, f"{label} note") for src in note_pictures.get(key, [])]
        return note_alert(label, quote, text, [f for f in files if f])

    if reviewed:
        lead = (
            f"> Reviewed copy of the {single_label.lower()}: the document as reviewed, with {placed} "
            f"note{'' if placed == 1 else 's'} under the sections they are about. "
        )
    else:
        lead = f"> Readable copy of the {single_label.lower()}: the document and its pictures. "
    out = [
        f"# {title} — {single_label}",
        "",
        lead + f"Generated {gen_date}. The annotatable version is [`{html_name}`]({html_name}).",
        "",
    ]
    single = len(parts) == 1
    for _, p in parts:
        if not single:
            head = (
                p["title"]
                if p["part_label"] == single_label
                else f"{p['part_label']} — {p['title']}"
            )
            out += [f"## {head}", ""]
        for it in p["items"]:
            depth = (2 if it["level"] == 2 else 3) + (0 if single else 1)
            out += [f"{'#' * depth} {it['label']}", ""]
            body = github_body(it, pics).strip()
            if body:
                out += [body, ""]
            for key, quote, text in section_notes(notes, it["domid"], note_pictures):
                out += [alert(it["label"], key, quote, text), ""]
    lost = sorted({k.split("~")[0] for k in notes if not k.endswith("~q")} - known)
    rows = [(d, *row) for d in lost for row in section_notes(notes, d, note_pictures)]
    if rows:
        out += ["## Unplaced notes — their section changed", ""]
        out += [alert(d, k, q, t) + "\n" for d, k, q, t in rows]
    return "\n".join(out).rstrip() + "\n", placed


# ---------------------------------------------------------------- CSS / JS / HTML template

CSS = r"""
:root{
  --bg:#fbfaf7;--fg:#1d1c1a;--muted:#5f5c56;--line:#e3ded4;
  --card:#ffffff;--accent:#0f766e;--accent2:#9a4a0b;--chip:#e8efed;
  --note:#fffaf0;--note-line:#d9a441;--note-fg:#7a3b06;--code:#f1eee8;--link:#0f766e;
  --measure:70ch;
  --serif:Charter,"Bitstream Charter","Iowan Old Style","Sitka Text",Cambria,Georgia,serif;
  --sans:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;
}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%}
body{
  margin:0;background:var(--bg);color:var(--fg);
  font:17px/1.65 var(--sans);
  padding-bottom:48px;
}
/* The document reads in a book face; the reader's own chrome (bars, buttons,
   headings, notes) stays in the UI face, so the two never blur together. */
.sec-body{font-family:var(--serif);font-size:1.06em;line-height:1.7}
.sec-body table,.sec-body pre{font-family:var(--sans)}
.sec-body pre{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace}
.wrap{max-width:calc(var(--measure) + 120px);margin:0 auto;padding:0 16px}
a{color:var(--link);text-underline-offset:2px}
code{background:var(--code);padding:.08em .35em;border-radius:5px;font-size:.86em;
  font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;word-break:break-word}
pre{background:var(--code);padding:12px;border-radius:8px;overflow:auto;font-size:.88em;line-height:1.5}
pre code{background:none;padding:0;font-size:1em}
.topbar{position:sticky;top:0;z-index:30;background:var(--bg);
  border-bottom:1px solid var(--line);backdrop-filter:saturate(120%) blur(6px)}
.topbar .wrap{display:flex;align-items:center;gap:8px;padding-top:10px;padding-bottom:10px}
.brand{font-weight:700;font-size:16px;margin-right:auto;letter-spacing:.2px;min-width:0;
  overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.brand small{font-weight:500;color:var(--muted);display:block;font-size:11px;letter-spacing:0}
.btn{appearance:none;border:1px solid var(--line);background:var(--card);color:var(--fg);
  border-radius:9px;padding:8px 11px;font-size:13px;font-weight:600;cursor:pointer;white-space:nowrap}
.btn:active{transform:translateY(1px)}
.btn:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
.btn.primary{background:var(--accent);border-color:var(--accent);color:#fff}
.count{font-size:12px;color:var(--muted);white-space:nowrap;font-weight:600}
.savestate{font-size:12px;font-weight:700;white-space:nowrap;transition:color .2s}
.savestate.ok{color:var(--accent)}
.savestate.warn{color:#9a4a0b}
.statusbar{border-bottom:1px solid var(--line);background:var(--card)}
.statusbar .wrap{padding:7px 16px;font-size:12px;color:var(--muted)}
#warnbar{display:none;background:#fff4e5;border-bottom:1px solid var(--note-line);color:#7c2d12}
#warnbar .wrap{padding:10px 16px;font-size:13px;line-height:1.45}
.hero{padding:34px 0 8px}
.hero h1{font-size:2rem;line-height:1.15;margin:.1em 0 .3em;letter-spacing:-.02em}
.hero p{color:var(--muted);margin:.3em 0;max-width:var(--measure)}
.help{border:1px solid var(--line);background:var(--card);border-radius:12px;padding:4px 14px;margin:14px 0}
.help summary{cursor:pointer;font-weight:600;padding:10px 0}
.help ul{margin:.2em 0 1em;padding-left:1.2em}
.help li{margin:.3em 0}
.toc{border:1px solid var(--line);background:var(--card);border-radius:12px;padding:4px 14px;margin:14px 0}
.toc>summary{cursor:pointer;font-weight:700;padding:11px 0;font-size:15px}
.toc-part{margin:2px 0;border-top:1px solid var(--line)}
.toc-part>summary{cursor:pointer;padding:9px 2px;font-weight:600;font-size:14px}
.toc-part ul{margin:.1em 0 .7em;padding-left:1.1em}
.toc-part li{margin:.22em 0;font-size:13.5px;line-height:1.4}
.toc-part a,.toc-flat a{text-decoration:none}
.toc-flat{margin:.1em 0 .8em;padding-left:1.1em}
.toc-flat li{margin:.25em 0;font-size:14px;line-height:1.4;break-inside:avoid}
.toc-flat li.sub{margin-left:1.1em;font-size:13px}
.toc-flat a:hover{text-decoration:underline}
.toc-part a:hover{text-decoration:underline}
.part{margin:30px 0}
.part-title{font-size:1.45rem;line-height:1.25;border-bottom:2px solid var(--accent);
  padding-bottom:8px;margin:18px 0 10px}
.badge{display:inline-block;font-size:10px;font-weight:800;text-transform:uppercase;letter-spacing:.06em;
  vertical-align:middle;padding:3px 7px;border-radius:6px;margin-right:8px}
.badge.spec,.badge.plan{background:var(--chip);color:var(--accent)}
.badge.workspace{background:var(--chip);color:var(--accent2)}
/* Two heading levels, told apart by size, weight and a rule: a ## section opens
   with a full-width rule; a ### section sits indented under it on a side rule. */
.sec{scroll-margin-top:72px}
.sec.l2{padding:22px 0 6px;border-top:1px solid var(--line);margin-top:18px}
.part>.sec.l2:first-of-type{border-top:none;margin-top:0}
.sec.l3{margin:6px 0 6px 2px;padding:2px 0 2px 14px;border-left:3px solid var(--line)}
.sec-h{margin:6px 0 8px;line-height:1.3}
h3.sec-h{font-size:1.3rem;font-weight:750}
h4.sec-h{font-size:1.08rem;font-weight:650;color:var(--fg)}
.sec.bare>.sec-h{margin-bottom:2px}
.chip{display:inline-block;font-family:ui-monospace,Menlo,monospace;font-size:12px;font-weight:700;
  color:var(--accent);background:var(--chip);border-radius:6px;padding:2px 7px;margin-right:8px;vertical-align:middle}
h4 .chip{font-size:11px;color:var(--muted)}
.sec-title{vertical-align:middle}
.sec-body{margin:.2em 0 .4em}
.sec-body p,.sec-body li,.sec-body blockquote{max-width:var(--measure)}
.sec-body p{margin:.6em 0}
.sec-body ul,.sec-body ol{margin:.5em 0;padding-left:1.35em}
.sec-body li{margin:.3em 0}
.sec-body h4,.sec-body h5,.sec-body h6{font-size:1em;margin:1em 0 .3em}
.sec-body blockquote{margin:.7em 0;padding:.5em .9em;border-left:3px solid var(--accent);
  background:var(--code);border-radius:0 8px 8px 0;color:var(--fg)}
.sec-body blockquote p{margin:.3em 0}
.sec-body figure.drawspec{margin:.8em 0;overflow-x:auto}
.sec-body figure.drawspec svg{display:block;max-width:100%;height:auto;margin:0 auto}
.sec-body table{border-collapse:separate;border-spacing:0;font-size:14px;line-height:1.45;margin:.8em 0;
  display:block;width:max-content;max-width:100%;overflow-x:auto;border:1px solid var(--line);border-radius:10px;background:var(--card)}
.sec-body th,.sec-body td{border-bottom:1px solid var(--line);padding:8px 12px;text-align:left;vertical-align:top}
.sec-body tr:last-child td{border-bottom:none}
.sec-body tbody tr:nth-child(even) td{background:color-mix(in srgb,var(--chip) 45%,transparent)}
.sec-body th{background:var(--chip);font-weight:700;font-size:12.5px;letter-spacing:.02em}
.sec-body strong{font-weight:700}
/* The note field: the one thing on the page that is the reviewer's, so it must
   not read as more document — but an empty one must not shout over the text
   either. Empty: a quiet dashed margin slip. Focused: it opens into a writing
   card. Written in: a solid amber card that stands out on a skim. */
.note{max-width:var(--measure);background:transparent;border:1.5px dashed var(--note-line);
  border-radius:10px;padding:6px 12px;margin:14px 0 20px;opacity:.78;
  transition:background .15s,box-shadow .15s,opacity .15s,padding .15s}
.note:hover{opacity:1}
.note:focus-within,.note.filled{opacity:1;background:var(--note);border-style:solid;
  border-left:4px solid var(--note-line);padding:10px 14px}
.note:focus-within{box-shadow:0 0 0 3px color-mix(in srgb,var(--note-line) 28%,transparent),0 6px 20px #0000000f}
.note-head{display:flex;align-items:center;gap:8px;cursor:text}
.note-ico{color:var(--note-fg);font-weight:800}
.note-label{font-size:11px;font-weight:800;color:var(--note-fg);text-transform:uppercase;letter-spacing:.07em}
.note-ref{margin-left:auto;font-family:ui-monospace,Menlo,monospace;font-size:10.5px;color:var(--muted);
  overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0}
/* While empty the label row collapses into the placeholder line beside the icon. */
.note:not(.filled):not(:focus-within){display:flex;align-items:center;gap:8px}
.note:not(.filled):not(:focus-within) .note-label,
.note:not(.filled):not(:focus-within) .note-ref{display:none}
.note:focus-within .note-head,.note.filled .note-head{margin-bottom:4px}
.note-ta{display:block;width:100%;border:none;background:transparent;color:var(--fg);font:inherit;font-size:16px;
  resize:none;outline:none;line-height:1.55;padding:2px 0;overflow:hidden;min-height:1.6em}
.note:focus-within .note-ta{min-height:4.8em}
.note-ta::placeholder{color:var(--muted);opacity:1;font-style:italic}
/* Pictures attached to a note: thumbnails under its field; tap one to see it at column width. */
.npics{display:flex;flex-wrap:wrap;gap:8px;margin-top:6px}
.npic{position:relative;margin:0}
.npic-view{display:block;padding:0;border:1px solid var(--line);border-radius:6px;background:#fff;cursor:zoom-in;line-height:0}
.npic-view img{display:block;max-width:160px;max-height:110px;object-fit:contain;border-radius:5px}
.npic.big{flex-basis:100%}
.npic.big .npic-view{cursor:zoom-out}
.npic.big .npic-view img{max-width:100%;max-height:none}
.npic-del{position:absolute;top:-8px;right:-8px;width:24px;height:24px;border-radius:50%;border:1px solid var(--line);
  background:var(--card);color:var(--fg);font-size:15px;line-height:1;cursor:pointer;padding:0}
.npic-view:focus-visible,.npic-del:focus-visible{outline:2px solid var(--link);outline-offset:2px}
.npic-warn{margin:6px 0 0;font-size:13px;color:#7c2d12}
.note.dropping{outline:2px dashed var(--note-line);outline-offset:2px}
.modal{position:fixed;inset:0;z-index:60;background:#0008;display:none;align-items:center;justify-content:center;padding:16px}
.modal.open{display:flex}
.modal-card{background:var(--card);border:1px solid var(--line);border-radius:14px;max-width:680px;width:100%;
  max-height:86vh;display:flex;flex-direction:column;padding:16px}
.modal-card h3{margin:.1em 0 .5em}
.modal-card p{color:var(--muted);font-size:13.5px;margin:.2em 0 .6em}
.modal-card textarea{width:100%;flex:1;min-height:220px;border:1px solid var(--line);border-radius:8px;
  background:var(--bg);color:var(--fg);font:13px/1.5 ui-monospace,Menlo,monospace;padding:10px;resize:vertical}
.modal-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:10px}
.hidden-input{display:none}
.toast{position:fixed;left:50%;transform:translateX(-50%);bottom:32px;z-index:70;background:#111;color:#fff;
  padding:9px 14px;border-radius:9px;font-size:13px;opacity:0;transition:opacity .25s;pointer-events:none}
.toast.show{opacity:.96}
/* Phone width: smaller type, the hint dropped. */
@media(max-width:600px){
  body{font-size:16px}
  .hero h1{font-size:1.45rem}
  .part-title{font-size:1.25rem}
  h3.sec-h{font-size:1.15rem}
  h4.sec-h{font-size:1rem}
  .sec.l3{padding-left:10px}
  .statusbar .hint{display:none}
  .topbar .btn{padding:7px 9px}
  .toast{bottom:24px}
}
/* Block notes: a faint ✎ in the right margin of every paragraph, item and table. */
.bn-host{position:relative}
.bn-btn{position:absolute;top:0;right:-34px;width:26px;height:26px;border-radius:7px;border:1px solid transparent;
  background:transparent;color:var(--note-fg);font-size:14px;line-height:1;cursor:pointer;opacity:.3;padding:0}
.bn-host:hover>.bn-btn,.bn-btn:focus-visible,.bn-btn.has{opacity:1;border-color:var(--note-line);background:var(--note)}
.bn-btn:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
.note.bnote{margin:6px 0 12px}
li>.note.bnote{margin:6px 0}
@media(max-width:820px){.bn-host{padding-right:30px}.bn-btn{right:0}}
@media print{.topbar,.statusbar,.help,.bn-btn,.note:not(.filled){display:none}}
/* Pictures: full column width, zoomed in place (see the zoom script). The frame
   scrolls sideways; its height follows the picture, so the page scrolls past it. */
.sec-body p:has(img){max-width:none}
.zwrap{margin:.6em 0}
.zbox{overflow-x:auto;overflow-y:hidden;touch-action:pan-x pan-y;border:1px solid var(--line);border-radius:8px;
  background:#fff;overscroll-behavior-x:contain}
.zbox>img,.zbox>svg{display:block;margin:0 auto;width:100%;max-width:none!important;height:auto;cursor:zoom-in;-webkit-user-drag:none;user-select:none}
.zwrap.on .zbox>img,.zwrap.on .zbox>svg{cursor:zoom-out}
.zbar{display:none;position:sticky;top:58px;z-index:5;align-items:center;gap:6px;padding:4px 0;background:var(--bg)}
.zwrap.on .zbar{display:flex}
.zbar button{font:inherit;font-size:14px;min-width:34px;height:30px;border:1px solid var(--line);border-radius:7px;
  background:var(--card);color:var(--fg);cursor:pointer}
.zpct{font-size:12px;color:var(--muted);min-width:3.4em;text-align:center}
.zhint{font-size:12px;color:var(--muted);overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0}
/* Reviewed copy (--bake): the notes as text, no controls. */
.note-text{white-space:pre-wrap;font-size:16px;line-height:1.55;overflow-wrap:anywhere}
body.baked #btn-import,body.baked #btn-export,body.baked .savestate,body.baked .statusbar,body.baked .help,
body.baked .bn-btn,body.baked #warnbar{display:none!important}
"""

JS = r"""
(function(){
  var NS = '__LS_NS__';
  // A reviewed copy (--bake) shows only the notes it was built with: nothing from
  // this browser's storage, nothing editable.
  var BAKED = __BAKED__;
  var tas = Array.prototype.slice.call(document.querySelectorAll('.note-ta'));
  // Pictures pasted or dropped onto a note, per note key, as data URLs. Kept in
  // IndexedDB rather than localStorage: a few screenshots fill localStorage's
  // ~5 MB, which would then refuse the note text as well.
  var PICS={},picPending={};
  // Settles once this browser's stored pictures are read (or cannot be): every
  // change to a note's pictures waits on it.
  var picsReady=Promise.resolve();
  var SEED_PICS=(typeof SPEC_SEED_PICTURES!=='undefined')?SPEC_SEED_PICTURES:{};
  function hasPics(t){var p=PICS[t.dataset.key];return !!(p&&p.length);}
  function hasNote(t){return t.value.trim()!==''||hasPics(t);}

  function autoGrow(t){t.style.height='auto';t.style.height=(t.scrollHeight)+'px';}
  function setFilled(t){var box=t.closest('.note');if(box){box.classList.toggle('filled',hasNote(t));}}
  function updateCount(){
    var n=0;tas.forEach(function(t){if(hasNote(t))n++;});
    var el=document.getElementById('count');if(el){el.textContent=n+' / '+tas.length+' notes';}
    return n;
  }
  var lsOK=true,dirty=false;
  try{localStorage.setItem('__vs__','1');localStorage.removeItem('__vs__');}catch(e){lsOK=false;}
  var WARN='⚠ Not saving — tap Save / Export';
  function nowStamp(){var d=new Date();return pad(d.getHours())+':'+pad(d.getMinutes())+':'+pad(d.getSeconds());}
  function setState(txt,cls){var el=document.getElementById('savestate');if(el){el.textContent=txt;el.className='savestate '+(cls||'');}}
  // An edit still inside the 350 ms debounce is saved on the way out, so closing
  // the page right after typing (no blur) no longer loses it (#541).
  function flushSaves(){Object.keys(pending).forEach(function(k){clearTimeout(saveTimers[k]);save(pending[k]);});pending={};}
  window.addEventListener('pagehide',flushSaves);
  // A picture this browser refused to store exists only in the page: leaving
  // warns, whatever a text-only copy to the clipboard did to `dirty`.
  var unstored={},storing={};
  // A picture still being prepared (picPending) or written (storing) is not yet
  // kept: closing the page then would drop it, whatever "Saved" says.
  function picsBusy(){return Object.keys(storing).length>0||Object.keys(picPending).some(function(k){return picPending[k]>0;});}
  window.addEventListener('beforeunload',function(e){flushSaves();
    if((!lsOK&&dirty)||Object.keys(unstored).length||picsBusy()){e.preventDefault();e.returnValue='';}});

  var saveTimers={},pending={};
  function save(t){
    if(!lsOK){dirty=true;setState(WARN,'warn');return;}
    var k=NS+t.dataset.key;
    try{
      // An empty note is stored as "", not removed: a missing key means "never
      // touched" and the loader falls back to the seed, so removing it brought a
      // seeded note back after the reviewer had deliberately cleared it (#477).
      localStorage.setItem(k,t.value.trim()===''?'':t.value);
      // A block note keeps its quote beside it, so it still says what it was
      // about after its paragraph changes (export and re-seed read `<key>~q`).
      if(t.closest('.bnote')){localStorage.setItem(k+'~q',t.dataset.quote||'');}
      dirty=true;setState('✓ Saved '+nowStamp(),'ok');
    }catch(e){dirty=true;lsOK=false;document.getElementById('warnbar').style.display='block';setState(WARN,'warn');}
  }
  var SEED=(typeof SPEC_SEED_NOTES!=='undefined')?SPEC_SEED_NOTES:{};
  function wire(t){
    // Seed first, then let storage override it. With the read inside the same
    // try as the seed, a throwing localStorage skipped the seed too and the
    // reader came up empty exactly when it could save nothing (#477).
    if(Object.prototype.hasOwnProperty.call(SEED,t.dataset.key)){
      var sv=SEED[t.dataset.key];if(typeof sv==='string'){t.value=sv;}}
    if(!BAKED){try{var v=localStorage.getItem(NS+t.dataset.key);if(v!=null){t.value=v;}}catch(e){}}
    var sp=SEED_PICS[t.dataset.key];
    if(Array.isArray(sp)&&!PICS[t.dataset.key]){PICS[t.dataset.key]=sp.filter(function(s){return typeof s==='string';});}
    renderPics(t);
    autoGrow(t);setFilled(t);
    if(!BAKED){wirePictureInput(t);}
    t.addEventListener('input',function(){
      autoGrow(t);setFilled(t);updateCount();dirty=true;
      var k=t.dataset.key;pending[k]=t;
      clearTimeout(saveTimers[k]);
      saveTimers[k]=setTimeout(function(){delete pending[k];save(t);},350);
    });
    t.addEventListener('blur',function(){
      save(t);
      // An emptied block note folds away again; its ✎ stays to reopen it.
      var box=t.closest('.bnote');
      if(box&&!hasNote(t)&&!picPending[t.dataset.key]){closeBlock(box);}
    });
  }

  // ---- Pictures in notes. Ctrl+V of a screenshot, or a picture file dropped on
  // the field, attaches it to that note: a thumbnail under the field (tap to
  // enlarge, × to remove), kept in IndexedDB, carried by Save / Export.
  var PIC_EDGE=1600,PIC_KEEP=300*1024;
  function picFiles(dt){
    var out=[];if(!dt)return out;
    if(dt.items&&dt.items.length){Array.prototype.forEach.call(dt.items,function(it){
      if(it.kind==='file'&&/^image\//.test(it.type)){var f=it.getAsFile();if(f)out.push(f);}});}
    else if(dt.files){Array.prototype.forEach.call(dt.files,function(f){if(/^image\//.test(f.type))out.push(f);});}
    return out;
  }
  function hasFiles(dt){return !!dt&&Array.prototype.indexOf.call(dt.types||[],'Files')>=0;}
  function asDataURL(blob){return new Promise(function(res,rej){var r=new FileReader();
    r.onload=function(){res(String(r.result));};r.onerror=function(){rej(r.error);};r.readAsDataURL(blob);});}
  // A full-screen screenshot stays legible at 1600 px on its long edge; a small
  // picture is kept as it came, and a re-encode stays PNG when that is small
  // (text and UI compress well in it), JPEG otherwise.
  function shrink(file){
    return new Promise(function(res,rej){
      var u=URL.createObjectURL(file),im=new Image();
      im.onload=function(){
        URL.revokeObjectURL(u);
        var w=im.naturalWidth,h=im.naturalHeight,s=Math.min(1,PIC_EDGE/Math.max(w,h,1));
        if(s===1&&file.size<=PIC_KEEP&&/^image\/(png|jpeg|gif|webp)$/.test(file.type)){asDataURL(file).then(res,rej);return;}
        var c=document.createElement('canvas');c.width=Math.max(1,Math.round(w*s));c.height=Math.max(1,Math.round(h*s));
        var g=c.getContext('2d');g.fillStyle='#fff';g.fillRect(0,0,c.width,c.height);g.drawImage(im,0,0,c.width,c.height);
        var png=c.toDataURL('image/png');
        res(png.length<=PIC_KEEP*4/3?png:c.toDataURL('image/jpeg',0.85));
      };
      im.onerror=function(){URL.revokeObjectURL(u);rej(new Error('unreadable picture'));};
      im.src=u;
    });
  }
  var picDB=null;
  function openPicDB(){
    if(picDB)return picDB;
    picDB=new Promise(function(res,rej){
      try{var r=indexedDB.open('arsenal-reader-pictures',1);
        r.onupgradeneeded=function(){r.result.createObjectStore('pics');};
        r.onsuccess=function(){res(r.result);};r.onerror=function(){rej(r.error);};}
      catch(e){rej(e);}
    });
    return picDB;
  }
  function picTx(mode,fn){return openPicDB().then(function(db){return new Promise(function(res,rej){
    var tx=db.transaction('pics',mode),out=fn(tx.objectStore('pics'));
    tx.oncomplete=function(){res(out&&'result' in out?out.result:undefined);};
    tx.onerror=tx.onabort=function(){rej(tx.error||new Error('picture store failed'));};});});}
  // A picture that could not be stored stays on the page and in the export; the
  // reviewer is told, in the note and in the bar, so it is never lost silently.
  function picSaved(t,ok){
    var box=t.closest('.note'),w=box&&box.querySelector('.npic-warn');
    if(ok){delete unstored[t.dataset.key];}else{unstored[t.dataset.key]=1;}
    if(!box)return;
    if(ok){if(w)w.remove();return;}
    dirty=true;
    if(!w){w=document.createElement('p');w.className='npic-warn';w.setAttribute('role','alert');
      w.textContent='⚠ This browser could not store the picture. It stays until you close the page — use Save / Export to keep it.';
      box.appendChild(w);}
    setState('⚠ Picture not stored — tap Save / Export','warn');
  }
  function seededPics(k){var s=SEED_PICS[k];return Array.isArray(s)&&s.length>0;}
  function storePics(t){
    var k=t.dataset.key,v=(PICS[k]||[]).slice();
    // A note left with no pictures loses its entry rather than keeping an empty
    // one — unless the page was built with pictures for it: then the empty list
    // is the reviewer's choice, and it must outrank the seed on the next load.
    var p;try{p=picTx('readwrite',function(st){if(v.length||seededPics(k)){st.put(v,NS+k);}else{st.delete(NS+k);}});}
    catch(e){p=Promise.reject(e);}
    storing[k]=(storing[k]||0)+1;
    function done(ok){if(--storing[k]<=0)delete storing[k];picSaved(t,ok);}
    return p.then(function(){done(true);},function(){done(false);});
  }
  function renderPics(t){
    var box=t.closest('.note');if(!box)return;
    var list=PICS[t.dataset.key]||[],wrap=box.querySelector('.npics');
    if(!list.length){if(wrap)wrap.remove();return;}
    if(!wrap){wrap=document.createElement('div');wrap.className='npics';t.parentNode.insertBefore(wrap,t.nextSibling);}
    wrap.textContent='';
    list.forEach(function(src,i){
      var fig=document.createElement('figure');fig.className='npic';
      var view=document.createElement('button');view.type='button';view.className='npic-view';
      view.setAttribute('aria-expanded','false');view.setAttribute('aria-label','Picture '+(i+1)+' of this note — enlarge');
      var img=document.createElement('img');img.src=src;img.alt='Picture '+(i+1)+' attached to this note';
      view.appendChild(img);
      view.addEventListener('click',function(){var on=fig.classList.toggle('big');
        view.setAttribute('aria-expanded',on?'true':'false');
        view.setAttribute('aria-label','Picture '+(i+1)+' of this note — '+(on?'shrink':'enlarge'));});
      fig.appendChild(view);
      // A mouse press would focus the button, and focus inside the note grows its
      // field, moving the button before the release: no click. Keyboard focus is
      // unaffected.
      wrap.onmousedown=function(e){if(e.target.closest('button'))e.preventDefault();};
      if(!BAKED){
        var del=document.createElement('button');del.type='button';del.className='npic-del';
        del.textContent='×';del.setAttribute('aria-label','Remove picture '+(i+1));
        // By the picture the reviewer clicked, not by its position: the stored
        // pictures may replace the displayed list before this runs, and an index
        // would then delete one that was never on screen. Gone from the list
        // by then: nothing to remove.
        del.addEventListener('click',function(){
          picsReady.then(function(){
            var at=(PICS[t.dataset.key]||[]).indexOf(src);if(at<0)return;
            PICS[t.dataset.key].splice(at,1);renderPics(t);setFilled(t);updateCount();storePics(t);
            t.focus();toast('Picture removed');});});
        fig.appendChild(del);
      }
      wrap.appendChild(fig);
    });
  }
  function addPics(t,files){
    var k=t.dataset.key;
    // Pending, so a blur before the picture lands does not fold an empty block
    // note away (and out of the export); after the stored pictures are read, so
    // a new one is added to them rather than replacing them.
    picPending[k]=(picPending[k]||0)+1;
    var attached=0;
    return files.reduce(function(chain,f){return chain.then(function(){
      return shrink(f).then(function(src){(PICS[k]=PICS[k]||[]).push(src);attached++;},
                            function(){toast('That picture could not be read');});});},picsReady)
      .then(function(){
        picPending[k]--;if(picPending[k]<=0)delete picPending[k];
        var box=t.closest('.bnote');
        // Not while another attachment to this note is still being prepared: it
        // would land on a note that is gone and miss the export.
        if(box&&!hasNote(t)&&!picPending[k]&&document.activeElement!==t){closeBlock(box);return attached;}
        renderPics(t);setFilled(t);updateCount();dirty=true;
        // Text and quote too: a block note holding only a picture still says what it is on.
        save(t);return storePics(t).then(function(){return attached;});
      });
  }
  // Says how many pictures were attached, not how many were offered: a refused
  // one has already said so, and that message must not be overwritten.
  function attachedToast(n){if(n>0)toast(n===1?'Picture attached':n+' pictures attached');}
  function wirePictureInput(t){
    var box=t.closest('.note');
    t.addEventListener('paste',function(e){
      var fs=picFiles(e.clipboardData);if(!fs.length)return;
      // A copy that is also text (cells from a spreadsheet, a passage from a
      // word processor, which put a rendering of it on the clipboard too) is a
      // text paste: it pastes as usual and attaches nothing.
      var txt='';try{txt=e.clipboardData.getData('text/plain');}catch(_){}
      if(txt)return;
      e.preventDefault();
      addPics(t,fs).then(attachedToast);
    });
    if(!box)return;
    box.addEventListener('dragover',function(e){if(hasFiles(e.dataTransfer)){e.preventDefault();box.classList.add('dropping');}});
    box.addEventListener('dragleave',function(){box.classList.remove('dropping');});
    box.addEventListener('drop',function(e){
      box.classList.remove('dropping');
      if(!hasFiles(e.dataTransfer))return;e.preventDefault();
      var fs=picFiles(e.dataTransfer);
      if(!fs.length){toast('Only pictures can be attached to a note');return;}
      addPics(t,fs).then(attachedToast);
    });
  }
  tas.forEach(wire);

  // ---- Block notes: a ✎ beside every paragraph, list item and table. The key is
  // the section id plus a hash of the block's text, so a note stays with its
  // paragraph when others are added around it; `<key>~q` carries the quoted text.
  function hash(s){var h=5381;for(var i=0;i<s.length;i++){h=((h<<5)+h+s.charCodeAt(i))|0;}return (h>>>0).toString(36);}
  function plain(el){var c=el.cloneNode(true);
    Array.prototype.forEach.call(c.querySelectorAll('.bn-btn,.bnote,ul,ol'),function(x){x.remove();});
    return c.textContent.replace(/\s+/g,' ').trim();}
  function quoteOf(text){return text.length>90?text.slice(0,87)+'…':text;}
  var hosts={},blockBtn={};
  function hostsOf(body){
    var out=[];
    Array.prototype.forEach.call(body.children,function(el){
      var tag=el.tagName;
      if(tag==='UL'||tag==='OL'){Array.prototype.forEach.call(el.querySelectorAll('li'),function(li){out.push(li);});return;}
      if(tag==='HR')return;
      if(tag==='TABLE'||tag==='PRE'||tag==='FIGURE'){
        // These scroll sideways; the ✎ goes on a wrapper so it does not scroll away.
        var w=document.createElement('div');el.parentNode.insertBefore(w,el);w.appendChild(el);el=w;}
      out.push(el);
    });
    return out;
  }
  Array.prototype.forEach.call(document.querySelectorAll('article.sec'),function(art){
    var body=art.querySelector(':scope > .sec-body');if(!body)return;
    var seen={};
    hostsOf(body).forEach(function(el){
      var text=plain(el);if(text==='')return;
      var h=hash(text);seen[h]=(seen[h]||0)+1;
      var key=art.id+'~'+h+(seen[h]>1?'-'+seen[h]:'');
      el.classList.add('bn-host');el.dataset.bkey=key;el.dataset.quote=quoteOf(text);
      var b=document.createElement('button');
      b.type='button';b.className='bn-btn';b.textContent='✎';
      b.title='Note on this';b.setAttribute('aria-label','Add a note on this point');
      b.addEventListener('click',function(e){e.preventDefault();openBlock(key,true);});
      el.appendChild(b);hosts[key]=el;blockBtn[key]=b;
    });
  });
  // A key with no `~` is a section note whose section is gone; it goes to the
  // unplaced area, never into whatever element happens to share its id (#541).
  function openBlock(key,focus,quote){
    var t=null;tas.forEach(function(x){if(x.dataset.key===key)t=x;});
    if(!t){
      var host=hosts[key],art=key.indexOf('~')<0?null:document.getElementById(key.split('~')[0]);
      if(!host&&!art)art=unplaced();
      var q=host?host.dataset.quote:(quote||'');
      var box=document.createElement('div');box.className='note bnote';
      var head=document.createElement('label');head.className='note-head';
      var ico=document.createElement('span');ico.className='note-ico';ico.textContent='✎';
      var lab=document.createElement('span');lab.className='note-label';lab.textContent='Your note';
      var ref=document.createElement('span');ref.className='note-ref';
      ref.textContent=host?'¶ '+q:(q?'¶ (text changed) '+q:'¶ text changed since this note');
      head.appendChild(ico);head.appendChild(lab);head.appendChild(ref);
      t=document.createElement('textarea');t.className='note-ta';t.rows=1;
      t.placeholder='Note on this point…';t.dataset.key=key;t.dataset.quote=q;
      if(art){t.dataset.label=art.dataset.label||'';t.dataset.part=art.dataset.part||'';t.dataset.ref=art.dataset.ref||'';}
      box.appendChild(head);box.appendChild(t);
      if(host&&host.tagName==='LI'){host.appendChild(box);}
      else if(host){host.parentNode.insertBefore(box,host.nextSibling);}
      else{var sn=art.querySelector(':scope > .note');art.insertBefore(box,sn);}
      tas.push(t);wire(t);
      if(blockBtn[key])blockBtn[key].classList.add('has');
      updateCount();
    }
    if(focus)t.focus();
    return t;
  }
  // Notes whose section no longer exists (a heading renamed or removed) are never
  // dropped: they collect here, after the document, and still export.
  function unplaced(){
    var u=document.getElementById('bn-unplaced');
    if(!u){u=document.createElement('article');u.id='bn-unplaced';u.className='sec l2';
      u.dataset.label='Unplaced notes';u.dataset.ref='unplaced';u.dataset.part='Unplaced notes';
      var h=document.createElement('h3');h.className='sec-h';h.textContent='Unplaced notes — their section changed';
      u.appendChild(h);var parts=document.querySelectorAll('section.part');
      var last=parts[parts.length-1];(last||document.body).appendChild(u);}
    return u;
  }
  function closeBlock(box){
    var t=box.querySelector('.note-ta');var i=tas.indexOf(t);if(i>=0)tas.splice(i,1);
    if(blockBtn[t.dataset.key])blockBtn[t.dataset.key].classList.remove('has');
    box.remove();updateCount();
  }
  // Reopen every block note that has text, from the seed or this browser —
  // including one whose paragraph changed, which lands at the end of its section.
  (function(){
    var keys={};
    Object.keys(SEED).forEach(function(k){keys[k]=1;});
    Object.keys(SEED_PICS).forEach(function(k){keys[k]=1;});
    if(!BAKED){try{for(var i=0;i<localStorage.length;i++){var k=localStorage.key(i);
      if(k&&k.indexOf(NS)===0)keys[k.slice(NS.length)]=1;}}catch(e){}}
    Object.keys(keys).sort().forEach(function(k){
      if(/~q$/.test(k))return;
      var v=null;
      if(!BAKED){try{v=localStorage.getItem(NS+k);}catch(e){}}
      if(v==null&&typeof SEED[k]==='string')v=SEED[k];
      var q=quoteFor(k);
      var sp=SEED_PICS[k];
      if((v&&v.trim()!=='')||(Array.isArray(sp)&&sp.length))openBlock(k,false,q||'');
    });
  })();
  function quoteFor(k){
    var q=null;if(!BAKED){try{q=localStorage.getItem(NS+k+'~q');}catch(e){}}
    if(q==null&&typeof SEED[k+'~q']==='string')q=SEED[k+'~q'];
    return q;
  }
  // Pictures this browser stored override the seed, as note text does. The read
  // is asynchronous; picture changes wait on `picsReady`, so none is overwritten.
  if(!BAKED){
    try{
      picsReady=openPicDB().then(function(db){return new Promise(function(res,rej){
        // Only this document's keys (one store serves every reader on this
        // origin), and an entry that holds no picture is removed as it is met —
        // except for a note the page was seeded with pictures for: there the
        // empty entry records that the reviewer removed them.
        var tx=db.transaction('pics','readwrite'),out={};
        var cur=tx.objectStore('pics').openCursor(IDBKeyRange.bound(NS,NS+'￿'));
        cur.onsuccess=function(){var c=cur.result;if(!c)return;var k=String(c.key);
          var v=Array.isArray(c.value)?c.value.filter(function(s){return typeof s==='string';}):[];
          if(v.length||seededPics(k.slice(NS.length))){out[k.slice(NS.length)]=v;}else{c.delete();}
          c.continue();};
        tx.oncomplete=function(){res(out);};tx.onerror=tx.onabort=function(){rej(tx.error);};});})
      .then(function(saved){
        Object.keys(saved).forEach(function(k){
          var t=null;tas.forEach(function(x){if(x.dataset.key===k)t=x;});
          if(!t){if(!saved[k].length)return;t=openBlock(k,false,quoteFor(k)||'');}
          PICS[k]=saved[k].filter(function(s){return typeof s==='string';});
          renderPics(t);setFilled(t);
        });
        updateCount();
      }).then(null,function(){});
    }catch(e){picsReady=Promise.resolve();}
  }
  // Reviewed copy: each note becomes its text at full length, and an empty field goes.
  if(BAKED){
    document.body.classList.add('baked');
    tas.forEach(function(t){
      var box=t.closest('.note');
      if(!hasNote(t)){box.remove();return;}
      var d=document.createElement('div');d.className='note-text';d.textContent=t.value;
      t.replaceWith(d);box.classList.add('filled');
      var lab=box.querySelector('.note-label');if(lab)lab.textContent='Review note';
    });
    return;
  }
  updateCount();
  if(lsOK){setState('✓ Auto-saving','ok');}else{document.getElementById('warnbar').style.display='block';setState(WARN,'warn');}

  function toast(msg){var el=document.getElementById('toast');el.textContent=msg;el.classList.add('show');setTimeout(function(){el.classList.remove('show');},1900);}
  function pad(n){return n<10?'0'+n:''+n;}
  function today(){var d=new Date();return d.getFullYear()+'-'+pad(d.getMonth()+1)+'-'+pad(d.getDate());}
  function stamp(){var d=new Date();return today()+'-'+pad(d.getHours())+pad(d.getMinutes());}
  // Named like the reader, <repo>-<doc>-v<N>-<YYYY-MM-DD-HHMM>-notes.md, stamped at export.
  function exportBase(){return '__EXPORT_STEM__-'+stamp()+'-notes';}

  // With pictures the export is a .zip holding `<base>.md` and `<base>-img/NN.ext`,
  // the Markdown linking each picture by that path: a session reads the notes and
  // opens a picture only when a note needs it, instead of paying for it inline.
  function buildExport(base){
    var byPart={},order=[],data={},n=0,files=[],picmap={};
    // Document order, so a block note sits beside its section's own note.
    tas.slice().sort(function(a,b){return a.compareDocumentPosition(b)&4?-1:1;}).forEach(function(t){
      if(!hasNote(t))return;n++;
      data[t.dataset.key]=t.value.trim()===''?'':t.value;
      if(t.closest('.bnote')){data[t.dataset.key+'~q']=t.dataset.quote||'';}
      var refs=(PICS[t.dataset.key]||[]).map(function(src){
        var m=/^data:image\/([a-z0-9.+-]+)/i.exec(src),ext=m?m[1].toLowerCase().replace('jpeg','jpg').replace('svg+xml','svg'):'png';
        var name=base+'-img/'+pad2(files.length+1)+'.'+ext;files.push({name:name,src:src});return name;});
      if(refs.length)picmap[t.dataset.key]=refs;
      var part=t.dataset.part||'Other';
      if(!byPart[part]){byPart[part]=[];order.push(part);}
      byPart[part].push({label:t.dataset.label,ref:t.dataset.ref||keyFromDom(t.dataset.key,t),
                         quote:t.closest('.bnote')?(t.dataset.quote||''):null,note:t.value,pics:refs});
    });
    var lines=['# __DOC_LABEL__ notes','','_Exported '+today()+' · '+n+' note'+(n===1?'':'s')+'._','',
      '> Send this file back to continue the review. Notes are embedded as data at the bottom','> so importing this file restores them in the reader.',''];
    order.forEach(function(part){
      lines.push('## '+part,'');
      byPart[part].forEach(function(it){
        lines.push('**'+it.label+'**  `'+it.ref+'`');
        if(it.quote!==null){lines.push(it.quote?'> ¶ _“'+it.quote+'”_':'> ¶ _(text changed since this note)_','>');}
        if(it.note.trim()!==''){it.note.split('\n').forEach(function(ln){lines.push('> '+ln);});}
        it.pics.forEach(function(p,i){
          if(i||it.note.trim()!=='')lines.push('>');
          lines.push('> ![picture '+(i+1)+'](<'+p+'>)');});
        lines.push('');
      });
    });
    // Which page wrote this, so an import into a different page can say so.
    lines.push('<!-- SPEC-NOTES-DOC __EXPORT_STEM__ -->');
    // Which picture files belong to which note. Its own block, so a reader or
    // seeder from before pictures reads the notes and ignores it.
    if(files.length){lines.push('<!-- SPEC-NOTES-PICTURES');lines.push(JSON.stringify(picmap));lines.push('-->');}
    lines.push('<!-- SPEC-NOTES-DATA');
    lines.push(JSON.stringify(data));
    lines.push('-->');
    return{text:lines.join('\n'),n:n,files:files};
  }
  function pad2(n){return n<10?'0'+n:''+n;}
  function dataBytes(src){var i=src.indexOf(','),b=atob(src.slice(i+1)),u=new Uint8Array(b.length);
    for(var j=0;j<b.length;j++)u[j]=b.charCodeAt(j);return u;}
  // A stored (uncompressed) zip: pictures are already compressed, and a writer
  // this small needs no library in an offline page.
  var CRC=null;
  function crc32(b){
    if(!CRC){CRC=[];for(var n=0;n<256;n++){var c=n;for(var k=0;k<8;k++)c=c&1?0xEDB88320^(c>>>1):c>>>1;CRC[n]=c>>>0;}}
    var x=-1;for(var i=0;i<b.length;i++)x=CRC[(x^b[i])&255]^(x>>>8);return (x^-1)>>>0;
  }
  function zipBlob(entries){
    var out=[],cd=[],off=0,enc=new TextEncoder(),cdLen=0;
    entries.forEach(function(e){
      var nm=enc.encode(e.name),crc=crc32(e.bytes),sz=e.bytes.length;
      var h=new DataView(new ArrayBuffer(30));
      h.setUint32(0,0x04034b50,true);h.setUint16(4,20,true);h.setUint16(6,0x0800,true);
      h.setUint16(12,0x21,true);h.setUint32(14,crc,true);h.setUint32(18,sz,true);h.setUint32(22,sz,true);
      h.setUint16(26,nm.length,true);
      out.push(new Uint8Array(h.buffer),nm,e.bytes);
      var c=new DataView(new ArrayBuffer(46));
      c.setUint32(0,0x02014b50,true);c.setUint16(4,20,true);c.setUint16(6,20,true);c.setUint16(8,0x0800,true);
      c.setUint16(14,0x21,true);c.setUint32(16,crc,true);c.setUint32(20,sz,true);c.setUint32(24,sz,true);
      c.setUint16(28,nm.length,true);c.setUint32(42,off,true);
      cd.push(new Uint8Array(c.buffer),nm);cdLen+=46+nm.length;
      off+=30+nm.length+sz;
    });
    var end=new DataView(new ArrayBuffer(22));
    end.setUint32(0,0x06054b50,true);end.setUint16(8,entries.length,true);end.setUint16(10,entries.length,true);
    end.setUint32(12,cdLen,true);end.setUint32(16,off,true);
    return new Blob(out.concat(cd,[new Uint8Array(end.buffer)]),{type:'application/zip'});
  }
  // Read a zip: stored entries, and deflated ones where the browser can inflate.
  function unzip(buf){
    var v=new DataView(buf),u8=new Uint8Array(buf),dec=new TextDecoder(),i=buf.byteLength-22;
    while(i>=0&&v.getUint32(i,true)!==0x06054b50)i--;
    if(i<0)return Promise.reject(new Error('not a zip'));
    var n=v.getUint16(i+10,true),p=v.getUint32(i+16,true),jobs=[];
    for(var e=0;e<n;e++){
      if(v.getUint32(p,true)!==0x02014b50)break;
      var method=v.getUint16(p+10,true),crc=v.getUint32(p+16,true),csz=v.getUint32(p+20,true),usz=v.getUint32(p+24,true),
          nl=v.getUint16(p+28,true),
          xl=v.getUint16(p+30,true),cl=v.getUint16(p+32,true),lo=v.getUint32(p+42,true);
      var name=dec.decode(u8.subarray(p+46,p+46+nl));
      var start=lo+30+v.getUint16(lo+26,true)+v.getUint16(lo+28,true),raw=u8.slice(start,start+csz);
      p+=46+nl+xl+cl;
      if(/\/$/.test(name))continue;
      // [name, bytes, damaged]: bytes are null for a member this browser cannot
      // read; `damaged` is set when they do not match the length and CRC the
      // archive recorded, and such a member is never used.
      jobs.push((function(name,method,raw,crc,usz){
        function check(b){return b.length===usz&&crc32(b)===crc?[name,b,false]:[name,null,true];}
        if(method===0)return Promise.resolve(check(raw));
        if(method===8&&typeof DecompressionStream!=='undefined'){
          return new Response(new Blob([raw]).stream().pipeThrough(new DecompressionStream('deflate-raw')))
            .arrayBuffer().then(function(b){return check(new Uint8Array(b));},function(){return[name,null,true];});}
        return Promise.resolve([name,null,false]);
      })(name,method,raw,crc,usz));
    }
    return Promise.all(jobs);
  }
  function keyFromDom(domkey,t){var box=t.closest('.note');var r=box?box.querySelector('.note-ref'):null;return r?r.textContent:domkey;}

  function download(name,text){
    try{var blob=text instanceof Blob?text:new Blob([text],{type:'text/markdown'});var url=URL.createObjectURL(blob);
        var a=document.createElement('a');a.href=url;a.download=name;
        document.body.appendChild(a);a.click();
        setTimeout(function(){URL.revokeObjectURL(url);a.remove();},1500);return true;}catch(e){return false;}
  }

  var modal=document.getElementById('modal');
  var modalTa=document.getElementById('modal-ta');
  // A real dialog: focus moves in and comes back, and the page behind is inert
  // so Tab cannot wander off under the overlay (#541).
  var modalReturn=null;
  function setInert(on){Array.prototype.forEach.call(document.body.children,function(c){if(c!==modal)c.inert=on;});}
  function openModal(text){modalTa.value=text;modalReturn=document.activeElement;
    modal.classList.add('open');setInert(true);document.getElementById('modal-copy').focus();}
  function closeModal(){if(!modal.classList.contains('open'))return;
    modal.classList.remove('open');setInert(false);
    if(modalReturn&&modalReturn.focus)modalReturn.focus();modalReturn=null;}

  var lastExport=null;
  function exportFile(r,base){
    if(!r.files.length)return{name:base+'.md',body:r.text};
    var enc=new TextEncoder(),entries=[{name:base+'.md',bytes:enc.encode(r.text)}];
    r.files.forEach(function(f){entries.push({name:f.name,bytes:dataBytes(f.src)});});
    return{name:base+'.zip',body:zipBlob(entries)};
  }
  // After the stored pictures are read (or cannot be): on a reload the text is back
  // at once and the pictures a moment later, and an export in between would
  // leave them out. `picsReady` always settles, so a failed read never blocks it.
  document.getElementById('btn-export').addEventListener('click',function(){picsReady.then(doExport);});
  function doExport(){
    var base=exportBase(),r=buildExport(base);
    if(r.n===0){toast('No notes yet — add some first.');return;}
    lastExport=exportFile(r,base);
    var mp=document.getElementById('modal-p');
    if(mp){mp.textContent=r.files.length?
      'Downloaded as a .zip: the Markdown file and its '+r.files.length+' picture'+(r.files.length===1?'':'s')+
      '. Send the whole .zip back. Copying the text below keeps the notes but not the pictures.':
      'Downloaded as a Markdown file. You can also copy the text below and paste it back.';}
    var saved=download(lastExport.name,lastExport.body);openModal(r.text);
    // download() returning only means the download was REQUESTED; a browser can
    // still block or drop it. So `dirty` — what arms the unload warning — is
    // cleared only on a confirmed copy: the clipboard promise fulfilling.
    var cp=null;
    try{if(navigator.clipboard&&navigator.clipboard.writeText){cp=navigator.clipboard.writeText(r.text);}}catch(e){cp=null;}
    if(cp&&typeof cp.then==='function'){cp.then(function(){dirty=false;setState('✓ Copied to clipboard '+nowStamp(),'ok');},function(){});}
    if(!saved){setState('⚠ Download blocked — copy the notes from this box','warn');
               toast('Download blocked — copy the notes before leaving');return;}
    setState('Download requested '+nowStamp(),'ok');
    toast('Download requested — '+r.n+' note'+(r.n===1?'':'s'));
  }

  document.getElementById('modal-copy').addEventListener('click',function(){
    // Success is reported only once a copy actually happened: the legacy
    // execCommand returned true, or the clipboard promise fulfilled. Claiming it
    // before writeText settled told the reviewer a rejected copy had worked (#477).
    function report(ok){if(ok){dirty=false;setState('✓ Copied to clipboard '+nowStamp(),'ok');}
                        toast(ok?'Copied to clipboard':'Select the text and copy');}
    modalTa.select();var legacy=false;try{legacy=document.execCommand('copy')===true;}catch(e){}
    if(legacy){report(true);return;}
    var p=null;
    try{if(navigator.clipboard&&navigator.clipboard.writeText){p=navigator.clipboard.writeText(modalTa.value);}}catch(e){p=null;}
    if(p&&typeof p.then==='function'){p.then(function(){report(true);},function(){report(false);});}
    else{report(false);}
  });
  document.getElementById('modal-dl').addEventListener('click',function(){
    if(lastExport)download(lastExport.name,lastExport.body);toast('Download requested');});
  document.getElementById('modal-close').addEventListener('click',closeModal);
  modal.addEventListener('click',function(e){if(e.target===modal)closeModal();});
  modal.addEventListener('keydown',function(e){if(e.key==='Escape')closeModal();});

  // buildExport only ever writes strings, but an import takes whatever the file
  // holds: an object arrives as "[object Object]", an array joins on commas,
  // null becomes "null" — each then persisted over notes the reviewer wrote.
  // The realistic trigger is a hand-edited or truncated export, not an attack;
  // it just fails in the least useful way, silently and destructively. Skip
  // anything that is not a string and say how many were skipped.
  function applyData(obj,pics){
    var applied=0,skipped=0,unplaced=0,np=0;pics=pics||{};
    // Every note gets a textarea first — including a section note whose section
    // is gone, which lands under "Unplaced notes" instead of being dropped (#541).
    Object.keys(obj).forEach(function(k){
      if(!/~q$/.test(k)&&typeof obj[k]==='string'&&(obj[k].trim()!==''||(pics[k]&&pics[k].length))){
        openBlock(k,false,typeof obj[k+'~q']==='string'?obj[k+'~q']:'');}
    });
    tas.forEach(function(t){
      var k=t.dataset.key;
      if(!Object.prototype.hasOwnProperty.call(obj,k))return;
      var v=obj[k];
      if(typeof v!=='string'){skipped++;return;}
      t.value=v;save(t);
      if(pics[k]&&pics[k].length){PICS[k]=pics[k].slice();np+=pics[k].length;renderPics(t);storePics(t);}
      autoGrow(t);setFilled(t);
      if(hasNote(t)){applied++;if(t.closest('#bn-unplaced'))unplaced++;}
    });
    updateCount();return{applied:applied,skipped:skipped,unplaced:unplaced,pics:np};
  }
  var MIME={png:'image/png',jpg:'image/jpeg',jpeg:'image/jpeg',gif:'image/gif',webp:'image/webp'};
  function pictureMime(name){var ext=(/\.([a-z0-9]+)$/i.exec(name)||[])[1]||'';
    return Object.prototype.hasOwnProperty.call(MIME,ext.toLowerCase())?MIME[ext.toLowerCase()]:null;}
  function bytesURL(name,bytes){return asDataURL(new Blob([bytes],{type:pictureMime(name)}));}
  function readAs(f,how){return new Promise(function(res,rej){var r=new FileReader();
    r.onload=function(){res(r.result);};r.onerror=function(){rej(r.error);};r[how](f);});}
  function baseName(p){return String(p).split(/[\\/]/).pop();}
  // An import is a notes .md, a .zip export, or a .md chosen together with the
  // picture files it names (an unzipped export). Pictures resolve by path in the
  // zip, else by file name among the files chosen.
  function gatherImport(files){
    var zips=files.filter(function(f){return /\.zip$/i.test(f.name);});
    var bin={};
    function isPic(f){return /^image\//.test(f.type||'')||/\.(png|jpe?g|gif|webp)$/i.test(f.name||'');}
    var loose=files.filter(isPic);
    var texts=files.filter(function(f){return !isPic(f)&&!/\.zip$/i.test(f.name||'');});
    var looseJobs=loose.map(function(f){return readAs(f,'readAsArrayBuffer').then(function(b){bin[f.name]=new Uint8Array(b);});});
    // Each archive keeps its own members: two exports of one document in the same
    // minute both hold `<base>-img/01.png`, and one shared map let the later
    // archive's picture replace the one the notes were exported with.
    var zipRes=[];
    var zipJobs=zips.map(function(z,zi){return readAs(z,'readAsArrayBuffer').then(unzip).then(function(es){
      zipRes[zi]=es;});});
    return Promise.all(looseJobs.concat(zipJobs)).then(function(){
      var all={};
      zipRes.forEach(function(es){
        var zbin={},zbad={};
        es.forEach(function(e){
          if(/\.(md|markdown|json)$/i.test(e[0]))return;
          if(e[2])zbad[e[0]]=1;else if(e[1])zbin[e[0]]=e[1];});
        es.forEach(function(e){
          if(!/\.(md|markdown|json)$/i.test(e[0]))return;
          if(e[2])texts.push({zipDamaged:true,name:e[0]});
          else if(e[1])texts.push({zipText:new TextDecoder().decode(e[1]),name:e[0],zbin:zbin,zbad:zbad});});
        Object.keys(zbin).forEach(function(n){all[n]=zbin[n];});
      });
      var t=texts[0];if(!t)return null;
      if(t.zipDamaged)return{damaged:t.name};
      // Notes from an archive resolve pictures in that archive (then the loose
      // files chosen with it); notes from a loose file, in whatever was chosen.
      var useBin=t.zipText!=null?Object.assign({},bin,t.zbin):Object.assign({},all,bin);
      return (t.zipText!=null?Promise.resolve(t.zipText):readAs(t,'readAsText')).then(function(txt){
        return{text:String(txt||''),bin:useBin,bad:t.zbad||{}};});
    });
  }
  function picturesFrom(txt,bin,bad){
    var mk=/^[ \t]*<!--[ \t]*SPEC-NOTES-PICTURES[ \t]*$/m.exec(txt),map=null,out={},missing=0,rejected=0,damaged=0,jobs=[];
    bad=bad||{};
    if(!mk)return Promise.resolve({pics:out,missing:0,rejected:0,damaged:0});
    var after=txt.slice(mk.index+mk[0].length),end=after.indexOf('-->');
    try{map=JSON.parse(after.slice(0,end<0?undefined:end));}catch(e){map=null;}
    if(!map||typeof map!=='object')return Promise.resolve({pics:out,missing:0,rejected:0,damaged:0});
    var byBase={},badBase={};Object.keys(bin).forEach(function(n){byBase[baseName(n)]=n;});
    Object.keys(bad).forEach(function(n){badBase[baseName(n)]=1;});
    Object.keys(map).forEach(function(k){
      if(!Array.isArray(map[k]))return;
      out[k]=[];
      map[k].forEach(function(p,i){
        var n=bin[p]?p:(bad[p]?null:byBase[baseName(p)]);
        // A member that failed its length or CRC check is not in `bin`: it is
        // reported as damaged, never imported and never counted as restored.
        if(!n){if(bad[p]||badBase[baseName(p)])damaged++;else missing++;return;}
        // Raster pictures only: anything else named in the file is not attached.
        if(!pictureMime(n)){rejected++;return;}
        jobs.push(bytesURL(n,bin[n]).then(function(u){out[k][i]=u;}));
      });
    });
    return Promise.all(jobs).then(function(){
      Object.keys(out).forEach(function(k){out[k]=out[k].filter(Boolean);});
      return{pics:out,missing:missing,rejected:rejected,damaged:damaged};});
  }
  document.getElementById('file-import').addEventListener('change',function(e){
    var files=Array.prototype.slice.call(e.target.files||[]);e.target.value='';
    if(!files.length)return;
    gatherImport(files).then(function(got){
      if(!got){toast('Choose the notes file (.md or .zip) to import');return;}
      if(got.damaged){toast('The notes in that .zip are damaged — export them again');return;}
      var txt=got.text;var obj=null;
      // Last LINE-ANCHORED marker. A plain lastIndexOf lands inside the JSON
      // string of a note that mentions the marker, and the import then reads as
      // a corrupt file — the same defect the Python seeder had (#239).
      var mk=/^[ \t]*<!--[ \t]*SPEC-NOTES-DATA/gm,mm=null,mx;
      while((mx=mk.exec(txt))!==null){mm=mx;}
      try{
        if(mm){var after=txt.slice(mm.index+mm[0].length);var jstart=after.indexOf('{');var jend=after.lastIndexOf('}');
                  if(jstart>=0&&jend>jstart){obj=JSON.parse(after.slice(jstart,jend+1));}}
        else{obj=JSON.parse(txt);}
      }catch(err){obj=null;}
      if(!obj){toast('Could not read notes from that file');return;}
      var dm=/^<!-- SPEC-NOTES-DOC (\S+) -->/m.exec(txt);
      if(dm&&dm[1]!=='__EXPORT_STEM__'&&
         !confirm('That file holds notes for '+dm[1]+', not for this page (__EXPORT_STEM__). Import anyway?'))return;
      return Promise.all([picturesFrom(txt,got.bin,got.bad),picsReady]).then(function(all){var pf=all[0];
        var r=applyData(obj,pf.pics);
        var msg='Imported '+r.applied+' note'+(r.applied===1?'':'s')+
          (r.pics?', '+r.pics+' picture'+(r.pics===1?'':'s'):'')+
          (r.skipped?' ('+r.skipped+' skipped — not text)':'')+
          (pf.missing?' — '+pf.missing+' picture'+(pf.missing===1?'':'s')+' not found: choose the .zip, or the pictures with the .md':'')+
          (pf.damaged?' — '+pf.damaged+' picture'+(pf.damaged===1?'':'s')+' damaged in the .zip, not imported':'')+
          (pf.rejected?' — '+pf.rejected+' file'+(pf.rejected===1?'':'s')+' skipped: not a PNG, JPEG, GIF or WebP picture':'')+
          (r.unplaced?' — '+r.unplaced+' under “Unplaced notes”: their section is gone':'');
        setState(msg,(pf.missing||pf.rejected||r.skipped)?'warn':'ok');toast(msg);
      });
    }).catch(function(){toast('Could not read notes from that file');});
  });
  document.getElementById('btn-import').addEventListener('click',function(){document.getElementById('file-import').click();});
})();

// ---- Pictures and SVG diagrams zoom in place, never over the page. Tap or click one: it
// widens to the window (a wide screen shows more of it), grows, and pushes the text below it down, so scrolling on reaches the note field
// at its normal size. Pinch, Ctrl+wheel or a trackpad pinch on the picture zooms the
// picture only; one finger (or a mouse drag) pans it. Tap again: back to fit.
(function(){
  var FIRST=2.5,MAX=12;
  Array.prototype.forEach.call(document.querySelectorAll('.sec-body img,.sec-body svg'),function(img){
    if(img.parentNode.closest('svg,button'))return;
    var wrap=document.createElement('div');wrap.className='zwrap';
    var bar=document.createElement('div');bar.className='zbar';
    bar.innerHTML='<button type="button" data-z="out" aria-label="Zoom out">−</button>'+
      '<span class="zpct"></span><button type="button" data-z="in" aria-label="Zoom in">+</button>'+
      '<button type="button" data-z="fit">Fit</button>'+
      '<span class="zhint">tap the picture to zoom out · pinch or Ctrl+wheel zooms it</span>';
    var box=document.createElement('div');box.className='zbox';
    img.parentNode.insertBefore(wrap,img);wrap.appendChild(bar);wrap.appendChild(box);box.appendChild(img);
    img.tabIndex=0;img.title='Tap to zoom';
    var s=1;
    // s is relative to the column; zoomed, the frame spans the window less a 16px gutter.
    function col(){return wrap.parentNode.clientWidth;}
    function span(){var W=document.documentElement.clientWidth-32;
      wrap.style.width=W+'px';wrap.style.marginLeft=(16-wrap.parentNode.getBoundingClientRect().left)+'px';}
    // Scale to ns, keeping the point under (cx,cy) where it was on screen.
    function set(ns,cx,cy){
      ns=Math.max(1,Math.min(MAX,ns));
      var r=img.getBoundingClientRect(),fx=(cx-r.left)/r.width,fy=(cy-r.top)/r.height;
      s=ns;wrap.classList.toggle('on',s>1);
      if(s>1)span();else{wrap.style.width='';wrap.style.marginLeft='';}
      img.style.width=s>1?(col()*s)+'px':'';
      var r2=img.getBoundingClientRect();
      box.scrollLeft+=r2.left+fx*r2.width-cx;
      window.scrollBy(0,r2.top+fy*r2.height-cy);
      bar.querySelector('.zpct').textContent=Math.round(s*100)+'%';
    }
    function mid(){var r=box.getBoundingClientRect();
      return[r.left+r.width/2,(Math.max(r.top,0)+Math.min(r.bottom,innerHeight))/2];}
    // First tap: the window's full width on a wide screen; FIRST on a phone, where the column already is the window.
    function toggle(cx,cy){var r=(document.documentElement.clientWidth-32)/col();set(s>1?1:(r>1.5?r:FIRST),cx,cy);}
    var drag=null,moved=false;
    img.addEventListener('click',function(e){if(moved){moved=false;return;}toggle(e.clientX,e.clientY);});
    img.addEventListener('keydown',function(e){if(e.key==='Enter'||e.key===' '){e.preventDefault();var m=mid();toggle(m[0],m[1]);}});
    bar.addEventListener('click',function(e){var z=e.target.dataset&&e.target.dataset.z;if(!z)return;var m=mid();
      set(z==='in'?s*1.5:z==='out'?s/1.5:1,m[0],m[1]);});
    box.addEventListener('wheel',function(e){if(!e.ctrlKey)return;e.preventDefault();
      set(s*Math.exp(-Math.max(-50,Math.min(50,e.deltaY))*0.01),e.clientX,e.clientY);},{passive:false});
    // Two fingers on the picture zoom the picture; the page's own pinch is off here.
    var pin=null;
    function dist(t){return Math.hypot(t[0].clientX-t[1].clientX,t[0].clientY-t[1].clientY);}
    box.addEventListener('touchstart',function(e){if(e.touches.length===2)pin={d:dist(e.touches),s:s};},{passive:true});
    box.addEventListener('touchmove',function(e){if(!pin||e.touches.length!==2)return;e.preventDefault();
      set(pin.s*dist(e.touches)/pin.d,(e.touches[0].clientX+e.touches[1].clientX)/2,(e.touches[0].clientY+e.touches[1].clientY)/2);},{passive:false});
    box.addEventListener('touchend',function(e){if(e.touches.length<2)pin=null;});
    // A mouse drag pans a zoomed picture: sideways in its frame, up and down the page.
    img.addEventListener('pointerdown',function(e){if(e.pointerType!=='mouse'||s===1)return;
      e.preventDefault();drag=[e.clientX,e.clientY];moved=false;});
    addEventListener('pointermove',function(e){if(!drag)return;var dx=e.clientX-drag[0],dy=e.clientY-drag[1];
      if(Math.abs(dx)+Math.abs(dy)>4)moved=true;box.scrollLeft-=dx;window.scrollBy(0,-dy);drag=[e.clientX,e.clientY];});
    addEventListener('pointerup',function(){drag=null;});
    addEventListener('resize',function(){if(s>1){wrap.style.marginLeft='';span();img.style.width=(col()*s)+'px';}});
  });
})();
"""

HTML_TEMPLATE = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light">
<meta name="arsenal-source-sha256" content="__SOURCE_SHA__">
<title>__TITLE__ — __DOC_LABEL__ (annotatable)</title>
<style>__CSS__</style>
</head>
<body>
<div class="topbar">
  <div class="wrap">
    <div class="brand">__TITLE__ — __DOC_LABEL__<small>annotatable reader · __GEN_DATE__</small></div>
    <span class="savestate ok" id="savestate">✓ Auto-saving</span>
    <button class="btn" id="btn-import">Import</button>
    <button class="btn primary" id="btn-export">Save / Export</button>
  </div>
</div>
<div class="statusbar"><div class="wrap"><span class="count" id="count">0 / __TOTAL__ notes</span><span class="hint"> · notes save automatically; <strong>Save / Export</strong> keeps a file you can send back</span></div></div>
<div id="warnbar"><div class="wrap"><strong>Heads up —</strong> this browser isn't storing your notes automatically (private/incognito mode or restricted file view). Tap <strong>Save / Export</strong> regularly.</div></div>

<div class="wrap">
  <div class="hero">
    <h1>__TITLE__ — __DOC_LABEL__</h1>
    <p>Read at your own pace and leave a note on any point you want to discuss.</p>
  </div>
  <details class="help">
    <summary>How to annotate (tap)</summary>
    <ul>
      <li>Tap the note field under any section and type. Each note is tagged so your feedback maps to an exact point.</li>
      <li>Tap <strong>✎</strong> at the right of any paragraph, list item or table to note on that exact spot — the box opens right below it, with the text still in view.</li>
      <li><strong>Notes save automatically</strong> in this browser as you type.</li>
      <li><strong>Save / Export</strong> downloads a Markdown file of your notes — the copy to send back. Tap whenever you pause, especially on a phone.</li>
      <li>To add a picture to a note, paste it into the field (Ctrl+V or ⌘V) or drop a picture file on it. It shows under the field: tap it to enlarge, × to remove. With pictures, <strong>Save / Export</strong> downloads a .zip.</li>
      <li><strong>Import</strong> reloads notes from a file you exported earlier (after clearing the browser, switching devices, or opening a newer copy of this document) — the .md, or the .zip when it has pictures.</li>
    </ul>
  </details>
  __TOC__
  __BODY__
</div>

<input type="file" id="file-import" class="hidden-input" accept=".md,.markdown,.json,.zip,text/markdown,application/json,application/zip,image/*" multiple>

<div class="modal" id="modal">
  <div class="modal-card" role="dialog" aria-modal="true" aria-labelledby="modal-title">
    <h3 id="modal-title">Your notes</h3>
    <p id="modal-p">Downloaded as a Markdown file. You can also copy the text below and paste it back.</p>
    <textarea id="modal-ta" readonly></textarea>
    <div class="modal-actions">
      <button class="btn primary" id="modal-copy">Copy</button>
      <button class="btn" id="modal-dl">Download again</button>
      <button class="btn" id="modal-close">Close</button>
    </div>
  </div>
</div>
<div class="toast" id="toast"></div>
<script>var SPEC_SEED_NOTES=__SEED_NOTES__;var SPEC_SEED_PICTURES=__SEED_PICTURES__;</script>
<script>__JS__</script>
</body>
</html>
"""


# ---------------------------------------------------------------- Entry point


def main() -> int:
    try:
        return _main()
    except DrawspecError as exc:
        # Before anything is written: a reader missing its diagram, or showing a
        # broken one, is not a reader to hand over.
        print(f"✗ {exc}", file=sys.stderr)
        return 1


def _main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--input", metavar="FILE", help="single spec or plan Markdown file")
    parser.add_argument(
        "--input-dir", metavar="DIR", help="directory containing workspace subdirs with spec.md"
    )
    parser.add_argument(
        "--notes",
        metavar="FILE",
        help="returned export to seed notes from (default: <output-dir>/notes.json)",
    )
    parser.add_argument(
        "--output-dir", metavar="DIR", help="where to write the reader and annotated Markdown"
    )
    parser.add_argument(
        "--output",
        metavar="FILE",
        help="explicit HTML reader path, overriding the generated name; the annotated "
        "Markdown is written beside it as <stem>-annotated.md",
    )
    parser.add_argument(
        "--bake",
        action="store_true",
        help="with --notes: write only <name>-reviewed.html, the notes shown read-only "
        "in place — the reviewed copy committed beside the export",
    )
    parser.add_argument(
        "--no-markdown",
        action="store_true",
        help="skip the GitHub-readable copy (<name>-reader.md / -reviewed.md + <name>-img/)",
    )
    parser.add_argument(
        "--picture-width",
        type=int,
        default=PICTURE_WIDTH,
        metavar="PX",
        help=f"widest picture in the Markdown copy (default {PICTURE_WIDTH}; needs Pillow)",
    )
    parser.add_argument(
        "--picture-quality",
        type=int,
        default=PICTURE_QUALITY,
        metavar="Q",
        help=f"JPEG quality of those pictures (default {PICTURE_QUALITY})",
    )
    parser.add_argument(
        "--name", metavar="TEXT", help="project name for the reader title (default: git repo name)"
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="print the written paths as one JSON object on stdout "
        '({"html", "annotated", "markdown"}), so a wrapper need not guess the generated names',
    )
    args = parser.parse_args()
    if args.bake and not args.notes:
        print("✗ --bake needs --notes <the returned export>", file=sys.stderr)
        return 2

    cwd = Path.cwd()
    single_label, doc_slug = DEFAULT_DOC_KIND[1], DEFAULT_DOC_KIND[2]
    out_base = ""
    ns_key = ""

    if args.input:
        spec_path = Path(args.input)
        if not spec_path.is_file():
            print(f"✗ {spec_path} not found", file=sys.stderr)
            return 2
        parts = collect_parts_single(spec_path)
        _, single_label, doc_slug = doc_kind(spec_path.stem)
        # A document that is not the canonical spec or plan names its own output:
        # two design files in one `docs/**/specs/` folder would otherwise share
        # one `spec-reader.html`, and each regeneration would stale the other.
        if spec_path.stem.lower() not in CANONICAL_STEMS:
            out_base = spec_path.stem
        # Workspace specs are all `spec.md`: without the workspace in the key,
        # one workspace's notes came up in another's reader.
        ws_name = spec_path.resolve().parent.name
        ns_key = out_base or (
            f"{slug(ws_name)}-{doc_slug}" if ws_name not in ("status", cwd.resolve().name) else ""
        )
        default_out = spec_path.parent
    elif args.input_dir:
        ws_dir = Path(args.input_dir)
        if not ws_dir.is_dir():
            print(f"✗ {ws_dir} is not a directory", file=sys.stderr)
            return 2
        parts = collect_parts_workspace(ws_dir)
        if not parts:
            print(f"✗ no workspace spec.md files found under {ws_dir}", file=sys.stderr)
            return 1
        default_out = cwd / "docs" / "spec-reader"
    else:
        mode, parts = auto_discover(cwd)
        default_out = (cwd / "docs" / "spec-reader") if mode == "workspace" else (cwd / "status")

    if args.output:
        html_file = Path(args.output)
        out_dir = html_file.parent
    else:
        out_dir = Path(args.output_dir) if args.output_dir else default_out
    out_dir.mkdir(parents=True, exist_ok=True)

    title = args.name or infer_title(cwd)
    now = generation_time()
    gen_date = now.date().isoformat()
    gen_stamp = now.strftime("%Y-%m-%d-%H%M")

    # `<repo>-<doc>-v<N>-<YYYY-MM-DD-HHMM>-reader.html`: a reader that says what it is from a
    # Downloads folder or a chat attachment, and an export named the same way.
    # The doc is the kind for the canonical spec/plan and the stem otherwise, so
    # two design docs sharing a folder still get separate readers.
    repo = repo_name(cwd)
    doc = out_base or doc_slug
    version = doc_version(parts)
    stem = output_stem(repo, doc, version, gen_stamp)
    export_stem = stem[: -len(gen_stamp) - 1]
    if args.output:
        base = html_file.name.removesuffix(".html").removesuffix("-reader")
        md_file = out_dir / f"{base}-annotated.md"
    else:
        # Settled here, before the overwrite check below: a baked run writes
        # `-reviewed.html`, so its GitHub copy is `-reviewed.md`, not `-reader.md`.
        html_file = out_dir / f"{stem}-{'reviewed' if args.bake else 'reader'}.html"
        md_file = out_dir / f"{stem}-annotated.md"

    notes_path = Path(args.notes) if args.notes else out_dir / "notes.json"
    # The GitHub copy is `<html stem>.md`. Resolve it before any write: it must
    # not be the input document or the notes file (`--input x.md --output x.html`).
    if not args.no_markdown:
        copy_path = html_file.with_suffix(".md").resolve()
        taken = {notes_path.resolve()}
        # Every source the run read, whichever mode found it.
        if args.input:
            taken.add(Path(args.input).resolve())
        elif args.input_dir:
            taken.update(p.resolve() for p in Path(args.input_dir).glob("*/spec.md"))
        else:
            taken.add((cwd / "status" / "specification.md").resolve())
            for root in ("arsenal", "claude-arsenal"):
                taken.update(p.resolve() for p in (cwd / root / "project").glob("*/spec.md"))
        if copy_path in taken:
            print(
                f"✗ the GitHub copy {copy_path} is also an input or the notes file — "
                "refusing to overwrite it. Name the output differently or pass --no-markdown.",
                file=sys.stderr,
            )
            return 2
    seed_notes: dict = {}
    seed_pictures: dict[str, list[str]] = {}

    if notes_path.exists():
        try:
            loaded = read_notes(notes_path)
        except (ValueError, OSError) as exc:
            print(f"⚠  could not read {notes_path}: {exc}", file=sys.stderr)
            # Continuing unseeded is right for a stray notes.json — the reader
            # is still worth writing. It is not right when the unreadable file
            # is one this run is about to write: the notes are then replaced by
            # a fresh empty reader, and the warning scrolls past above the ✓
            # that says it worked.
            if notes_path.resolve() in {html_file.resolve(), md_file.resolve()}:
                print(
                    f"✗ {notes_path} is also this run's output — refusing to overwrite "
                    "notes that could not be read. Fix the file, or point --notes at "
                    "the export the page produced.",
                    file=sys.stderr,
                )
                return 2
        else:
            seed_notes = loaded
            seed_pictures, missing = read_note_pictures(notes_path)
            for rel in missing:
                print(
                    f"⚠  picture {rel} named by {notes_path} was not found or could not be read",
                    file=sys.stderr,
                )
            # An export names the page that wrote it. Another document's notes would
            # land under whatever headings share their ids; a revision apart is the
            # normal re-seed, so only the repo and document are compared.
            m = DOC_LINE_RE.search(notes_text(notes_path))
            if m and VERSION_RE.sub("", m.group(1)) != VERSION_RE.sub("", export_stem):
                print(
                    f"✗ {notes_path} holds notes for {m.group(1)}, not {export_stem}",
                    file=sys.stderr,
                )
                return 2
            n_pics = sum(len(v) for v in seed_pictures.values())
            print(
                f"ℹ  seeding from {notes_path} ({len(seed_notes)} notes"
                + (f", {n_pics} picture(s)" if n_pics else "")
                + ")",
                file=sys.stderr,
            )
    elif args.notes:
        print(f"✗ {notes_path} does not exist", file=sys.stderr)
        return 2

    if args.bake:
        for key, text in seed_notes.items():
            for hit in sorted(set(PERSONAL_RE.findall(text))):
                print(f"⚠  note {key} holds {hit!r}: redact it before committing", file=sys.stderr)
        html_file.write_text(
            build_html(
                parts,
                title,
                gen_date,
                seed_notes,
                single_label,
                doc_slug,
                ns_key=ns_key or out_base or None,
                export_stem=export_stem,
                baked=True,
                seed_pictures=seed_pictures,
            ),
            encoding="utf-8",
        )
        print(
            f"✓ reviewed copy, {sum(1 for v in seed_notes.values() if v.strip())} note(s)",
            file=sys.stderr,
        )
        print(f"  {html_file}", file=sys.stderr)
        if not args.no_markdown:
            pics = seed_pictures
            write_copy(
                parts, title, gen_date, seed_notes, single_label, html_file, args, True, pics
            )
        _print_paths(args, html_file, None)
        return 0

    html_out = build_html(
        parts,
        title,
        gen_date,
        seed_notes,
        single_label,
        doc_slug,
        ns_key=ns_key or out_base or None,
        export_stem=export_stem,
        seed_pictures=seed_pictures,
    )
    md_out = build_markdown(parts, title, gen_date, seed_notes, single_label)

    html_file.write_text(html_out, encoding="utf-8")
    md_file.write_text(md_out, encoding="utf-8")
    if not args.output:
        keep = {html_file, md_file, notes_path, html_file.with_suffix(".md")}
        remove_superseded(superseded(out_dir, f"{slug(repo)}-{slug(doc)}", doc, keep))

    n_parts = len(parts)
    n_secs = sum(len(p["items"]) for _, p in parts)
    n_notes = sum(
        has_note_field(it, seed_notes, seed_pictures) for _, p in parts for it in p["items"]
    )
    print(f"✓ {n_parts} part(s), {n_secs} section(s), {n_notes} note field(s)", file=sys.stderr)
    print(f"  {html_file}", file=sys.stderr)
    print(f"  {md_file}", file=sys.stderr)
    if not args.no_markdown:
        write_copy(
            parts, title, gen_date, seed_notes, single_label, html_file, args, False, seed_pictures
        )
    _print_paths(args, html_file, md_file)
    return 0


def _print_paths(args: argparse.Namespace, html_file: Path, md_file: Path | None) -> None:
    """With --json: the written paths on stdout, the one stable part of the output."""
    if args.json:
        copy = None if args.no_markdown else html_file.with_suffix(".md")
        paths = {"html": html_file, "annotated": md_file, "markdown": copy}
        print(json.dumps({k: str(v) if v else None for k, v in paths.items()}))


def write_copy(
    parts: list[tuple[str, dict]],
    title: str,
    gen_date: str,
    notes: dict,
    single_label: str,
    html_file: Path,
    args: argparse.Namespace,
    reviewed: bool,
    note_pictures: dict[str, list[str]] | None = None,
) -> None:
    """`<html stem>.md` + `<stem>-img/` beside the HTML: the copy a link should point at."""
    md_file = html_file.with_suffix(".md")
    stem = re.sub(r"-(?:reader|reviewed)$", "", html_file.stem)
    # The reviewed copy has its own directory: both copies number their files from
    # 01, so a shared one let the later run overwrite pictures the other links.
    img_dir = html_file.parent / (f"{stem}-reviewed-img" if reviewed else f"{stem}-img")
    pics = Pictures(img_dir, args.picture_width, args.picture_quality)
    text, placed = build_github_markdown(
        parts, title, gen_date, notes, single_label, html_file.name, pics, reviewed, note_pictures
    )
    md_file.write_text(text, encoding="utf-8")
    pics.prune()
    where = f" in {pics.dir.name}/" if pics.count else ""
    print(f"✓ GitHub copy, {placed} note(s), {pics.count} picture(s){where}", file=sys.stderr)
    print(f"  {md_file}", file=sys.stderr)


if __name__ == "__main__":
    # Windows consoles default to a legacy codepage (cp1252 and friends);
    # a non-ASCII line must degrade to "?", never take the process down.
    for _stream in (sys.stdout, sys.stderr):
        if hasattr(_stream, "reconfigure"):
            _stream.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main())
