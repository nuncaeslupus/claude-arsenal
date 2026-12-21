---
id: t-ff80abfb
title: "pin_check rewrites CRLF files as LF and counts a pytest collection error as PINNED"
label: "pin_check CRLF and exit codes"
priority: 10
tags: [BUG]
status: merged
---

`plugins/core/skills/pin-check/scripts/pin_check.py`:
- `:138,158,206,211` use `read_text`/`write_text` (universal newlines): a CRLF source is left LF after any run, yet the restore check compares decoded text and says `restored`. Read and write bytes.
- `:125` treats any non-zero pytest exit as a failing (pinning) test. A mutation that causes a SyntaxError/ImportError exits 2 and is reported PINNED — a false confirmation. Only exit 1 (tests failed) counts; 2-5 are errors.

Found by the 2026-12-15 code-review eval (`docs/review-eval.md`), verified live on main. Not fixed yet; re-verify before acting.

Write the regression test first; its PASS line must contain `pin_check keeps CRLF bytes and rejects collection errors`.

## Acceptance gate

```bash
out=$(bash plugins/core/tests/pin_check_test.sh 2>&1) && grep -qF "PASS: pin_check keeps CRLF bytes and rejects collection errors" <<<"$out"
```
