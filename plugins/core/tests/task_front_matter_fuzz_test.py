"""Fuzz: task files and issue payloads are untrusted text. The front-matter parser,
the issue-JSON reader and the state derivation must return a value or the documented
`None`, and never raise."""

import json
import sys
from pathlib import Path

from hypothesis import given, settings
from hypothesis import strategies as st

SCRIPTS = Path(__file__).resolve().parents[1] / "skills/init/assets/scripts"
sys.path.insert(0, str(SCRIPTS))

import task_select  # noqa: E402

# Characters that steer the line-based parser: fences, list markers, brackets, quotes.
FRONT = st.text(alphabet="abc12 -_:#[],'\"\t\n\r\x00é", max_size=200)
JSON = st.recursive(
    st.none() | st.booleans() | st.integers() | st.text(max_size=10),
    lambda c: st.lists(c, max_size=4) | st.dictionaries(st.text(max_size=6), c, max_size=4),
    max_leaves=15,
)


@settings(max_examples=200, deadline=None)
@given(st.one_of(st.text(max_size=300), FRONT.map(lambda t: f"---\n{t}\n---\nbody")))
def test_parse_front_matter_never_raises(text: str) -> None:
    assert isinstance(task_select.parse_front_matter(text), dict)


@settings(max_examples=200, deadline=None)
@given(
    st.one_of(
        st.text(max_size=300).map(str.encode),
        st.binary(max_size=100),
        JSON.map(lambda j: json.dumps(j).encode()),
    )
)
def test_read_issue_payload_returns_list_or_none(tmp_path_factory, payload: bytes) -> None:  # type: ignore[no-untyped-def]
    path = tmp_path_factory.mktemp("issues") / "i.json"
    path.write_bytes(payload)
    result = task_select.read_issue_payload(path, "fuzz")
    assert result is None or all(isinstance(i, dict) for i in result)


@settings(max_examples=200, deadline=None)
@given(
    st.lists(
        st.dictionaries(
            st.sampled_from(["number", "title", "state", "labels", "stateReason"]), JSON, max_size=5
        ),
        max_size=5,
    )
)
def test_state_from_issues_tolerates_odd_issues(issues: list[dict[str, object]]) -> None:
    assert isinstance(task_select.state_from_issues(issues), dict)
