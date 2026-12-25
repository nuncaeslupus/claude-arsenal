"""A size cap in lines alone passes a skill that grows by longer lines.

The body and reference budgets were written in the rubric in tokens, but
`validate.py` counted only lines, so a 41 KB `SKILL.md` of 392 lines got no
size finding. These fixtures stay far under the line limits.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

VALIDATE = (
    Path(__file__).resolve().parents[1] / "skills" / "skill-workshop" / "scripts" / "validate.py"
)

SKILL_MD = """\
---
name: demo
description: When the user needs a fixture for the size check. Do NOT use for real work.
metadata:
  type: capability
---

# demo

[Detail](references/detail.md) — load when the detail matters.

"""


def size_findings(tmp_path: Path, body_chars: int, ref_chars: int) -> dict[str, str]:
    skill = tmp_path / "demo"
    (skill / "references").mkdir(parents=True)
    (skill / "SKILL.md").write_text(SKILL_MD + "x" * body_chars + "\n", encoding="utf-8")
    (skill / "references" / "detail.md").write_text("x" * ref_chars + "\n", encoding="utf-8")
    out = subprocess.run(
        [sys.executable, str(VALIDATE), str(skill), "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    found = json.loads(out.stdout)["issues"]
    return {f["check"]: f["severity"] for f in found if f["check"].endswith((".tokens", ".length"))}


@pytest.mark.parametrize(
    ("body_chars", "ref_chars", "expected"),
    [
        (19_000, 39_000, {}),
        (21_000, 39_000, {"body.tokens": "warn"}),
        (19_000, 41_000, {"references.tokens": "warn"}),
    ],
)
def test_long_lines_are_measured(
    tmp_path: Path, body_chars: int, ref_chars: int, expected: dict[str, str]
) -> None:
    assert size_findings(tmp_path, body_chars, ref_chars) == expected
