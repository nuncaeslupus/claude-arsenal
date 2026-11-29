"""Tests for proofsheet.py — light review pages built from an item manifest."""

import base64
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "skills/init/assets/scripts"
SCRIPT = SCRIPTS / "proofsheet.py"


def _load(name: str):  # type: ignore[no-untyped-def]
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


ps = _load("proofsheet")
rn = _load("review_notes")

PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
)
DIFF = "--- a/cli.py\n+++ b/cli.py\n@@ -1,2 +1,2 @@\n-old = 1\n+new = 2\n same\n"


def _markdown_ok() -> None:
    try:
        import markdown  # noqa: F401
    except ImportError:
        pytest.skip("no markdown package (the reader's one dependency)")


def _browser(script: str, page: Path, tmp: Path) -> dict:
    node = shutil.which("node")
    if not node or subprocess.run([node, "-e", "require('playwright')"]).returncode:
        pytest.skip("node with playwright not available")
    js = tmp / "run.js"
    js.write_text(
        "const {chromium}=require('playwright');(async()=>{const b=await chromium.launch();"
        "const p=await (await b.newContext({acceptDownloads:true})).newPage();"
        "const errs=[],net=[];p.on('pageerror',e=>errs.push(e.message));"
        "p.on('request',r=>{if(!r.url().startsWith('file:')&&!r.url().startsWith('data:'))"
        "net.push(r.url());});await p.goto('file://'+process.argv[2]);const out={errs,net};"
        + script
        + "console.log(JSON.stringify(out));await b.close();})();",
        encoding="utf-8",
    )
    res = subprocess.run([node, str(js), str(page)], capture_output=True, text=True, timeout=120)
    assert res.returncode == 0, res.stderr
    return json.loads(res.stdout)


def _manifest(tmp: Path, items: list[dict], title: str = "Tavern round 2") -> Path:
    m = tmp / "manifest.json"
    m.write_text(json.dumps({"title": title, "items": items}), encoding="utf-8")
    return m


def test_build_all_kinds_offline(tmp_path: Path) -> None:
    _markdown_ok()
    for name in ("a.png", "b.png"):
        (tmp_path / name).write_bytes(PNG)
    (tmp_path / "j.wav").write_bytes(b"RIFF\x24\x00\x00\x00WAVEfmt ")
    (tmp_path / "c.mp4").write_bytes(b"\x00\x00\x00\x18ftypmp42")
    (tmp_path / "change.diff").write_text(DIFF, encoding="utf-8")
    items = [
        {"id": "intro", "label": "Intro", "kind": "text",
         "versions": [{"text": "First paragraph.\n\nSecond paragraph."}]},
        {"id": "tavern", "label": "Tavern", "kind": "image", "context": "Door **bigger**?",
         "versions": [{"label": "v1", "src": "a.png"}, {"label": "v2", "src": "b.png"}]},
        {"id": "jingle", "kind": "audio", "versions": [{"src": "j.wav"}]},
        {"id": "clip", "kind": "video", "versions": [{"src": "c.mp4"}]},
        {"id": "api", "kind": "diff", "versions": [{"src": "change.diff"}]},
    ]  # fmt: skip
    out, linked = ps.build(_manifest(tmp_path, items), tmp_path / "out/page.html")
    assert not linked
    page = out.read_text(encoding="utf-8")
    assert not re.search(r"(src|href)=\"(https?:)?//", page), "a page must open with no network"
    assert "https://" not in page and "http://" not in page
    assert page.count('src="data:') == 4, "media is embedded as data URIs"
    got = _browser(
        "out.players=await p.$$eval('.ps-v img,.ps-v audio,.ps-v video',e=>e.map(x=>x.tagName));"
        "out.diff=await p.$$eval('.ps-diff .da,.ps-diff .dd',e=>e.length);"
        "out.verdicts=await p.$$eval('.verdict',e=>e.length);"
        "out.notes=await p.$$eval('.note-ta',e=>e.length);"
        "out.bubbles=await p.$$eval('#intro .bn-btn',e=>e.length);",
        out,
        tmp_path,
    )
    assert got["errs"] == [] and got["net"] == []
    assert sorted(got["players"]) == ["AUDIO", "IMG", "IMG", "VIDEO"]
    assert got["diff"] == 2
    assert got["verdicts"] == got["notes"] == 5
    assert got["bubbles"] == 2, "text items keep paragraph comments"


