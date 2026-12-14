# Claude Arsenal

<!-- claude-arsenal v5.52.1 — imported via @claude-arsenal/AGENTS.md -->

This file is in context on every turn, so it holds only what a session needs before it
knows what kind of session it is. The rest lives in `claude-arsenal/references/`: plain
paths, opened on demand (table at the end).

Paths starting `arsenal/` are the host-owned tree; setting `ARSENAL_HOME` relocates all of
them. `claude-arsenal/` is the vendored bundle and never moves.

---

## How to work

- **Helmwork is the method.** The person decides; the AI builds, verifies, and brings what
  is doubtful with evidence; every correction leaves a test, check or rule.
  → `claude-arsenal/references/helmwork.md`
- **Finish the task.** On an unattended run, carry the work to its end; stop only when
  blocked or before a risky step. A question or problem description gets an assessment first.
- **How often to ask** is `autonomy` in `arsenal/config.toml`: `ask-often` (confirm each step),
  `ask-when-blocked` (default), `autonomous` (never wait on the user for reversible work).
- **Reports lead with the outcome.** Add sections (done / not done / questions / next) only
  when they have content, and keep the whole report short.
- **Keep big output out of context.** Run tests, builds and installs through
  `bash claude-arsenal/bin/quiet_run.sh <label> -- <cmd>` (summary + log path, exit kept);
  read large files via `outline.sh`, `grep -n`, `sed -n` ranges or `jq` paths, not whole.
- **Name tasks by label.** When you mention a task to the user, write its label followed by
  the id, e.g. `tag only green CI (t-1a2b3c4d)`; a bare id tells them nothing.

---

## Session-start protocol

At the start of every session (fresh start, context compaction, or cold restart):

0. **Run** `bash claude-arsenal/bin/session_start.sh` (update check, refresh, capability map,
   task board). Report what it flags and follow each line's own instruction; exit 1 means a
   step failed, so treat the counts as unverified. `ACTION:` lines are yours, since they need
   your GitHub tools → `claude-arsenal/references/queue-seeding.md`. An uninstalled section
   that covers the task: say so once, then do what was asked.
1. **Read handover**: `arsenal/session/handover.md` if it has content (a snapshot: re-read
   the board before resuming), and `status/ideas.md` when the board counts exploring ideas.
   On work longer than a few steps keep `tmp/<id-or-slug>-notes.md` with a `## Resume`
   section (Decided / Ruled out / Next step); after compaction it and `git status` are the
   state, and a hook re-injects it.
2. **Pick up work** → `claude-arsenal/references/worker-loop.md`. Nothing selected: seed from
   a plan (`queue-seeding.md`), else report done or ask.
3. **Before ending with open work**: audit claimed tasks and open PRs, print the table, write
   the handover (`/session-end` only if `handoff` is `yes`)
   → `claude-arsenal/references/github-automation.md`

---

## Task format

A task is a file — `arsenal/tasks/<id>.md` — with front matter (`id`, `title`, optional
`label`, `priority`, `deps`, `requires`, `tags`, `workspace`, `max-attempts`) and an
`## Acceptance gate` section. `/queue-add` writes one; a full example is in
`claude-arsenal/references/state-layout.md` § Task format.

Task files are read from the **default branch**, so every agent computes the same order.
`deps` is the build order; `priority` encodes task size only (S=10, M=5, L=1, larger runs
sooner). The gate must be a fenced ` ```bash ` block — prose and inline commands never run
— and it is fixed for the life of the task: a task's own PR cannot amend it.
→ `claude-arsenal/references/evidence-gates.md`

---

## Claiming — the contract

GitHub decides a claim: creating a ref is a compare-and-swap, so exactly one caller wins.

```bash
bash claude-arsenal/bin/claim_task.sh <task-id>
#   won <ref>   → yours; proceed
#   lost        → someone else has it; take the next task (normal, not an error)
#   manual …    → no scriptable channel: make that exact call with your GitHub tools;
#                 201 = won, 422 = lost
#   error:      → misconfiguration; stop and surface it
```

Obey the result: claiming another ref, pushing `-u`, or bumping the attempt number to win
recreates the double-claims this prevents. After winning, self-assign, add
`arsenal:claimed`, and comment with the session id from `CLAUDE_CODE_REMOTE_SESSION_ID`
(falling back to `CLAUDE_CODE_SESSION_ID`); never invent one.
→ `claude-arsenal/references/claiming-internals.md`

---

## Completion — merging is the update

Every change reaches the default branch through a PR, ad hoc work included; never push to
it directly. Open a task's PR with `open_task_pr.sh`: it writes `Closes #<issue>` and
archives the task file in the same diff, so the merge alone finishes the task. If it
refuses for want of an issue, pass `ARSENAL_TASK_ISSUE=<n>` or run `handle_sync.py` —
not `ARSENAL_ALLOW_UNLINKED_PR=1`.

Before merging, run `bash claude-arsenal/bin/merge_ready.sh <pr>`: it checks what the
host's `merge-policy` requires against the head SHA. Exit 0 means merge, without asking
the user a question the host already answered.
→ `claude-arsenal/references/github-automation.md`

---

## Specs and plans

With the `workflow` skills installed, idea work goes through `explore-idea`, spec work
through `specify`, plan work through `design`, not another plugin's brainstorming or
planning skill. No plan precedes the approved annotated spec. Hand every spec or plan to
the user as the HTML from `create_reader.py`. Draw a diagram as a fenced spec where the host
renders one, never hand-drawn SVG or ASCII art → `claude-arsenal/references/diagrams.md`.

---

## References — read the one you need, when you need it

| File | Read it when |
|---|---|
| `references/worker-loop.md` | Dispatching workers |
| `references/orchestrator-tick.md` | Running the board unattended |
| `references/queue-seeding.md` | The queue is empty, or filed issues need importing |
| `references/evidence-gates.md` | Writing or trusting a gate |
| `references/claiming-internals.md` | A claim misbehaves |
| `references/github-automation.md` | Completing work or ending a session (Actions minutes short → `references/ci-minutes.md`) |
| `references/quota-governance.md` | The loop stopped before dispatch |
| `references/pre-pr-review.md` | About to open a PR |
| `references/lean-code.md` | Implementing a task, or reviewing a diff for code it did not need |
| `references/secure-development.md` | Code touches untrusted input, auth, subprocess, files, network or secrets |
| `references/digest.md` | A PR opened or got a new head; ending a session; digest decisions came back |
| `references/performance-tuning.md` | The loop feels slow, or an `ARSENAL_*` knob is needed |
| `references/state-layout.md` | Looking up where a file lives, what a task state means, or the task-file format |
| `references/repo-housekeeping.md` | Choosing a license, or publishing a package |
| `references/annotatable-reader.md` | Handing over a spec or plan |
| `references/capability-map.md` | A task looks like something a skill would do |
| `references/helmwork.md` | Planning a milestone, building a tool, or after the person corrects something |
