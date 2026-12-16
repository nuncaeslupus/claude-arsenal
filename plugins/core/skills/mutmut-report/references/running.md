# Running mutmut 3

Load this when `mutants/` does not exist yet, or a run misbehaves. Notes from
mutmut 3.10.

## Contents

- [Setup](#setup)
- [Scoping a big repo](#scoping-a-big-repo)
- [Tests that need repo files](#tests-that-need-repo-files)
- [Badge](#badge)
- [Writing tests that kill survivors](#writing-tests-that-kill-survivors)

## Setup

- Configure under `[tool.mutmut]` in `pyproject.toml`; add `mutants/` to `.gitignore`.
- `mutmut run --max-children N` with N at most cores minus 1.
- Results are cached in `mutants/`: a re-run only retests what changed.

## Scoping a big repo

mutmut copies only `paths_to_mutate` and `tests_dir` into `mutants/`. To limit a
big repo to a few modules, set `paths_to_mutate = ["src/"]` and list every other
file in `do_not_mutate`. Pointing `paths_to_mutate` at single files breaks the
imports of their sibling modules.

## Tests that need repo files

- Tests reading repo data files (`connectors/`, `docs/`, `.claude/`, ...) need
  those paths in `also_copy`.
- A test that scans every file in the repo can fail on `mutmut-stats.json`; skip
  it with `pytest_add_cli_args = ["--deselect", "<test id>"]`.

## Badge

```bash
python3 "${CLAUDE_SKILL_DIR}/scripts/analyze_mutmut.py" --badge .github/badges/mutation.json
```

Commit `.github/badges/mutation.json` (score at least 80% green, 60% yellow,
else red), then in the README:

```markdown
![mutation](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/<owner>/<repo>/main/.github/badges/mutation.json)
```

## Writing tests that kill survivors

Assert the exact fields of returned objects (severity, code, line), not "an
issue exists", and cover both branches of each boolean. Leave equivalent
mutants alone (argparse help text, display order, `cast()`).
