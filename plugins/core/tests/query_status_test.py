"""The board prints the open-items line; the digest header carries the same count."""

import datetime as dt
import json
import os
import subprocess
import sys
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / "skills/init/assets/scripts"


def _store(root: Path, ages: list[int], decided: int = 0) -> None:
    ev = root / "arsenal/evidence"
    ev.mkdir(parents=True)
    today = dt.date.today()
    rows = [
        {"id": f"oi-{n}", "opened": (today - dt.timedelta(days=a)).isoformat(), "what": "w"}
        for n, a in enumerate(ages)
    ]
    (ev / "open.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    done = [{"id": f"oi-{n}", "verdict": "fine"} for n in range(decided)]
    (ev / "decisions.jsonl").write_text("".join(json.dumps(r) + "\n" for r in done))


def _board(root: Path) -> str:
    (root / "arsenal/tasks").mkdir(parents=True, exist_ok=True)
    env = {k: v for k, v in os.environ.items() if k != "ARSENAL_HOME"}
    res = subprocess.run(
        [sys.executable, str(SCRIPTS / "query_status.py"), "--no-remote-check"],
        cwd=root,
        capture_output=True,
        text=True,
        env=env,
    )
    return res.stdout


def test_board_prints_open_items_line(tmp_path: Path) -> None:
    # Four opened, the oldest (9 days) already answered: 3 open, oldest 4 days.
    _store(tmp_path, [9, 4, 2, 0], decided=1)
    assert "open items: 3 (oldest 4d)" in _board(tmp_path).splitlines()


def test_board_silent_without_open_items(tmp_path: Path) -> None:
    _store(tmp_path, [1], decided=1)
    assert "open items" not in _board(tmp_path)
    assert "open items" not in _board(tmp_path / "elsewhere")


def test_digest_header_shows_open_items_count(tmp_path: Path) -> None:
    _store(tmp_path, [4, 1])
    (tmp_path / "prs.json").write_text("[]")
    env = {k: v for k, v in os.environ.items() if k != "ARSENAL_HOME"}
    res = subprocess.run(
        [sys.executable, str(SCRIPTS / "digest.py"), "render", "--since", "2000-01-01",
         "--format", "md", "--out", "out", "--prs-json", "prs.json"],
        cwd=tmp_path, capture_output=True, text=True, env=env,
    )  # fmt: skip
    assert res.returncode == 0, res.stderr
    assert "open items: 2 (oldest 4d)" in res.stdout


def test_board_says_when_the_store_is_unreadable(tmp_path: Path) -> None:
    _store(tmp_path, [1])
    with (tmp_path / "arsenal/evidence/open.jsonl").open("a") as f:
        f.write("{not json\n")
    assert any(
        ln.startswith("open items: store unreadable") for ln in _board(tmp_path).splitlines()
    )