def test_compare_any_pair(tmp_path: Path) -> None:
    _markdown_ok()
    for name in ("1.png", "2.png", "3.png"):
        (tmp_path / name).write_bytes(PNG)
    vers = [{"label": f"v{n}", "src": f"{n}.png"} for n in (1, 2, 3)]
    out, _ = ps.build(_manifest(tmp_path, [{"id": "door", "kind": "image", "versions": vers}]))
    got = _browser(
        "const shown=()=>p.$$eval('.ps-v',e=>e.filter(x=>getComputedStyle(x).display!=='none')"
        ".map(x=>x.dataset.ver));out.initial=await shown();"
        "await p.selectOption('.cmp select >> nth=1','v1');"
        "await p.selectOption('.cmp select >> nth=0','v3');out.picked=await shown();"
        "await p.click('.ps-flip');out.flip1=await shown();"
        "await p.click('.ps-flip');out.flip2=await shown();"
        "await p.check('input[name=v-door][value=fix]');"
        "await p.fill('#n-door','door too small');await p.locator('h1').click();"
        "const [dl]=await Promise.all([p.waitForEvent('download'),p.click('#btn-export')]);"
        "out.export=require('fs').readFileSync(await dl.path(),'utf8');",
        out,
        tmp_path,
    )
    assert got["errs"] == []
    assert got["initial"] == ["v1", "v3"], "first and last side by side by default"
    assert got["picked"] == ["v1", "v3"] and got["flip1"] == ["v3"] and got["flip2"] == ["v1"]
    item = rn.parse_block(got["export"])["items"]["door"]
    assert item["verdict"] == "fix" and item["note"] == "door too small"
    assert item["compare"] == ["v1", "v3"], "the flip swapped the pair: left is v1 again"


def test_compare_pair_survives_reload(tmp_path: Path) -> None:
    _markdown_ok()
    for name in ("1.png", "2.png", "3.png"):
        (tmp_path / name).write_bytes(PNG)
    vers = [{"label": f"v{n}", "src": f"{n}.png"} for n in (1, 2, 3)]
    title = "It's a </script> title\nwith a newline"
    out, _ = ps.build(_manifest(tmp_path, [{"id": "d", "kind": "image", "versions": vers}], title))
    assert out.read_text(encoding="utf-8").count("</script>") == 3, "the title closed a script"
    got = _browser(
        "await p.selectOption('.cmp select >> nth=1','v1');"
        "await p.selectOption('.cmp select >> nth=0','v3');await p.reload();"
        "out.pair=await p.$$eval('.cmp select',e=>e.map(x=>x.value));",
        out,
        tmp_path,
    )
    assert got["errs"] == []
    assert got["pair"] == ["v3", "v1"], "a stored pair whose right side is v1 was overwritten"


def test_media_over_limit_links(tmp_path: Path) -> None:
    _markdown_ok()
    media = tmp_path / "media"
    media.mkdir()
    for n in (1, 2, 3):  # 3 x 7 MB = 21 MB, sparse so the test stays cheap
        with (media / f"take{n}.wav").open("wb") as f:
            f.truncate(7 * 1024 * 1024)
    vers = [{"label": f"t{n}", "src": f"media/take{n}.wav"} for n in (1, 2, 3)]
    out, linked = ps.build(
        _manifest(tmp_path, [{"id": "take", "kind": "audio", "versions": vers}]),
        tmp_path / "pages/review.html",
    )
    page = out.read_text(encoding="utf-8")
    assert linked
    assert "data:" not in page.split("<script>")[0]
    assert 'src="../media/take1.wav"' in page, "linked media is relative to the page"
    assert "Media is linked, not embedded (21.0 MB)" in page
    # Forcing embed wins over the limit; a small page embeds by default.
    (tmp_path / "s.png").write_bytes(PNG)
    small = _manifest(tmp_path, [{"id": "s", "kind": "image", "versions": [{"src": "s.png"}]}])
    assert ps.build(small)[1] is False
    assert ps.build(small, link=True)[1] is True


