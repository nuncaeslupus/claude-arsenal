# Review eval: does the pre-PR reviewer catch bugs we already know about?

A small, re-runnable check of `agents/reviewer.md`. Each case is a past PR that
shipped a bug a later PR fixed; the reviewer passes the case when it reports
that bug. Cases were found by git-blaming the lines each fix PR changed back to
the PR that introduced them.

## Cases

| Intro PR | Known bug | Fixed in |
|---|---|---|
| #322 | fork guard fails open when `head.repo` is null | #327 |
| #335 | a failed install exits before the snapshot restore, losing the worker's edits | #348 (#339) |
| #335 | `worker.md` still says the gate runs before git is touched | #348 (#340) |
| #252 | the bundle-version fallback picks the first of several candidates | #332 |
| #386 | `merge_ready` passes `behind`, `dirty` and `unknown` mergeable states | #557 |
| #656 | 13 picture edge cases, listed in the PR body | #657 |

18 known bugs in total.

## Running it

For each intro PR, check its merge commit out in a worktree and build the packet
the reviewer normally gets, with the PR's own title and body as intent:

```bash
git worktree add --detach /tmp/rev/<pr> <sha>
gh api repos/<owner>/<repo>/pulls/<pr> --jq '"# \(.title)\n\n\(.body)"' > /tmp/rev/intent-<pr>.md
(cd /tmp/rev/<pr> && bash <repo>/plugins/core/skills/init/assets/bin/adversarial_review.sh \
   emit --base <sha>^ --intent /tmp/rev/intent-<pr>.md --out /tmp/rev/pk-<pr>)
```

Give a fresh subagent nothing but the packet path, and score its reply by hand
against the table. Use the reviewer script from the branch under test, not the
one in the worktree.

## Results

| Date | Rubric | Caught | Notes |
|---|---|---|---|
| 2026-12-15 | 5.52.2 | 4 / 18 | built-in `/code-review` at medium on the same cases: 9 / 18 |
| 2026-12-15 | 5.52.3 | ~8.5 / 18 | #322 and #252 not re-run; #656 went from 2 to 6 |

The 5.52.3 rubric was written from these misses, so these cases over-state its
gain. Add new cases from each later fix PR before trusting the number.
