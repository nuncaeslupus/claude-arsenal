---
name: showcase
description: Audits and scaffolds a public repo's visible craft — badges, Scorecard, pinned actions, community files, llms.txt, CITATION.cff, a why-this README section, an auto-recorded demo GIF. Use when the user wants a repo to look well built or be found. Not for security settings (public-ready).
allowed-tools: Bash(python3 *audit_showcase.py *)
argument-hint: "audit|scaffold --repo-path . [--demo vhs|playwright]"
user-invocable: true
effort: low
metadata:
  section: publish
---

# showcase

Makes a public repository visibly well built to a stranger and to an AI tool
reading it: badges that are live, supply-chain signals, the community files
GitHub looks for, and the machine-readable files assistants index. It works on a
local checkout, offline. One script, two subcommands, one line per check.

CANARY: showcase-loaded-2026-12-16-3f8a91d2-6be4c07a5d13

## Step 1 — Audit

```bash
python3 "${CLAUDE_SKILL_DIR}/scripts/audit_showcase.py" audit --repo-path .
```

Each line is `PASS`, `GAP` (a missing file or signal) or `NOTE` (a judgement the
script cannot make). `--json` for a machine-readable report, `--fail-on-gaps`
for CI. Security settings belong to `public-ready`; description, topics,
homepage, licence and releases to the bundle's `repo_health.py`
(`claude-arsenal/scripts/`). Neither is repeated here.

## Step 2 — Scaffold the files

```bash
python3 "${CLAUDE_SKILL_DIR}/scripts/audit_showcase.py" scaffold --repo-path . --repo OWNER/REPO --description "One sentence."
```

Writes the missing `CODE_OF_CONDUCT.md`, `.github/workflows/scorecard.yml`
(SHA-pinned), `context7.json`, `CITATION.cff` and, when `server.json` exists,
`glama.json`. It never overwrites. `--repo` defaults to the `origin` remote;
`--license` to `MIT`. Read each file before committing: edit the context7
`folders` to the docs that matter, and add `version` and `date-released` to the
citation once a release exists. Then re-run the audit from Step 1: each
scaffolded check must turn `PASS`.

## Step 3 — The judgement items

Do these by hand; the audit only checks they exist.

