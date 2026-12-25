# Updating claude-arsenal

An update re-runs a newer release's `init.py` against your project. This page
tells you how that happens, which files survive it, which get overwritten, and
how to customise a vendored skill without losing your edits on the next update.

---

## What's new in a given version

You don't have to go hunting for this. `/init`'s upgrade banner (and
`check_update.sh`) prints every changelog entry
between your installed version and the version you're updating to,
automatically, every time you update — new skills, new flags, new options,
breaking changes. The session-start protocol already runs `init.py --silent`
every session, so the banner shows up on the first session after an update
even if you never run `/init` by hand.

The entries themselves live in
`plugins/core/skills/init/assets/CHANGELOG.md` inside the marketplace repo,
one `## [X.Y.Z]` section per version bump. Read it directly if you want to
look ahead before updating; nothing below duplicates it.

---

## What v0.32.0 adds on upgrade

Re-running `/init` after this upgrade writes one new file outside the vendored
prefix: `.github/workflows/arsenal-queue.yml`. It is the queue's upkeep — closing
a task whose merge did not close it, releasing the claim on a PR closed without
merging, opening issue handles for new task files, and sweeping claims left by
crashed sessions. `/init` prints what it installed and which permissions it asks
GitHub for, and never overwrites a copy you have edited. A copy you have not
edited is refreshed to the current version on the next run, so workflow fixes
reach you without a manual diff.

Delete it to opt out — `/init` records that choice as `queue-automation = false`
in `arsenal/config.toml` and never reinstalls it (the session-start protocol runs
`init --silent` every session, so a file-only check would undo the deletion on
every start). Set the key back to `true` to restore it. Merging still completes a
task without the workflow, because
`open_task_pr.sh` now writes `Closes #<issue>` and archives the task file inside
the PR — what is lost is the cleanup that happens when no session is running.

---

## How updates work

