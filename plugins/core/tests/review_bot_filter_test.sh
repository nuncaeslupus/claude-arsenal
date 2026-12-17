#!/usr/bin/env bash
# init keeps the vendored bundle out of CodeRabbit's per-PR file count: an
# install/update PR re-vendors hundreds of upstream-reviewed files, and the bot
# skipped the whole PR for "Too many files", leaving no review the merge gate
# could accept. Managed file written only when that bot is configured; an
# unmanaged config is advised, never edited.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
init_py="$here/../skills/init/scripts/init.py"
tmp="$(mktemp -d)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

run() { python3 "$init_py" --repo-path "$1" >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail "init exited non-zero"; }; }

# 1. No bot configured: nothing written.
repo="$tmp/none"; mkdir -p "$repo"
run "$repo"
[ ! -e "$repo/.coderabbit.yaml" ] || fail "wrote .coderabbit.yaml with no review bot configured"
echo "PASS: no bot, no file"

# 2. Bot configured: managed file excludes the bundle and every vendored skill.
repo="$tmp/bot"; mkdir -p "$repo/arsenal"
printf 'review-bots = ["coderabbitai[bot]"]\n' > "$repo/arsenal/config.toml"
run "$repo"
f="$repo/.coderabbit.yaml"
[ -f "$f" ] || fail "managed .coderabbit.yaml not written"
grep -q '^# managed by claude-arsenal init' "$f" || fail "managed header missing"
grep -qF '"!claude-arsenal/**"' "$f" || fail "bundle not excluded"
grep -qF '"!.claude/skills/init/**"' "$f" || fail "vendored skill not excluded"
before="$(cat "$f")"; run "$repo"
[ "$before" = "$(cat "$f")" ] || fail "re-run changed the managed file"
echo "PASS: managed file written, idempotent"

# 3. The host's own config is never edited; the lines are printed instead.
repo="$tmp/own"; mkdir -p "$repo/arsenal"
printf 'review-bots = ["coderabbitai[bot]"]\n' > "$repo/arsenal/config.toml"
printf 'reviews:\n  profile: chill\n' > "$repo/.coderabbit.yaml"
run "$repo"
[ "$(cat "$repo/.coderabbit.yaml")" = "$(printf 'reviews:\n  profile: chill')" ] || fail "edited an unmanaged config"
grep -qF '"!claude-arsenal/**"' "$tmp/out" || fail "no advice printed for an unmanaged config"
echo "PASS: unmanaged config left alone, advice printed"

# 4. An unmanaged config that already excludes the bundle is told only what is missing.
printf "reviews:\n  path_filters:\n    - '!claude-arsenal/**'\n" > "$repo/.coderabbit.yaml"
run "$repo"
grep -qF '"!claude-arsenal/**"' "$tmp/out" && fail "re-advised a rule the config already has"
grep -qF '"!.claude/skills/init/**"' "$tmp/out" || fail "did not advise the missing skill rule"
echo "PASS: advice lists only the missing rules"

# 5. A fresh install that answers --review-bots gets the file in the same run.
repo="$tmp/fresh"; mkdir -p "$repo"
python3 "$init_py" --repo-path "$repo" --review-bots 'coderabbitai[bot]' >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail "init --review-bots exited non-zero"; }
[ -f "$repo/.coderabbit.yaml" ] || fail "fresh --review-bots install did not write .coderabbit.yaml"
echo "PASS: fresh --review-bots install writes the file"

# 6. Uninstall removes the managed file and keeps a host-owned one.
python3 "$init_py" --repo-path "$repo" --uninstall --apply >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; fail "uninstall exited non-zero"; }
[ ! -e "$repo/.coderabbit.yaml" ] || fail "uninstall left the managed .coderabbit.yaml"
python3 "$init_py" --repo-path "$tmp/own" --uninstall --apply >"$tmp/out" 2>&1 || fail "uninstall (own config) exited non-zero"
[ -f "$tmp/own/.coderabbit.yaml" ] || fail "uninstall removed a host-owned .coderabbit.yaml"
echo "PASS: uninstall removes only the managed file"

# 7. An exclusion that only appears in a YAML comment is not counted as present.
repo="$tmp/comment"; mkdir -p "$repo/arsenal"
printf 'review-bots = ["coderabbitai[bot]"]\n' > "$repo/arsenal/config.toml"
printf "# old: '!claude-arsenal/**'\nreviews:\n  profile: chill\n" > "$repo/.coderabbit.yaml"
run "$repo"
grep -qF '"!claude-arsenal/**"' "$tmp/out" || fail "a commented-out exclusion suppressed the advice"
echo "PASS: commented-out rules are still advised"
