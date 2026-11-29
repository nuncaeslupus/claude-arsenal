"""The review digest page exports the shared review-notes v1 block.

Approve / deny / question map to fine / fix / a note with no verdict; the
digest's own ARSENAL-DECISIONS block stays for apply_decisions.py.
"""

import importlib.util
import json
import re
import shutil
import subprocess
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "skills/init/assets/scripts"


def _load(name: str):  # type: ignore[no-untyped-def]
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


dg = _load("digest")
rn = _load("review_notes")
pc = _load("page_core")

RECS = [
    {"pr": 41, "title": "A", "head": "aaa111", "mark": "green", "summary": "s"},
    {"pr": 42, "title": "B", "head": "bbb222", "mark": "amber", "summary": "s"},
    {"pr": 43, "title": "C", "head": "ccc333", "mark": "red", "summary": "s"},
    {"pr": 44, "title": "D", "head": "ddd444", "mark": "red", "summary": "s"},
]

BROWSER_JS = r"""
const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await (await b.newContext()).newPage();
 const errs=[];p.on('pageerror',e=>errs.push(e.message));
 await p.goto('file://'+process.argv[2]);
 await p.check('input[name=d41][value=approve]');
 await p.check('input[name=d42][value=deny]');
 await p.fill('article[data-pr="42"] textarea','door too small --> fix');
 await p.check('input[name=d43][value=question]');
 await p.fill('article[data-pr="43"] textarea','why now?');
 await p.click('#dg-export');
 console.log(JSON.stringify({errs,out:await p.inputValue('#dg-out')}));await b.close();})();
"""


def test_digest_style_is_core_plus_cards() -> None:
    page = dg.render_html(RECS, "2026-11-29 15:00", "yourproject")
    (style,) = re.findall(r"<style>(.*?)</style>", page, re.S)
    assert style == pc.css(dg.CARD_CSS)


def test_digest_export_parses_as_review_notes(tmp_path: Path) -> None:
    node = shutil.which("node")
    if not node or subprocess.run([node, "-e", "require('playwright')"]).returncode:
        pytest.skip("node with playwright not available")
    page = tmp_path / "digest.html"
    page.write_text(dg.render_html(RECS, "2026-11-29 15:00", "yourproject"), encoding="utf-8")
    script = tmp_path / "run.js"
    script.write_text(BROWSER_JS, encoding="utf-8")
    res = subprocess.run(
        [node, str(script), str(page)], capture_output=True, text=True, timeout=120
    )
    assert res.returncode == 0, res.stderr
    got = json.loads(res.stdout)
    assert got["errs"] == []
    obj = rn.parse_block(got["out"])
    assert obj["page"] == "yourproject-digest"
    items = obj["items"]
    assert set(items) == {"41", "42", "43"}, "an undecided card must not export"
    assert items["41"]["verdict"] == "fine"
    assert items["42"] == {
        "verdict": "fix",
        "note": "door too small --> fix",
        "blocks": [],
        "head": "bbb222",
    }
    assert items["43"]["verdict"] is None and items["43"]["note"] == "why now?"
    assert "<!-- ARSENAL-DECISIONS" in got["out"], "apply_decisions.py still needs its block"