There is one install mode (since #776): the bundle in `claude-arsenal/` and the
skills in `.claude/skills/` are written by a release's `init.py`, pinned to that
release's tag. Whether the first `/init` came from the CLI plugin or from a
clone, an update is the same:

```bash
bash claude-arsenal/bin/check_update.sh              # newest tag → its init.py → one commit
bash claude-arsenal/bin/check_update.sh --check-only # report only (what session start runs)
```

It shallow-clones the newest `v*` tag of upstream into a temp dir, runs that
release's `init.py --repo-path .`, and commits what it wrote as `chore: update
claude-arsenal to v<version>`. It needs no git remote, no subtree and no plugin,
so it works the same locally, in a cloud session and in CI. It never downgrades,
skips a tree with uncommitted changes, and reports an upstream release that was
merged but never tagged rather than calling you current.

Upstream is the first of: `ARSENAL_UPSTREAM_URL`, an `arsenal` git remote, the
`# source:` line `init.py` records in `claude-arsenal/.arsenal-manifest`, the
public marketplace. `ARSENAL_UPSTREAM_CHECK=0` turns the network check off.

**Coming from a subtree install.** A repo that vendored upstream with `git
subtree add` keeps that tree in its history, unread. `check_update.sh` prints a
`LEFTOVER SUBTREE` line with the one command that removes it, until it is gone.
Nothing else changes: the bundle the subtree's `init.py` assembled is the same
bundle this route updates.

The CLI plugin, if you have it, is only a shortcut for the first `/init` (and
`/arsenal-init`). Updating it does not update your project; `check_update.sh` does.

---

## File ownership

| Path | Owner | Survives `/plugin update`? |
|---|---|---|
| `~/.claude/plugins/cache/claude-arsenal/**` | plugin | **No** — wiped and rewritten. |
| `~/.claude/plugins/cache/claude-arsenal/**/findings.md` | author-local log | **No** — wiped on update; never commit findings upstream from cache. |
| `~/.claude/CLAUDE.md` | consumer | Yes. |
| `~/.claude/settings.json` | consumer | Yes. |
| `~/.claude/keybindings.json` | consumer | Yes. |
| `<project>/CLAUDE.md` | consumer | Yes. |
| `<project>/.claude/skills/**` | consumer for your own skills; `/init` for folders it vendored (marked `.arsenal-vendored`) | Your own: yes. Vendored folders are replaced on the next `/init` refresh. |
| `<project>/.claude/settings.json` | consumer | Yes. |
| `<project>/.claude/settings.local.json` | consumer (gitignored) | Yes. |
| `<project>/<skill>/findings.md` | consumer (gitignored) | Yes. |
| `<project>/claude-arsenal/**` | plugin (vendored bundle) | **No** — refreshed by `init.py`; never edit here. |
| `<project>/arsenal/**` | consumer — tasks, specs, plans, config, session | Yes. Never written by an update. |

Anything under the cache directory is regenerated wholesale. Anything
under `~/.claude/` (outside the cache) or your project root is yours.

---

## Customising a vendored skill

**Never edit files in the cache directory.** The next `/plugin update`
will discard your changes silently.

To customise a skill the marketplace ships:

1. Copy the skill folder into your project: `cp -r
   ~/.claude/plugins/cache/claude-arsenal/plugins/core/skills/specify
   <project>/.claude/skills/`.
2. **Delete the vendor marker if one came with the copy:** `rm -f
   <project>/.claude/skills/specify/.arsenal-vendored`. This is what actually
   protects a fork, and it is worth being exact about. `/init` replaces a
   skill folder with `shutil.rmtree` when it carries `.arsenal-vendored`, and
   leaves it alone when it does not — project-level precedence decides which
   skill *loads*, not which files survive an upgrade. Copying from the cache
   (step 1) is safe because the marketplace does not ship the marker; copying
   from another project's `.claude/skills/`, which is the more natural thing to
   do once you have a fork you like, carries it — and the next `/init` replaces
   your fork once it is committed (an uncommitted one is kept and reported
   `MODIFIED LOCALLY`, but only until you commit it). The prune pass removes a marked folder the same
   way when its section is switched off.
3. Edit the copy. With no marker it is yours: `/init` prints
   `skills: <name> exists and is not arsenal-vendored — left alone`. Look for
   that line after the next upgrade; it is the receipt that your fork survived.
4. (Optional) Document the divergence in your project's `CLAUDE.md` so
   teammates know the local version is the source of truth.
5. Run `validate.py` on the fork before committing — the meta-skill's
   rubric still applies:

   ```bash
   uv run python \
     ~/.claude/plugins/cache/claude-arsenal/plugins/skill-workshop/skills/skill-workshop/scripts/validate.py \
     <project>/.claude/skills/specify
   ```

If the cache later ships a fix to the original skill, you have to
rebase your fork manually — `/plugin update` does not touch your
project-level copy.

---

## Audit after an update

After a non-trivial update, confirm the listing budget still has
headroom:

```bash
uv run python \
  ~/.claude/plugins/cache/claude-arsenal/plugins/skill-workshop/skills/skill-workshop/scripts/audit_library.py \
  ~/.claude/plugins/cache/claude-arsenal/plugins/*/skills \
  --by-plugin
```

A breach prints `OVER cap by N chars` and a hint to `/plugin disable
<plugin>` for tasks that do not need that plugin's skills.

---

## Upgrading

Run the update and push its commit:

```bash
bash claude-arsenal/bin/check_update.sh
```

It re-copies the skills into `.claude/skills/`, prunes any the new version no
longer ships, and refreshes `claude-arsenal/` (`AGENTS.md`, `references/`,
`bin/`, `scripts/`). It never writes into `arsenal/`: your tasks, specs, plans,
config and session state are yours and no upgrade touches them.

> **Before v2.0.0** the skills were vendored by a separate `vendor-skills.sh`
> step, and v1.0.0–v1.1.0 additionally declared the plugins in the host repo's
> `.claude/settings.json`. Cloud sessions ignore that declaration, so `/init`
> now removes it and does the vendoring itself. Nothing to do but re-run it.

### Coming from a release before v0.25.0

v0.25.0 replaced the `arsenal-queue` coordination branch with task files, issue
handles, and atomic claims, and moved host-owned state out of the vendored
prefix. Run the migration once, after refreshing the trees above:

```bash
python3 claude-arsenal/scripts/arsenal_migrate.py            # dry run — writes nothing
python3 claude-arsenal/scripts/arsenal_migrate.py --apply
```

It converts queue rows into `arsenal/tasks/<id>.md` files (ids preserved, so
`deps` keep resolving), moves `session/` and `project/` to `arsenal/`, and seeds
`arsenal/config.toml`. Finished tasks are recorded in
`arsenal/tasks/_migrated-history.md` rather than resurrected as work. Re-running
is safe. `docs/queue.md` covers the model and the few cleanup steps a sandboxed
session cannot do for you (deleting the old branch and worktree).

### Two ways this silently does nothing (or undoes your work)

Both were hit by a real consumer repo in one session:

**An old pin re-installs the same version and reports success.** Before v2.0.0
the pin was a literal `ARSENAL_REF` in the consumer's Makefile, and nothing
compared it against the latest tag: a repo three releases behind re-vendored the
*same old version* and printed `vendored N skill(s)` — a success message for an
update that did not happen. `/init` from an installed plugin no longer has that
failure mode, but the clone-based form still takes a `--branch`, so check it:

```bash
git ls-remote --refs --tags https://github.com/nuncaeslupus/claude-arsenal.git 'refs/tags/v*' \
  | sed 's|.*refs/tags/||' | sort -V | tail -1
```

`check_update.sh` is the automated counterpart: it always compares against the
newest tag.

**A local edit to `claude-arsenal/bin/` is reverted by the next `init.py`.**
"Only overwrites stale scripts" reads like a safety guarantee, and for your
`arsenal/` tree it is — but `init.py` decides staleness by **checksum against the
plugin source**, so a script you patched locally is by definition stale and gets
overwritten once committed, printing only `refreshed: bin/<name>.sh` (an
uncommitted patch is kept and reported `MODIFIED LOCALLY` until you commit or
discard it). That is the intended
design, and it means **the bundle is not a place to fix bugs**: patch it
upstream and re-vendor, or your fix disappears at the next session start without
a warning. A consumer repo lost two gate-enforcement fixes this way before
noticing they were still present only because the fixes had *also* been
committed to the consumer's own tree.

---

## Rolling back

Run an older release's installer against your project: the same route as an
update, with the tag pointing backwards.

```bash
git clone --depth 1 --branch v4.12.0 \
    https://github.com/nuncaeslupus/claude-arsenal.git /tmp/arsenal-rollback
python3 /tmp/arsenal-rollback/plugins/core/skills/init/scripts/init.py --repo-path . --allow-downgrade
git add -A .claude/skills claude-arsenal .github/workflows && git commit -m "chore: roll claude-arsenal back to v4.12.0"
```

Or restore both trees from history, since every update is one commit:
`git checkout <sha> -- claude-arsenal .claude/skills`. Restore them together:
the skills a session loads live in `.claude/skills/`, not in the bundle.

`check_update.sh` will offer the newest tag again on the next session. That is
correct (it compares against the newest tag, not against what you chose) and it
is your cue to pin deliberately rather than update on sight.

---

## Uninstalling from a project

`init.py --uninstall` removes what `/arsenal-init` wrote into a repository. It is
a dry run unless `--apply` is given, and it prints every item it would remove and
every one it would leave, with the reason:

```bash
python3 .claude/skills/init/scripts/init.py --repo-path . --uninstall          # look first
python3 .claude/skills/init/scripts/init.py --repo-path . --uninstall --apply  # then remove
git add -A && git commit -m "chore: remove claude-arsenal"
```

It removes a path only while it is still exactly what init wrote, compared with
that init's own copy; anything edited is listed as `keep` for you to decide:

| What | Removed when |
|---|---|
| `claude-arsenal/` | each file whose content matches the bundle; files you edited or added stay |
| `.claude/skills/<name>/` with `.arsenal-vendored` | the tree matches the shipped skill (run from the vendored copy, when git shows no uncommitted change) |
| `.claude/settings.json` | only the arsenal hooks, the arsenal `statusLine` and the `autoCompactWindow` taken from `context-window`; your own entries stay |
| `CLAUDE.md` protocol block, README badge | the block between the markers is unedited; the rest of the file stays |
| `.github/workflows/arsenal-queue.yml` | it is a version init shipped |

Never removed: `arsenal/` (your tasks, config and handover), the `.gitignore`
lines init added, and anything on GitHub. The command lists those as manual
steps: branch protection on the default branch if init applied it, the
`arsenal:*` labels and `arsenal/claims/*` branches, and the CLI plugins
(`docs/INSTALL.md` § 6). Run it from the same version as the installed bundle:
a different version's files differ from the ones it compares against, so they
are kept rather than deleted, and the command says so.