@pytest.mark.parametrize(
    ("items", "msg"),
    [
        ([], "non-empty `items`"),
        ([{"id": "1x", "kind": "text", "versions": [{"text": "a"}]}], "`id` must be"),
        ([{"id": "a", "kind": "pdf", "versions": [{"text": "a"}]}], "kind must be"),
        ([{"id": "a", "kind": "image", "versions": [{"src": "gone.png"}]}], "does not exist"),
        ([{"id": "a", "kind": "text", "versions": [{"text": "x"}]}] * 2, "appears twice"),
        ([{"id": "a", "kind": "image", "versions": [{"text": "x"}]}], "needs `src` (a string)"),
        ([{"id": "a", "kind": "text", "versions": [{"text": "x", "label": 1}]}], "must be text"),
        ([{"id": "a", "kind": "text", "label": 2, "versions": [{"text": "x"}]}], "must be text"),
    ],
)
def test_build_refuses_bad_manifest(tmp_path: Path, items: list, msg: str) -> None:
    res = subprocess.run(
        [sys.executable, str(SCRIPT), "build", str(_manifest(tmp_path, items))],
        capture_output=True,
        text=True,
    )
    assert res.returncode == 1 and msg in res.stderr


def _all_kinds(tmp: Path) -> Path:
    for name in ("a.png", "b.png"):
        (tmp / name).write_bytes(PNG)
    (tmp / "j.wav").write_bytes(b"RIFF\x24\x00\x00\x00WAVEfmt ")
    (tmp / "c.mp4").write_bytes(b"\x00\x00\x00\x18ftypmp42")
    (tmp / "change.diff").write_text(DIFF, encoding="utf-8")
    items = [
        {"id": "intro", "kind": "text", "versions": [{"text": "First paragraph.\n\nSecond."}]},
        {"id": "tavern", "kind": "image",
         "versions": [{"label": "v1", "src": "a.png"}, {"label": "v2", "src": "b.png"}]},
        {"id": "jingle", "kind": "audio", "versions": [{"src": "j.wav"}]},
        {"id": "clip", "kind": "video", "versions": [{"src": "c.mp4"}]},
        {"id": "api", "kind": "diff", "versions": [{"src": "change.diff"}]},
    ]  # fmt: skip
    return _manifest(tmp, items)


def test_import_roundtrip_every_kind(tmp_path: Path) -> None:
    _markdown_ok()
    out, _ = ps.build(_all_kinds(tmp_path), tmp_path / "page.html")
    got = _browser(
        "const ids=['intro','tavern','jingle','clip','api'],v=['fine','fix','not-a-bug'];"
        "for(let i=0;i<ids.length;i++){"
        "await p.check(`input[name=v-${ids[i]}][value=${v[i%3]}]`);"
        "await p.fill(`#n-${ids[i]}`,`note ${i} --> done`);}"
        "await p.locator('#intro .bn-host').first().hover();"
        "await p.locator('#intro .bn-btn').first().click();await p.keyboard.type('on this line');"
        "await p.locator('h1').click();"
        "const [dl]=await Promise.all([p.waitForEvent('download'),p.click('#btn-export')]);"
        "out.export=require('fs').readFileSync(await dl.path(),'utf8');",
        out,
        tmp_path,
    )
    assert got["errs"] == []
    export = tmp_path / "notes.md"
    export.write_text(got["export"], encoding="utf-8")
    res = subprocess.run(
        [sys.executable, str(SCRIPT), "import", str(export), "--json"],
        capture_output=True,
        text=True,
    )
    assert res.returncode == 0, res.stderr
    obj = json.loads(res.stdout)
    assert obj == rn.parse_block(got["export"]), "import must return what the page exported"
    items = obj["items"]
    assert [items[k]["verdict"] for k in ("intro", "tavern", "jingle", "clip", "api")] == [
        "fine", "fix", "not-a-bug", "fine", "fix"
    ]  # fmt: skip
    assert items["api"]["note"] == "note 4 --> done"
    assert items["tavern"]["compare"] == ["v1", "v2"]
    assert items["intro"]["blocks"][0]["note"] == "on this line"
    line = subprocess.run(
        [sys.executable, str(SCRIPT), "import", str(export)], capture_output=True, text=True
    )
    assert "5 item(s), 5 verdict(s)" in line.stdout


