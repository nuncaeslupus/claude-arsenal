"""Tests for the shared page core (page-core.css / page-core.js / page_core.py).

The spec reader is the first page to adopt it: its stylesheet must be the core
and nothing more than a short page-specific block, its comment control a speech
bubble, and its note fields the UI font even on a picture-heavy document.
"""

import importlib.util
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "skills/init/assets/scripts"
READER = SCRIPTS / "create_reader.py"
_spec = importlib.util.spec_from_file_location("page_core", SCRIPTS / "page_core.py")
assert _spec and _spec.loader
pc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pc)

# A red dot, so the picture-heavy document needs no binary fixture.
PNG = (
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8"
    "z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
)
DOC = """# Widget Overhaul — Specification

**Revision**: 1

## 1. Problem

The widget is bad. ![screen](shot.png)

![screen two](shot.png)

| a | b |
|---|---|
| 1 | 2 |

## 2. Options

- One option.
- Another option.
"""


def _python() -> list[str]:
    try:
        import markdown  # noqa: F401

        return [sys.executable]
    except ImportError:
        if shutil.which("uv"):
            return ["uv", "run", "--quiet", "--with", "markdown", "python3"]
    pytest.skip("no python3 with markdown, and no uv to supply it")


@pytest.fixture(scope="module")
def page(tmp_path_factory: pytest.TempPathFactory) -> Path:
    repo = tmp_path_factory.mktemp("yourproject")
    (repo / "status").mkdir()
    (repo / "status/specification.md").write_text(DOC, encoding="utf-8")
    import base64

    (repo / "status/shot.png").write_bytes(base64.b64decode(PNG))
    cmd = [*_python(), str(READER), "--input", "status/specification.md", "--output-dir", "out"]
    subprocess.run([*cmd, "--name", "Widget Overhaul"], cwd=repo, check=True, capture_output=True)
    (html,) = (repo / "out").glob("*-reader.html")
    return html


def test_reader_uses_page_core_only(page: Path) -> None:
    html = page.read_text(encoding="utf-8")
    (style,) = re.findall(r"<style>(.*?)</style>", html, re.S)
    core = pc.css()
    assert style.startswith(core), "the reader's stylesheet does not start with page-core.css"
    extra = style[len(core) :].strip("\n")
    assert (extra.count("\n") + 1 if extra else 0) <= pc.EXTRA_CSS_MAX_LINES
    # And the generator itself carries no stylesheet of its own.
    assert "CSS = r" not in READER.read_text(encoding="utf-8")


def test_extra_css_over_limit_refused() -> None:
    with pytest.raises(ValueError, match="limit is 30"):
        pc.css("\n".join(f".x{i}{{}}" for i in range(31)))


def test_js_refuses_unfilled_slot() -> None:
    with pytest.raises(ValueError, match="__BUILT__"):
        pc.js({s: "x" for s in pc.JS_SLOTS if s != "__BUILT__"})


def test_comment_icon_is_bubble(page: Path) -> None:
    html = page.read_text(encoding="utf-8")
    assert "✎" not in html, "a built page still carries the pencil glyph"
    assert pc.BUBBLE_SVG in html
    assert "'Comment on this'" in html


BROWSER_JS = r"""
const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();
 const p=await (await b.newContext({acceptDownloads:true})).newPage();
 const errs=[];p.on('pageerror',e=>errs.push(e.message));
 await p.goto('file://'+process.argv[2]);
 await p.locator('.bn-host').first().hover();
 await p.locator('.bn-btn').first().click();await p.keyboard.type('block note');
 await p.locator('.note-ta').last().click();
 const font=sel=>p.$eval(sel,e=>getComputedStyle(e).fontFamily);
 const out={errs,label:await p.locator('.bn-btn').first().getAttribute('aria-label'),
   button:await font('#btn-export'),block:await font('.bnote .note-ta'),
   section:await font('article.sec > .note .note-ta')};
 await p.keyboard.type('section note');await p.locator('h1').click();
 const [dl]=await Promise.all([p.waitForEvent('download'),p.click('#btn-export')]);
 out.export=require('fs').readFileSync(await dl.path(),'utf8');
 console.log(JSON.stringify(out));await b.close();})();
"""


@pytest.fixture(scope="module")
def browser(page: Path, tmp_path_factory: pytest.TempPathFactory) -> dict:
    node = shutil.which("node")
    if not node or subprocess.run([node, "-e", "require('playwright')"]).returncode:
        pytest.skip("node with playwright not available")
    script = tmp_path_factory.mktemp("js") / "fonts.js"
    script.write_text(BROWSER_JS, encoding="utf-8")
    res = subprocess.run(
        [node, str(script), str(page)], capture_output=True, text=True, timeout=120
    )
    assert res.returncode == 0, res.stderr
    return json.loads(res.stdout)


def test_note_font_matches_ui_font(browser: dict) -> None:
    assert browser["errs"] == []
    assert browser["block"] == browser["button"], "a block note in the serif body took the serif"
    assert browser["section"] == browser["button"]
    assert browser["label"] == "Comment on this"


def test_reader_export_parses_as_review_notes(browser: dict) -> None:
    _rn = importlib.util.spec_from_file_location("review_notes", SCRIPTS / "review_notes.py")
    assert _rn and _rn.loader
    rn = importlib.util.module_from_spec(_rn)
    _rn.loader.exec_module(rn)
    obj = rn.parse_block(browser["export"])
    items = obj["items"]
    assert all(it["verdict"] is None for it in items.values())
    notes = [it["note"] for it in items.values()] + [
        b["note"] for it in items.values() for b in it["blocks"]
    ]
    assert "block note" in notes and "section note" in notes
    # The reader's own data block is still there, so older importers keep working.
    assert "<!-- SPEC-NOTES-DATA" in browser["export"]


def test_digest_style_is_page_core() -> None:
    _dg = importlib.util.spec_from_file_location("digest", SCRIPTS / "digest.py")
    assert _dg and _dg.loader
    dg = importlib.util.module_from_spec(_dg)
    _dg.loader.exec_module(dg)
    page = dg.render_html([], "2026-11-29 15:00", "yourproject")
    (style,) = re.findall(r"<style>(.*?)</style>", page, re.S)
    assert style.startswith(pc.css()), "the digest lost the shared stylesheet"


def test_core_js_import_and_zoom_guards() -> None:
    js = (SCRIPTS / "page-core.js").read_text(encoding="utf-8")
    assert "new Event('change',{bubbles:true})" in js, "a restored pair must reach .cmp"
    assert "closest('svg,button,.note')" in js, "zoom must not wrap a note's own icon"
    assert "if(v.trim()===''&&!(pics[k]&&pics[k].length))return;" in js


def test_core_js_never_overwrites_unread_pictures_or_clears_stale_copy() -> None:
    js = (SCRIPTS / "page-core.js").read_text(encoding="utf-8")
    assert "picLost=true" in js and "if(picLost)throw" in js
    assert "if(buildExport(base).text!==r.text)return;dirty=false" in js
