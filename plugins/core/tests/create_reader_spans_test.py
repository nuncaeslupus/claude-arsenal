"""Inline code spans stop at block boundaries, so an image after a stray backtick is still found."""

import importlib.util
import sys
from pathlib import Path

import pytest

pytest.importorskip("markdown")  # create_reader exits without it
SCRIPTS = Path(__file__).resolve().parents[1] / "skills/init/assets/scripts"
sys.path.insert(0, str(SCRIPTS))
_spec = importlib.util.spec_from_file_location("create_reader", SCRIPTS / "create_reader.py")
assert _spec and _spec.loader
cr = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cr)

IMG = "![x](a.png)"


def outside(text: str) -> str:
    return cr._outside_code_spans(text, lambda seg: seg.replace(IMG, "<IMG>"))


@pytest.mark.parametrize(
    "after",
    [
        "<div>\n" + IMG,
        "Heading\n=======\n" + IMG,
        "Heading\n-------\n" + IMG,
        "| a | b |\n|---|---|\n| " + IMG + " | y |",
        "a | b\n--|--\n" + IMG + " | y",
        "```\ncode\n```\n" + IMG,
        "- item\n" + IMG,
        "> quote\n" + IMG,
        "## Head\n" + IMG,
        "\n" + IMG,
    ],
)
def test_image_after_unclosed_backtick_is_outside(after: str) -> None:
    text = "an unclosed ` tick\n" + after + "\nlater ` tick"
    assert "<IMG>" in outside(text)


def test_image_in_multiline_span_untouched() -> None:
    text = f"see `a\n{IMG}\nb` end\n"
    assert outside(text) == text


def test_text_preserved() -> None:
    text = "a `b`\n\n| h | i |\n|---|---|\n| c | d |\nTitle\n===\n`x\ny`\n"
    assert outside(text) == text