def _copy(tmp: Path, mb: float, policy: str) -> tuple[Path, bool]:
    with (tmp / "big.wav").open("wb") as f:
        f.truncate(int(mb * 1024 * 1024))
    m = _manifest(tmp, [{"id": "take", "kind": "audio", "versions": [{"src": "big.wav"}]}])
    page, _ = ps.build(m, tmp / "out/page.html")
    return ps.repo_copy(m, page, policy)


def test_repo_media_auto_caps_at_5mb(tmp_path: Path) -> None:
    _markdown_ok()
    md, kept = _copy(tmp_path, 4, "auto")
    assert kept and (tmp_path / "out/page-media/take-1.wav").is_file()
    assert "(<page-media/take-1.wav>)" in md.read_text(encoding="utf-8")
    md, kept = _copy(tmp_path, 6, "auto")
    text = md.read_text(encoding="utf-8")
    assert not kept and "(<page-media/" not in text
    assert "`big.wav`" in text and "Media not committed (6.0 MB" in text
    assert _copy(tmp_path, 5, "auto")[1] is True, "exactly 5 MB is still committed"
    assert _copy(tmp_path, 6, "always")[1] is True
    assert _copy(tmp_path, 0.1, "never")[1] is False


def test_repo_copy_never_touches_source_media(tmp_path: Path) -> None:
    _markdown_ok()
    (tmp_path / "page-media").mkdir()
    (tmp_path / "page-media/take.wav").write_bytes(b"RIFF")
    m = _manifest(
        tmp_path, [{"id": "t", "kind": "audio", "versions": [{"src": "page-media/take.wav"}]}]
    )
    page, _ = ps.build(m, tmp_path / "page.html")
    with pytest.raises(ps.ManifestError, match="inside"):
        ps.repo_copy(m, page)
    assert (tmp_path / "page-media/take.wav").read_bytes() == b"RIFF"
    with pytest.raises(ps.ManifestError, match="overwrite"):
        ps.repo_copy(m, tmp_path / "x.md")


def test_repo_copy_fence_outlasts_backticks(tmp_path: Path) -> None:
    _markdown_ok()
    body = "Intro\n\n```\ncode\n```\n\n````\nmore\n````"
    m = _manifest(tmp_path, [{"id": "t", "kind": "text", "versions": [{"text": body}]}])
    page, _ = ps.build(m, tmp_path / "p.html")
    text = ps.repo_copy(m, page)[0].read_text(encoding="utf-8")
    assert "`````markdown\n" + body + "\n`````" in text


def test_repo_copy_carries_notes_and_verdicts(tmp_path: Path) -> None:
    _markdown_ok()
    m = _all_kinds(tmp_path)
    notes = tmp_path / "notes.md"
    obj = {"v": 1, "items": {"tavern": {"verdict": "fix", "note": "door", "blocks": [],
           "compare": ["v1", "v2"]}}}  # fmt: skip
    notes.write_text("# n\n\n" + rn.render_block(obj) + "\n", encoding="utf-8")
    res = subprocess.run(
        [sys.executable, str(SCRIPT), "build", str(m), "--out", str(tmp_path / "p.html"),
         "--repo-copy", "--notes", str(notes)],
        capture_output=True, text=True, cwd=tmp_path,
    )  # fmt: skip
    assert res.returncode == 0, res.stderr
    text = (tmp_path / "p.md").read_text(encoding="utf-8")
    assert "> **Verdict:** fix" in text and "> **Compared:** v1 vs v2" in text
    assert "```diff" in text and "![v1](<p-media/tavern-1.png>)" in text


