#!/usr/bin/env bash
# reader_check_test.sh — every spec and plan stays paired with a current reader,
# whichever skill wrote it (#464), and its review record names only notes the
# repo actually holds (#468).
#
# Covers: the PostToolUse hook's warning, the `branch` gate, the Downloads
# warning, init registering the hook, and validate_spec / validate_plan
# refusing a notes file that is not committed or an approval that is unbacked.
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
assets="${here}/../skills/init/assets"
CHECK="${assets}/scripts/reader_check.py"
HOOK="${assets}/bin/reader_hook.sh"
SPEC_V="${here}/../skills/specify/scripts/validate_spec.py"
PLAN_V="${here}/../skills/design/scripts/validate_plan.py"
init_py="${here}/../skills/init/scripts/init.py"

tmp="$(mktemp -d)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
# Pin the clock (read as UTC) so the reader's `<YYYY-MM-DD-HHMM>` stamp is known.
export SOURCE_DATE_EPOCH=1760462100
stamp=$(python3 -c 'import sys,time; print(time.strftime("%Y-%m-%d-%H%M", time.gmtime(int(sys.argv[1]))))' "${SOURCE_DATE_EPOCH}")

repo="$tmp/yourproject"
mkdir -p "$repo/status" "$repo/src"
git -C "$repo" init -q -b main
git -C "$repo" config user.email t@example.com
git -C "$repo" config user.name t
git -C "$repo" config commit.gpgsign false
echo base > "$repo/src/app.txt"
git -C "$repo" add -A && git -C "$repo" commit -qm base

# --- 1: the hook warns on a spec/plan path, from any writer, and only there ---
hook() { printf '%s' "$1" | CLAUDE_PROJECT_DIR="$repo" bash "$HOOK"; }
out="$(hook "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$repo/status/plan.md\"}}")"
case "$out" in *additionalContext*status/plan.md*create_reader.py*) ;; *) fail "hook silent on status/plan.md: $out" ;; esac
out="$(hook "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$repo/docs/brainstorm/specs/2026-01-01-thing-design.md\"}}")"
case "$out" in *create_reader.py*specify*) ;; *) fail "hook silent on another plugin's docs/**/specs path: $out" ;; esac
out="$(hook "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$repo/arsenal/project/API/spec.md\"}}")"
[ -n "$out" ] || fail "hook silent on a workspace spec"
for quiet in "$repo/src/app.txt" "$repo/status/spec-annotated.md" "$repo/status/yourproject-spec-notes-2026-01-01-r1.md" \
        "$repo/docs/brainstorm/specs/yourproject-spec-v2-2026-01-01-notes.md" \
        "$repo/docs/brainstorm/specs/yourproject-spec-v2-2026-01-01-annotated.md" "$repo/docs/plan-of-record.txt"; do
    out="$(hook "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$quiet\"}}")"
    [ -z "$out" ] || fail "hook fired on a non-spec path $quiet: $out"
done
printf 'not json' | bash "$HOOK" >/dev/null 2>&1 || fail "hook exits non-zero on a bad payload"
echo "PASS: the hook warns on every spec/plan path and nowhere else"

# --- 2: the branch gate ---
gate() { (cd "$repo" && python3 "$CHECK" branch --base main "$@"); }
git -C "$repo" checkout -qb feature
printf '# Plan\n\n**Revision**: 1\n\n## Technical solution\n\nx\n' > "$repo/status/plan.md"
gate >/dev/null 2>&1 && fail "gate passed a plan with no reader"
digest="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],encoding="utf-8").read().encode()).hexdigest())' "$repo/status/plan.md")"
printf '<meta name="arsenal-source-sha256" content="%s">\n' "$digest" > "$repo/status/plan-reader.html"
gate >/dev/null 2>&1 || fail "gate refused a plan whose reader carries its digest"
git -C "$repo" add -A && git -C "$repo" commit -qm plan
gate >/dev/null 2>&1 || fail "gate refused a committed plan with a current reader"
echo "more" >> "$repo/status/plan.md"
out="$(gate 2>&1)" && fail "gate passed a plan edited after its reader was built"
case "$out" in *status/plan.md*create_reader.py*) ;; *) fail "gate did not name the stale plan: $out" ;; esac
git -C "$repo" checkout -q -- status/plan.md
echo "x" >> "$repo/src/app.txt"
gate >/dev/null 2>&1 || fail "gate refused a branch whose spec/plan did not change"
git -C "$repo" checkout -q -- src/app.txt
echo "PASS: the gate fails a spec/plan changed without a reader built from it"

