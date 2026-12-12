---
name: showcase
description: Audits a public repo's visible craft for people and AI tools — live badges, Scorecard, pinned actions, community files, llms.txt, context7.json, CITATION.cff, a why-this-not-X README section, a demo image — and scaffolds the missing files. Use when the user wants a repo to look well built or be found. Not for security settings (public-ready) or topics (repo_health.py).
allowed-tools: Bash(python3 *audit_showcase.py *)
argument-hint: "audit|scaffold --repo-path ."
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

CANARY: showcase-loaded-2026-12-12-7c1e5b3a-4d92f0a86e17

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
  (`deepwiki.com/badge.svg`), licence, release. Live badges only.
- **"Why this, not X"** section: a table of the real alternatives, what each
  does better, and an honest *pick X instead when* row for each. A table that
  never recommends a rival reads as marketing and is ignored.
- **Demo image or GIF** near the top, showing the result, not the install.
- **Provenance**: add `actions/attest-build-provenance` (pinned) to the release
  workflow, with `id-token: write` and `attestations: write` on that job.
- **CHANGELOG** from the releases, newest first; one line a user would care
  about per version. `llms.txt` at the root: a title, one summary line and links
  to the README and docs a model should read first. Keep `AGENTS.md` short.
- **Pin every action** to a 40-character SHA with the tag in a trailing comment.

## Manual, owner-only

None of these has an API a session can use; list them for the owner.

- OpenSSF Best Practices badge: register at bestpractices.dev, add the badge;
  `claude-arsenal/references/secure-development.md` covers the security criteria.
- Request indexing at context7.com and deepwiki.com.
- Upload the social preview image (Settings → General).
- PyPI trusted publishing, if the project ships a package.

## Gotchas

- **A badge for a workflow that does not exist is dead.** `audit` checks the
  README badge points at a workflow file that is present.
- **`scorecard.yml` needs a public repo.** `publish_results: true` is refused on
  a private one, and the badge stays empty until the first run on `main`.
- **`glama.json` is only for a repo with `server.json`** (an MCP server);
  `scaffold` skips it otherwise.