def test_milestone_export_closes_items(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _markdown_ok()
    oi = _load("open_items")
    monkeypatch.chdir(tmp_path)
    monkeypatch.delenv("ARSENAL_HOME", raising=False)
    store = tmp_path / "arsenal/evidence"
    (store / "files").mkdir(parents=True)
    (store / "files/door.png").write_bytes(PNG)
    rows = [
        {"id": "oi-00000001", "opened": "2026-11-20", "kind": "evidence", "what": "door small",
         "where": "scenes/tavern.png", "evidence": ["arsenal/evidence/files/door.png"], "pr": 42},
        {"id": "oi-00000002", "opened": "2026-11-21", "kind": "question", "what": "why now?",
         "where": "cli.py", "fix": "drop the flag"},
        {"id": "oi-00000003", "opened": "2026-11-22", "kind": "question",
         "what": "later <img src=x onerror=alert(1)> [x](javascript:alert(1))",
         "where": "pkg/__init__.py"},
    ]  # fmt: skip
    (store / "open.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows), "utf-8")
    page, n = ps.milestone(tmp_path / "m.html")
    html = page.read_text(encoding="utf-8")
    assert n == 3 and html.count('src="data:image/png') == 1
    assert "<img src=x" not in html, "store text reached the page as raw HTML"
    assert 'href="javascript' not in html, "store text was rendered as a Markdown link"
    assert "pkg/__init__.py" in html, "Markdown rewrote a path from the store"
    got = _browser(
        "await p.check('input[name=v-oi-00000001][value=fix]');"
        "await p.check('input[name=v-oi-00000002][value=not-a-bug]');"
        "await p.fill('#n-oi-00000002','by design');await p.locator('h1').click();"
        "const [dl]=await Promise.all([p.waitForEvent('download'),p.click('#btn-export')]);"
        "out.export=require('fs').readFileSync(await dl.path(),'utf8');",
        page,
        tmp_path,
    )
    assert got["errs"] == []
    export = tmp_path / "export.md"
    export.write_text(got["export"], encoding="utf-8")
    done = oi.apply_export(export, "reviewer")
    assert sorted((d["id"], d["verdict"]) for d in done) == [
        ("oi-00000001", "fix"),
        ("oi-00000002", "not-a-bug"),
    ]
    assert [r["id"] for r in oi.open_rows(store)] == ["oi-00000003"]
    assert "by design" in (store / "decisions.md").read_text(encoding="utf-8")


def test_milestone_refuses_empty_store(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.chdir(tmp_path)
    monkeypatch.delenv("ARSENAL_HOME", raising=False)
    run = [sys.executable, str(SCRIPT), "milestone"]
    res = subprocess.run(run, capture_output=True, text=True)
    assert res.returncode == 1 and "no open items" in res.stderr
    (tmp_path / "arsenal/evidence").mkdir(parents=True)
    (tmp_path / "arsenal/evidence/open.jsonl").write_text('{"what": "no id"}\n', "utf-8")
    res = subprocess.run(run, capture_output=True, text=True)
    assert res.returncode == 1 and "has no `id`" in res.stderr


def test_build_refuses_output_over_an_input(tmp_path: Path) -> None:
    _markdown_ok()
    (tmp_path / "e.md").write_text("evidence\n", encoding="utf-8")
    m = _manifest(tmp_path, [{"id": "t", "kind": "text", "versions": [{"src": "e.md"}]}])
    with pytest.raises(ps.ManifestError, match="input file"):
        ps.build(m, tmp_path / "e.md")
    with pytest.raises(ps.ManifestError, match="input file"):
        ps.build(m, m)
    assert (tmp_path / "e.md").read_text(encoding="utf-8") == "evidence\n"
    os.link(tmp_path / "e.md", tmp_path / "out.html")
    with pytest.raises(ps.ManifestError, match="input file"):
        ps.build(m, tmp_path / "out.html")
    assert (tmp_path / "e.md").read_text(encoding="utf-8") == "evidence\n"


def test_export_text_refuses_oversized_zip_member(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import zipfile

    z = tmp_path / "x.zip"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("notes.md", "a" * 2048)
    monkeypatch.setattr(ps, "NOTES_MAX_BYTES", 1024)
    with pytest.raises(ps.review_notes.NotesError, match="larger than"):
        ps._export_text(z)


def test_import_and_notes_read_zip_exports(tmp_path: Path) -> None:
    import zipfile

    obj = {"v": 1, "items": {"t": {"verdict": "fix", "note": "n", "blocks": []}}}
    z = tmp_path / "x.zip"
    with zipfile.ZipFile(z, "w") as zf:
        zf.writestr("x-notes.md", "# n\n\n" + rn.render_block(obj) + "\n")
    res = subprocess.run(
        [sys.executable, str(SCRIPT), "import", str(z), "--json"], capture_output=True, text=True
    )
    assert res.returncode == 0, res.stderr
    assert json.loads(res.stdout)["items"]["t"]["verdict"] == "fix"


def test_storage_key_binds_notes_to_evidence_bytes(tmp_path: Path) -> None:
    """Changed media must not inherit the notes stored for the old bytes (#690)."""
    _markdown_ok()
    (tmp_path / "a.png").write_bytes(PNG)
    m = _manifest(tmp_path, [{"id": "t", "kind": "image", "versions": [{"src": "a.png"}]}])

    def ns() -> str:
        page, _ = ps.build(m, tmp_path / "p.html")
        found = re.search(r"var NS = '([^']*)'", page.read_text(encoding="utf-8"))
        assert found
        return found.group(1)

    first = ns()
    assert ns() == first, "the same bytes must keep the same key"
    (tmp_path / "a.png").write_bytes(PNG + b"\x00")
    assert ns() != first, "changed evidence bytes must change the storage key"


def test_repo_copy_keeps_picture_only_note(tmp_path: Path) -> None:
    """A note that is only a picture survives into the repo copy (#691)."""
    _markdown_ok()
    m = _all_kinds(tmp_path)
    page, _ = ps.build(m, tmp_path / "p.html")
    notes = {"v": 1, "items": {"tavern": {"verdict": None, "note": "", "blocks": [],
             "pics": ["n-img/01.png"]}}}  # fmt: skip
    text = ps.repo_copy(m, page, notes=notes)[0].read_text(encoding="utf-8")
    assert "> **Pictures:** `n-img/01.png`" in text


def test_evidence_digest_frames_each_version(tmp_path: Path) -> None:
    (tmp_path / "a").write_bytes(b"A")
    (tmp_path / "b").write_bytes(b"B\0C")
    items = [{"versions": [{"src": "a"}, {"src": "b"}]}]
    before = ps.evidence_digest(items, tmp_path)
    (tmp_path / "a").write_bytes(b"A\0B")
    (tmp_path / "b").write_bytes(b"C")
    assert ps.evidence_digest(items, tmp_path) != before


def test_build_refuses_output_over_the_notes_export(tmp_path: Path) -> None:
    _markdown_ok()
    (tmp_path / "e.md").write_text("evidence\n", encoding="utf-8")
    m = _manifest(tmp_path, [{"id": "t", "kind": "text", "versions": [{"src": "e.md"}]}])
    notes = tmp_path / "notes.md"
    body = '<!-- review-notes {"v":1,"items":{}} -->\n'
    notes.write_text(body, encoding="utf-8")
    with pytest.raises(ps.ManifestError, match="notes export"):
        ps.build(m, notes, notes_path=notes)
    os.link(notes, tmp_path / "linked.html")
    with pytest.raises(ps.ManifestError, match="notes export"):
        ps.build(m, tmp_path / "linked.html", notes_path=notes)
    assert notes.read_text(encoding="utf-8") == body
    res = subprocess.run(
        [sys.executable, str(SCRIPT), "build", str(m), "--out", str(notes),
         "--repo-copy", "--notes", str(notes)],
        capture_output=True, text=True, cwd=tmp_path,
    )  # fmt: skip
    assert res.returncode == 1 and notes.read_text(encoding="utf-8") == body
    assert "notes export" in res.stderr