# a real reader, when create_reader can run here
if python3 -c "import markdown" 2>/dev/null; then PY=(python3)
elif command -v uv >/dev/null 2>&1; then PY=(uv run --quiet --with markdown python3)
else PY=(); [[ -n "${CI:-}" ]] && fail "no markdown in CI; the reader half would go untested"; fi
if [ ${#PY[@]} -gt 0 ]; then
    echo "edited" >> "$repo/status/plan.md"
    (cd "$repo" && "${PY[@]}" "$assets/scripts/create_reader.py" --input status/plan.md \
        --output-dir status --name yourproject >/dev/null 2>&1) || fail "create_reader failed"
    rm -f "$repo/status/plan-reader.html"
    gate >/dev/null 2>&1 || fail "gate refused the dated reader create_reader just built"
    plan_html="$repo/status/yourproject-plan-v1-${stamp}-reader.html"
    [ -f "$plan_html" ] || fail "#505: the plan reader is not named <repo>-plan-v<N>-<date>: $(ls "$repo/status")"
    grep -q "'yourproject-plan-v1-'+stamp()+'-notes'" "$plan_html" \
        || fail "#468/#505: the export name does not carry the plan's revision"
    echo "PASS: create_reader's dated reader satisfies the gate and names its export v<N>"

    # Two design docs in one docs/**/specs/ folder each get their own reader;
    # a shared spec-reader.html left one of them stale forever.
    d="docs/brainstorm/specs"
    mkdir -p "$repo/$d"
    printf '# A\n\n## One\n\na\n' > "$repo/$d/2026-01-01-a-design.md"
    printf '# B\n\n## One\n\nb\n' > "$repo/$d/2026-01-02-b-design.md"
    for f in a b; do
        (cd "$repo" && "${PY[@]}" "$assets/scripts/create_reader.py" --input "$d"/2026-*-"$f"-design.md \
            --output-dir "$d" --name yourproject >/dev/null 2>&1) || fail "create_reader failed on $f"
    done
    ra="$repo/$d/yourproject-2026-01-01-a-design-v1-${stamp}-reader.html"
    rb="$repo/$d/yourproject-2026-01-02-b-design-v1-${stamp}-reader.html"
    [ -f "$ra" ] && [ -f "$rb" ] \
        || fail "a non-canonical doc's reader is not named for its stem: $(ls "$repo/$d")"
    ls "$repo/$d" | grep >/dev/null -- "-spec-v" && fail "a non-canonical doc still writes a spec reader"
    ns_a=$(grep -o "var NS = '[^']*'" "$ra")
    ns_b=$(grep -o "var NS = '[^']*'" "$rb")
    [ -n "$ns_a" ] && [ "$ns_a" != "$ns_b" ] \
        || fail "two readers in one folder share a notes namespace: $ns_a"
    (cd "$repo" && python3 "$CHECK" branch --all >/dev/null 2>&1) \
        || fail "two specs sharing a folder cannot both have a current reader"
    rm -rf "$repo/docs"
    echo "PASS: design docs sharing a folder keep separate, current readers"
fi

# --- 3: validate_spec / validate_plan and the review record ---
spec="$repo/status/specification.md"
write_spec() {
    cat > "$spec" <<EOF
# Specification: thing

**Revision**: 2
**Status**: $1
**Revision log**:
- r1 — first draft
- r2 — applied \`yourproject-spec-notes-2026-01-02-r1.md\`

## 1. Problem statement

It is slow.

**Success criteria (measurable)**:

- [ ] \`p95_ms <= 200\`

## 2. Systems & Impact

The API.

## 3. Options

Cache it.

## 4. Recommendation

Cache it.
EOF
}
write_spec "draft"
python3 "$SPEC_V" --input "$spec" >/dev/null 2>&1 && fail "validate_spec passed a header naming a notes file that does not exist"
echo "notes" > "$repo/status/yourproject-spec-notes-2026-01-02-r1.md"
out="$(python3 "$SPEC_V" --input "$spec" 2>&1)" && fail "validate_spec passed a notes file that is not committed"
case "$out" in *"not committed"*) ;; *) fail "validate_spec did not say the notes are uncommitted: $out" ;; esac
git -C "$repo" add status/yourproject-spec-notes-2026-01-02-r1.md
python3 "$SPEC_V" --input "$spec" >/dev/null 2>&1 || fail "validate_spec refused a committed notes file"
python3 "$SPEC_V" --input "$spec" --require-approved >/dev/null 2>&1 && fail "--require-approved passed a draft"
write_spec "approved (2026-01-03, revision 1)"
python3 "$SPEC_V" --input "$spec" --require-approved >/dev/null 2>&1 && fail "--require-approved passed an approval of an older revision"
write_spec "approved (2026-01-03, revision 2)"
python3 "$SPEC_V" --input "$spec" --require-approved >/dev/null 2>&1 \
    || fail "--require-approved refused revision 2, whose log names a committed export"
perl -pi -e 's/^- r2 .*/- r2 — reworded/' "$spec"
python3 "$SPEC_V" --input "$spec" --require-approved >/dev/null 2>&1 && fail "--require-approved passed an approval backed by nothing"
perl -pi -e 's/^\*\*Status\*\*: .*/**Status**: approved (2026-01-03, revision 2) — without annotations/' "$spec"
python3 "$SPEC_V" --input "$spec" --require-approved >/dev/null 2>&1 || fail "--require-approved refused an explicit 'without annotations'"
printf '# Plan\n\n**Revision**: 1\n**Status**: draft\n**Revision log**:\n- r1 — applied `yourproject-plan-notes-2026-01-04-r1.md`\n\n## Technical solution\n' > "$repo/status/plan2.md"
out="$(python3 "$PLAN_V" --input "$repo/status/plan2.md" 2>&1)"
case "$out" in *"yourproject-plan-notes-2026-01-04-r1.md"*) ;; *) fail "validate_plan did not flag a missing plan notes file: $out" ;; esac
echo "PASS: the validators refuse notes the repo does not hold and approvals that are not backed"

# --- 4: the Downloads warning, localized folder included ---
fake_home="$tmp/home"; mkdir -p "$fake_home/Descargas"
echo n > "$fake_home/Descargas/yourproject-spec-notes-2026-01-05-r2.md"
echo n > "$fake_home/Descargas/otherproject-spec-notes-2026-01-05-r1.md"
cp "$fake_home/Descargas/yourproject-spec-notes-2026-01-05-r2.md" "$fake_home/Descargas/yourproject-spec-notes-2026-01-02-r1.md"
out="$(cd "$repo" && HOME="$fake_home" XDG_DOWNLOAD_DIR= python3 "$CHECK" downloads)"
case "$out" in *"yourproject-spec-notes-2026-01-05-r2.md"*) ;; *) fail "downloads missed an uncommitted export in ~/Descargas: $out" ;; esac
case "$out" in *otherproject*) fail "downloads reported another project's export: $out" ;; esac
case "$out" in *"2026-01-02-r1"*) fail "downloads reported an export the repo already tracks: $out" ;; esac
# The reader's own naming (#505): <repo>-<doc>-v<N>-<date>-notes.md
echo n > "$fake_home/Descargas/yourproject-plan-v2-2026-01-06-notes.md"
echo n > "$fake_home/Descargas/otherproject-plan-v2-2026-01-06-notes.md"
echo n > "$fake_home/Descargas/yourproject-spec-v3-2026-01-07-1735-notes.md"
out="$(cd "$repo" && HOME="$fake_home" XDG_DOWNLOAD_DIR= python3 "$CHECK" downloads)"
case "$out" in *"yourproject-plan-v2-2026-01-06-notes.md"*) ;; *) fail "downloads missed a dated export: $out" ;; esac
case "$out" in *"yourproject-spec-v3-2026-01-07-1735-notes.md"*) ;; *) fail "downloads missed an HHMM-stamped export: $out" ;; esac
case "$out" in *otherproject*) fail "downloads reported another project's dated export: $out" ;; esac
# An export with pictures is a .zip; once its unzipped .md is committed it is done with.
echo n > "$fake_home/Descargas/yourproject-spec-v4-2026-01-08-0900-notes.zip"
echo n > "$fake_home/Descargas/yourproject-spec-v4-2026-01-09-0900-notes.zip"
mkdir -p "$repo/status" && echo n > "$repo/status/yourproject-spec-v4-2026-01-09-0900-notes.md"
git -C "$repo" add status/yourproject-spec-v4-2026-01-09-0900-notes.md
out="$(cd "$repo" && HOME="$fake_home" XDG_DOWNLOAD_DIR= python3 "$CHECK" downloads)"
case "$out" in *"2026-01-08-0900-notes.zip"*) ;; *) fail "downloads missed a .zip export: $out" ;; esac
case "$out" in *"2026-01-09-0900-notes.zip"*) fail "downloads reported a .zip whose .md is committed: $out" ;; esac
echo n > "$fake_home/Descargas/yourproject-spec-v4-2026-01-10-0900-notes.zip"
cp "$fake_home/Descargas/yourproject-spec-v4-2026-01-10-0900-notes.zip" "$repo/status/"
git -C "$repo" add status/yourproject-spec-v4-2026-01-10-0900-notes.zip
out="$(cd "$repo" && HOME="$fake_home" XDG_DOWNLOAD_DIR= python3 "$CHECK" downloads)"
case "$out" in *"2026-01-10-0900-notes.zip"*) fail "downloads reported a .zip that is itself committed: $out" ;; esac
# A tracked Markdown with its pictures untracked is not done with: they would not be committed.
python3 - "$fake_home/Descargas/yourproject-spec-v4-2026-01-11-0900-notes.zip" <<'PYEOF'
import sys, zipfile
b = "yourproject-spec-v4-2026-01-11-0900-notes"
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr(f"{b}.md", "notes")
    z.writestr(f"{b}-img/01.png", b"png")
PYEOF
echo n > "$repo/status/yourproject-spec-v4-2026-01-11-0900-notes.md"
git -C "$repo" add status/yourproject-spec-v4-2026-01-11-0900-notes.md
out="$(cd "$repo" && HOME="$fake_home" XDG_DOWNLOAD_DIR= python3 "$CHECK" downloads)"
case "$out" in *"2026-01-11-0900-notes.zip"*) ;; *) fail "downloads hid a .zip whose pictures are not tracked: $out" ;; esac
mkdir -p "$repo/status/yourproject-spec-v4-2026-01-11-0900-notes-img" && echo p > "$repo/status/yourproject-spec-v4-2026-01-11-0900-notes-img/01.png"
git -C "$repo" add status/yourproject-spec-v4-2026-01-11-0900-notes-img
out="$(cd "$repo" && HOME="$fake_home" XDG_DOWNLOAD_DIR= python3 "$CHECK" downloads)"
case "$out" in *"2026-01-11-0900-notes.zip"*) fail "downloads reported a .zip whose .md and pictures are all committed: $out" ;; esac
# The same pictures tracked in another folder do not resolve from the Markdown's link: still reported.
python3 - "$fake_home/Descargas/yourproject-spec-v4-2026-01-12-0900-notes.zip" <<'PYEOF'
import sys, zipfile
b = "yourproject-spec-v4-2026-01-12-0900-notes"
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr(f"{b}.md", "notes")
    z.writestr(f"{b}-img/01.png", b"png")
PYEOF
b12=yourproject-spec-v4-2026-01-12-0900-notes
echo n > "$repo/status/$b12.md"
mkdir -p "$repo/elsewhere/$b12-img" && echo p > "$repo/elsewhere/$b12-img/01.png"
git -C "$repo" add "status/$b12.md" "elsewhere/$b12-img"
out="$(cd "$repo" && HOME="$fake_home" XDG_DOWNLOAD_DIR= python3 "$CHECK" downloads)"
case "$out" in *"2026-01-12-0900-notes.zip"*) ;; *) fail "downloads accepted pictures tracked outside the Markdown's folder: $out" ;; esac
echo "PASS: an uncommitted export left in a Downloads folder is named"

# --- 4b: every notes export, at any path, has its baked reviewed copy (#703) ---
rv="$tmp/rv/yourproject"; mkdir -p "$rv/docs/design/round"
git -C "$rv" init -q -b main
git -C "$rv" config user.email t@example.com; git -C "$rv" config user.name t; git -C "$rv" config commit.gpgsign false
d="$rv/docs/design/round"
echo n > "$d/yourproject-screens-v1-2026-01-05-0900-notes.md"
echo n > "$d/yourproject-screens-v2-2026-01-06-notes.zip"
git -C "$rv" add -A && git -C "$rv" commit -qm exports
out="$(cd "$rv" && python3 "$CHECK" reviewed --all)" && fail "reviewed passed two unbaked exports: $out"
case "$out" in *"v1-2026-01-05-0900-notes.md"*"--bake"*) ;; *) fail "reviewed did not name the .md export with its bake command: $out" ;; esac
case "$out" in *"v2-2026-01-06-notes.zip"*) ;; *) fail "reviewed missed a .zip export: $out" ;; esac
out="$(cd "$rv" && python3 "$CHECK" branch --all)" && fail "branch passed an unbaked export: $out"
# A reviewed copy stamped later (the bake time, not the export's) satisfies the same v<N>.
echo r > "$d/yourproject-screens-v1-2026-01-09-1200-reviewed.md"
echo r > "$d/yourproject-screens-v2-2026-01-06-0000-reviewed.md"
out="$(cd "$rv" && python3 "$CHECK" reviewed --all)" || fail "reviewed refused exports with their reviewed copies: $out"
# Another revision's reviewed copy does not count.
echo n > "$d/yourproject-screens-v3-2026-01-10-notes.md"
out="$(cd "$rv" && python3 "$CHECK" reviewed --all)" && fail "reviewed took v1/v2 copies for a v3 export: $out"
rm "$d/yourproject-screens-v3-2026-01-10-notes.md"
# --index: every -reviewed.md must be linked from the host's index of rounds.
printf '| r1 | [x](round/yourproject-screens-v1-2026-01-09-1200-reviewed.md) |\n' > "$rv/docs/design/reviews.md"
out="$(cd "$rv" && python3 "$CHECK" reviewed --all --index docs/design/reviews.md)" && fail "reviewed --index passed an unlinked copy: $out"
case "$out" in *"v2-2026-01-06-0000-reviewed.md: not linked"*) ;; *) fail "reviewed --index did not name the unlinked copy: $out" ;; esac
printf '| r2 | [x](round/yourproject-screens-v2-2026-01-06-0000-reviewed.md) |\n' >> "$rv/docs/design/reviews.md"
out="$(cd "$rv" && python3 "$CHECK" reviewed --all --index docs/design/reviews.md)" || fail "reviewed --index refused a fully linked index: $out"
# Same stamp on export and reviewed copy.
echo n > "$d/yourproject-other-v1-2026-01-05-0900-notes.md"; echo r > "$d/yourproject-other-v1-2026-01-05-0900-reviewed.md"
printf '[o](round/yourproject-other-v1-2026-01-05-0900-reviewed.md)\n' >> "$rv/docs/design/reviews.md"
out="$(cd "$rv" && python3 "$CHECK" reviewed --all --index docs/design/reviews.md)" || fail "reviewed refused a same-stamp pair: $out"
# A mention in code, or a link to a longer name ending the same way, is not a link.
echo r > "$d/app-spec-v1-2026-01-05-0900-reviewed.md"
printf '`round/app-spec-v1-2026-01-05-0900-reviewed.md` [x](round/myapp-spec-v1-2026-01-05-0900-reviewed.md)\n' >> "$rv/docs/design/reviews.md"
out="$(cd "$rv" && python3 "$CHECK" reviewed --all --index docs/design/reviews.md)" && fail "reviewed --index took a code span or a longer name for a link: $out"
printf '`[r](round/app-spec-v1-2026-01-05-0900-reviewed.md)`\n```\n[r](round/app-spec-v1-2026-01-05-0900-reviewed.md)\n```\n' >> "$rv/docs/design/reviews.md"
out="$(cd "$rv" && python3 "$CHECK" reviewed --all --index docs/design/reviews.md)" && fail "reviewed --index took link syntax inside code for a link: $out"
rm "$d/app-spec-v1-2026-01-05-0900-reviewed.md"
# A non-ASCII folder is still seen (git quotes such paths without -z).
mkdir -p "$rv/docs/diseño"; echo n > "$rv/docs/diseño/yourproject-spec-v1-2026-01-05-0900-notes.md"
git -C "$rv" add -A && git -C "$rv" commit -qm more
out="$(cd "$rv" && python3 "$CHECK" reviewed --all)" && fail "reviewed missed an export in a non-ASCII folder: $out"
case "$out" in *"diseño/yourproject-spec-v1"*) ;; *) fail "reviewed did not name the non-ASCII export: $out" ;; esac
# A base git cannot resolve is an error, not a clean pass.
(cd "$rv" && python3 "$CHECK" reviewed --base no-such-ref >/dev/null 2>&1); rc=$?
[ "$rc" = 2 ] || fail "reviewed --base on a missing ref exited $rc, not 2"
echo "PASS: a notes export without its reviewed copy, or a copy the index does not link, fails"

# --- 4c: fixtures, review-index, the source hint, export folders, the hook (#703) ---
ex="$tmp/ex/yourproject"; mkdir -p "$ex/docs/round" "$ex/tests/fixtures" "$ex/arsenal"
git -C "$ex" init -q -b main
git -C "$ex" config user.email t@example.com; git -C "$ex" config user.name t; git -C "$ex" config commit.gpgsign false
echo n > "$ex/tests/fixtures/yourproject-spec-v1-2026-01-05-0900-notes.md"
git -C "$ex" add -A && git -C "$ex" commit -qm fixture
out="$(cd "$ex" && python3 "$CHECK" reviewed --all)" || fail "reviewed flagged a test fixture as a review: $out"

# the export's digest names the text it annotates, after that text has moved on
printf '# Screens\n\nas reviewed\n' > "$ex/docs/round/screens.md"
git -C "$ex" add -A && git -C "$ex" commit -qm v1
rev="$(git -C "$ex" rev-parse --short HEAD)"
sha="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$ex/docs/round/screens.md")"
exp="docs/round/yourproject-screens-v1-2026-01-05-0900-notes.md"
printf '<!-- review-notes {"v":1,"source":"%s","items":{}} -->\n' "$sha" > "$ex/$exp"
out="$(cd "$ex" && python3 "$CHECK" reviewed --all)" && fail "reviewed passed an unbaked export: $out"
case "$out" in *"--input docs/round/screens.md "*) ;; *) fail "reviewed did not name the unchanged source: $out" ;; esac
printf '# Screens\n\nrewritten\n' > "$ex/docs/round/screens.md"
git -C "$ex" add -A && git -C "$ex" commit -qm v2
out="$(cd "$ex" && python3 "$CHECK" reviewed --all)" && fail "reviewed passed an unbaked export: $out"
case "$out" in *"git worktree add --detach tmp/as-reviewed $rev "*"--input tmp/as-reviewed/docs/round/screens.md "*"git worktree remove"*) ;; *) fail "no worktree hint for the reviewed text: $out" ;; esac
case "$out" in *"uv run --with markdown python3 claude-arsenal/scripts/create_reader.py"*) ;; *) fail "bake command lacks the markdown package: $out" ;; esac
# the same from a .zip export
python3 - "$ex/${exp%.md}.zip" "$ex/$exp" <<'PYEOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.write(sys.argv[2], "notes.md")
PYEOF
rm "$ex/$exp"
out="$(cd "$ex" && python3 "$CHECK" reviewed --all)" && fail "reviewed passed an unbaked .zip: $out"
case "$out" in *"tmp/as-reviewed $rev "*) ;; *) fail "no worktree hint from a .zip export: $out" ;; esac

# the advised command bakes a copy whose relative pictures still resolve
if [ ${#PY[@]} -gt 0 ]; then
    pic="$tmp/pic/yourproject"; mkdir -p "$pic/docs/round/shots" "$pic/claude-arsenal"
    cp -r "$assets/scripts" "$pic/claude-arsenal/scripts"
    git -C "$pic" init -q -b main
    git -C "$pic" config user.email t@example.com; git -C "$pic" config user.name t; git -C "$pic" config commit.gpgsign false
    python3 -c 'import base64,sys; open(sys.argv[1],"wb").write(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="))' "$pic/docs/round/shots/s01.png"
    printf '# Screens\n\n## One\n\n![s](shots/s01.png)\n' > "$pic/docs/round/screens.md"
    git -C "$pic" add -A && git -C "$pic" commit -qm v1
    sha="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$pic/docs/round/screens.md")"
    printf '<!-- review-notes {"v":1,"source":"%s","items":{}} -->\n' "$sha" > "$pic/$exp"
    printf '# Screens\n\nrewritten\n' > "$pic/docs/round/screens.md"
    git -C "$pic" add -A && git -C "$pic" commit -qm v2
    out="$(cd "$pic" && python3 "$CHECK" reviewed --all)"
    cmd="${out#*bake the text that was reviewed: }"; cmd="${cmd%%$'\n'*}"
    # run it with whichever interpreter has markdown here (CI may lack uv)
    cmd="${cmd//uv run --with markdown python3/${PY[*]}}"
    (cd "$pic" && bash -c "$cmd") >"$tmp/pic.log" 2>&1 || fail "the advised bake command failed: $cmd: $(cat "$tmp/pic.log")"
    grep -q 'data:image/png;base64' "$pic"/docs/round/*-reviewed.html || fail "the reviewed copy lost its picture: $(cat "$tmp/pic.log")"
    [ ! -e "$pic/tmp/as-reviewed" ] || fail "the advised command left its worktree behind"
    (cd "$pic" && python3 "$CHECK" reviewed --all >/dev/null) || fail "the advised command did not satisfy the check: $(ls "$pic/docs/round")"
    echo "PASS: the advised bake recovers the reviewed tree, pictures included"
fi

# review-index in config.toml does what --index does
echo r > "$ex/docs/round/yourproject-screens-v1-2026-01-09-1200-reviewed.md"
: > "$ex/docs/reviews.md"
printf 'review-index = "docs/reviews.md"\n' > "$ex/arsenal/config.toml"
for cmd in reviewed branch; do
    out="$(cd "$ex" && python3 "$CHECK" "$cmd" --all)" && fail "$cmd ignored review-index: $out"
    case "$out" in *"not linked from docs/reviews.md"*) ;; *) fail "$cmd did not report the unlinked copy: $out" ;; esac
done
printf '[s](round/yourproject-screens-v1-2026-01-09-1200-reviewed.md)\n' > "$ex/docs/reviews.md"
out="$(cd "$ex" && python3 "$CHECK" reviewed --all)" || fail "reviewed refused a linked copy under review-index: $out"
printf 'review-index = 3\n' > "$ex/arsenal/config.toml"
(cd "$ex" && python3 "$CHECK" reviewed --all >/dev/null 2>&1); rc=$?
[ "$rc" = 2 ] || fail "an invalid review-index exited $rc, not 2"
echo "PASS: fixtures are not reviews, the source is found, and review-index is read"

# extra export folders, from config.toml and the environment
mkdir -p "$tmp/shared-a" "$tmp/shared-b" "$tmp/nohome"
echo n > "$tmp/shared-a/yourproject-spec-v3-2026-01-05-0900-notes.md"
echo n > "$tmp/shared-b/yourproject-spec-v2-2026-01-05-0900-notes.md"
printf 'export-dirs = ["%s"]\n' "$tmp/shared-a" > "$ex/arsenal/config.toml"
out="$(cd "$ex" && HOME="$tmp/nohome" XDG_DOWNLOAD_DIR= ARSENAL_EXPORT_DIRS="$tmp/shared-b" python3 "$CHECK" downloads)"
case "$out" in *shared-a*) ;; *) fail "downloads missed the configured export folder: $out" ;; esac
case "$out" in *shared-b*) ;; *) fail "downloads missed ARSENAL_EXPORT_DIRS: $out" ;; esac
rm "$ex/arsenal/config.toml"
echo "PASS: downloads looks in the extra export folders"

# the hook: an export landing in the tree, by Write or by a shell copy
rm "$ex/docs/round/"*-reviewed.md "$ex/docs/round/"*.zip
echo n > "$ex/$exp"
out="$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$ex/$exp" | CLAUDE_PROJECT_DIR="$ex" bash "$HOOK")"
case "$out" in *additionalContext*"--bake"*) ;; *) fail "hook silent on a written export: $out" ;; esac
bhook() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1" | CLAUDE_PROJECT_DIR="$ex" bash "$HOOK" bash; }
out="$(bhook "cp /shared/yourproject-screens-v1-2026-01-05-0900-notes.md docs/round/")"
case "$out" in *additionalContext*"$exp"*"--bake"*) ;; *) fail "hook silent on a copied export: $out" ;; esac
out="$(bhook "cat status/plan.md")"
[ -z "$out" ] || fail "the Bash hook fired on a command that names no export: $out"
echo r > "$ex/docs/round/yourproject-screens-v1-2026-01-09-1200-reviewed.md"
out="$(bhook "ls docs/round/*-notes.md")"
[ -z "$out" ] || fail "the hook fired on a baked export: $out"
echo "PASS: the hook asks for the bake when an export lands"

# --- 5: init registers the hook and scaffolds no unused specs/ plans/ ---
target="$tmp/consumer"; mkdir -p "$target"; git -C "$target" init -q
ARSENAL_UPSTREAM_CHECK=0 python3 "$init_py" --repo-path "$target" >/dev/null 2>&1 || fail "init exited non-zero"
python3 - "$target/.claude/settings.json" <<'PY' || fail "reader hook not registered"
import json, sys
post = json.load(open(sys.argv[1]))["hooks"]["PostToolUse"]
hit = [e for e in post if "reader_hook.sh" in json.dumps(e)]
assert [e["matcher"] for e in hit] == ["Write|Edit|MultiEdit", "Bash"], post
assert all("CLAUDE_PROJECT_DIR" in e["hooks"][0]["command"] for e in hit), hit
PY
[ -x "$target/claude-arsenal/bin/reader_hook.sh" ] || fail "reader_hook.sh not installed"
[ ! -d "$target/arsenal/specs" ] && [ ! -d "$target/arsenal/plans" ] || fail "init still scaffolds arsenal/specs or arsenal/plans"
grep -q "status/specification.md" "$target/CLAUDE.md" || fail "CLAUDE.md does not name where specs go"
ARSENAL_UPSTREAM_CHECK=0 python3 "$init_py" --repo-path "$target" >/dev/null 2>&1 || fail "init re-run failed"
n="$(python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))).count("reader_hook.sh"))' "$target/.claude/settings.json")"
[ "$n" = 2 ] || fail "re-running init left $n reader hook entries, not 2"
echo "PASS: init registers the reader hooks once and names the spec/plan locations"
