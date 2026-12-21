---
id: t-1ef4ad3c
title: "pr_audit stale_claims misses live claims whose PR branch is arsenal/<id>-<slug> or a retry"
label: "stale_claims branch matching"
priority: 10
tags: [BUG]
status: merged
---

`scripts/pr_audit.py:686` compares the last branch segment to the task id, but `open_task_pr.sh:518` names branches `arsenal/<id>-<slug>` and `claim_task.sh:133` uses `<id>.a<N>` for retries. A claim older than 24h with an open PR on `arsenal/t-1-fix-x` is reported abandoned. Match the id as a prefix up to `-` or `.a<N>`.

Found by the 2026-12-15 code-review eval (`docs/review-eval.md`), verified live on main. Not fixed yet; re-verify before acting.

Write the regression test first; its PASS line must contain `stale_claims matches slugged and retry branches`.

## Acceptance gate

```bash
out=$(bash plugins/core/tests/pr_audit_test.sh 2>&1) && grep -qF "PASS: stale_claims matches slugged and retry branches" <<<"$out"
```