- **Badges row** at the top of the README: CI (the workflow's own
  `badge.svg`, so it turns red when the build does), Scorecard
  (`api.scorecard.dev/projects/github.com/OWNER/REPO/badge`), DeepWiki
  (`img.shields.io/badge/Ask-DeepWiki-blue`; `deepwiki.com/badge.svg` does not
  render through GitHub's image proxy), OpenSSF Best Practices
  (`bestpractices.dev/projects/<id>/badge`), Context7 (a shields.io link badge to
  `context7.com/OWNER/REPO`; Context7 has no badge of its own), licence, release.
  Optional for Python repos that run mutmut: a mutation badge from
  the `mutmut-report` skill's `--badge`.
  Live badges only, each naming this repo: `audit`'s `badge targets` flags one
  copied from a sibling repo.
- **Security lint and fuzzing**, which the Best Practices criteria ask for:
  ruff `S` rules (or `eslint-plugin-security` / Biome's security group) in the
  lint gate, every `noqa` with a true reason, and one property-based fuzz test
  (hypothesis / fast-check) on the code that parses untrusted input. Scorecard's
  Fuzzing check does not see hypothesis: add a `fuzz/fuzz_<target>.py` Atheris
  harness (`import atheris`) over the same entry point. Parsers of
  XML from users refuse `<!DOCTYPE`/`<!ENTITY` before ElementTree runs.
- **CodeQL** (`github/codeql-action`, pinned, `build-mode: none`) on push and
  pull request: Scorecard's SAST check scores 0 without it.
- **A first tagged release**: Best Practices `version_tags` stays unmet until one
  exists.
- **"Why this, not X"** section: a table of the real alternatives, what each
  does better, and an honest *pick X instead when* row for each. A table that
  never recommends a rival reads as marketing and is ignored.
- **Demo image or GIF** near the top, showing the result, not the install.
  For one that stays current, see Step 4.
- **Provenance**: add `actions/attest-build-provenance` (pinned) to the release
  workflow, with `id-token: write` and `attestations: write` on that job.
  Scorecard's Signed-Releases reads release *assets* only, so also keep the
  scaffolded `sign-release.yml` (Sigstore bundles next to each asset; run it once
  by hand to sign the last five releases).
- **Token permissions**: `permissions: {}` at the top of every workflow, writes
  granted per job. Pin Docker base images by digest (`FROM image:tag@sha256:…`)
  and CI `pip install`s with `--require-hashes`.
- **CHANGELOG** from the releases, newest first; one line a user would care
  about per version. `llms.txt` at the root: a title, one summary line and links
  to the README and docs a model should read first. Keep `AGENTS.md` short.
- **Pin every action** to a 40-character SHA with the tag in a trailing comment.

## Step 4 — An auto-recorded demo GIF (setting `demo`)

`demo = "on"` in `arsenal/config.toml` keeps a README GIF that is re-recorded on
every release; `"off"` silences the suggestion; unset, `audit` prints it as a
NOTE. Turn it on with

```bash
python3 "${CLAUDE_SKILL_DIR}/scripts/audit_showcase.py" scaffold --repo-path . --demo vhs   # CLI
python3 "${CLAUDE_SKILL_DIR}/scripts/audit_showcase.py" scaffold --repo-path . --demo playwright   # web app
```

It writes `.github/workflows/demo.yml`, a starter `demo/demo.tape` (VHS) or
`demo/record.mjs` (Playwright + ffmpeg), sets the key, and prints the rest:

- **The contract is `make demo` → `demo/demo.gif`.** The Makefile target
  installs what it needs and records; for VHS put the venv first on `PATH`
  (`PATH="$(CURDIR)/.venv/bin:$$PATH" vhs demo/demo.tape`), for Playwright run
  `npx playwright install --with-deps chromium` first. Gitignore the GIF.
- **The GIF lives on a `demo` branch, never the default branch.** The workflow
  (release published + manual dispatch) force-pushes it as one commit, and the
  README embeds `https://raw.githubusercontent.com/OWNER/REPO/demo/demo.gif`, so
  releases add no binary history and the branch ruleset is not involved. Push
  the first GIF yourself so the image works when the PR merges.
- **Write the scenario like a reviewer will watch it:** 15–30 s, the result not
  the install, one typed `# comment` per step for a CLI. It must run offline with
  no secrets: use the test fixtures (a recorded API response, a fixture page, a
  fake backend). A tool that normally calls an API gets a demo-only wrapper
  under `demo/` that patches in the fixture, and the tape says it is a snapshot.
  Invented data only; never real personal data or live third-party sites.
- **Look at the frames** before pushing (`ffmpeg -ss <s> -i demo/demo.gif
  -frames:v 1 x.png`): wrapped lines, output cut off by the next command, blank
  frames. Size target under ~1.5 MB.
- Then `audit` checks the workflow runs `make demo`, the target exists and the
  README embeds the `demo` branch GIF.

- **A release made with `GITHUB_TOKEN` fires no `release` event**, so in a repo
  whose release workflow creates it, end that job with `gh workflow run demo.yml
  --repo "$GITHUB_REPOSITORY" --ref main` and grant it `actions: write`.

Gotchas: VHS's Chrome needs `VHS_NO_SANDBOX` on ubuntu-latest (the template sets
it). Playwright's `recordVideo` needs the ffmpeg build matching its
version (installed by `npx playwright install`); a persistent context (needed to
load a browser extension) loses `video.saveAs` after close, so use
`video.path()`. VHS needs `ttyd` and `ffmpeg`; `charmbracelet/vhs-action` with
no `path` installs all three.

## Through the owner's browser, or owner-only

None of these has an API. With a browser extension signed in as the owner, a
session can do the first two after the owner signs up once; otherwise list them.

- OpenSSF Best Practices: on bestpractices.dev, POST `project[repo_url]` to
  `/en/projects`, then fill the passing form (`project[<criterion>_status]` and
  `_justification` fields, `commit=Submit (and exit)`) with `fetch` and
  `FormData` from the page, one project per script call; read the result from
  `/en/projects/<id>.json` (`badge_percentage_0`). Cite
  `claude-arsenal/references/secure-development.md` for `know_secure_design` and
  `know_common_errors`.
- Request indexing at context7.com and deepwiki.com. DeepWiki's notify field
  wants an email: use the owner's only with their consent.
- Upload the social preview image (Settings → General).
- PyPI trusted publishing, if the project ships a package.

## Gotchas

- **Scorecard checks only the owner can raise**: Code-Review (every merge needs
  an approval by someone other than the author), Branch-Protection (settings),
  Contributors, Maintained (0 until the repo is 90 days old). Report them; no
  file fixes them. With them, a solo repo tops out around 7.5–8.5. A branch
  ruleset blocking force pushes and deletion (`public-ready` `fix` adds it;
  classic protection is invisible to Scorecard) lifts Branch-Protection to 3;
  more needs required reviews by someone else.
- **Pin actions to the commit, not the annotated tag object.** `git ls-remote
  --tags` lists both; use the `^{}` line. A tag-object SHA still runs, but
  Scorecard's publish step rejects it as an "imposter commit", so the API has no
  result and the badge reads "invalid repo path".
- **Scorecard reads `workflow_run` + `ref: …head_sha` as Dangerous-Workflow**,
  even when the job is guarded to same-repo pushes: check out the default
  branch and verify the commit instead.

- **A badge for a workflow that does not exist is dead.** `audit` checks the
  README badge points at a workflow file that is present.
- **`scorecard.yml` needs a public repo.** `publish_results: true` is refused on
  a private one, and the badge stays empty until the first run on `main`.
- **`glama.json` is only for a repo with `server.json`** (an MCP server);
  `scaffold` skips it otherwise.
