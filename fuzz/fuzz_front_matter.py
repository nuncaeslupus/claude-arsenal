"""Atheris coverage-guided fuzz harness (also detected by OpenSSF Scorecard).

Run: uv run --with atheris python fuzz/fuzz_front_matter.py -atheris_runs=100000
The hypothesis tests in tests/ cover the same contract on every CI run.
"""

import sys
from pathlib import Path

import atheris

sys.path.insert(
    0, str(Path(__file__).resolve().parents[1] / "plugins/core/skills/init/assets/scripts")
)
with atheris.instrument_imports():
    from task_select import parse_front_matter


def test_one_input(data: bytes) -> None:
    text = atheris.FuzzedDataProvider(data).ConsumeUnicodeNoSurrogates(2000)
    if not isinstance(parse_front_matter(text), dict):
        raise TypeError("front matter must parse to a dict")


if __name__ == "__main__":
    atheris.Setup(sys.argv, test_one_input)
    atheris.Fuzz()
