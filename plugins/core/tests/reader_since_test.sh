#!/usr/bin/env bash
# reader_since_test.sh — create_reader --since (marks what changed against an earlier
# version), the document heading in the title, and the reader's a11y fixes (#698).
#
# The marks depend on create_reader.py hashing blocks exactly as page-core.js keys
# them; the browser half proves it by building a reader against its own source
# (no marks) and against an edited copy (exactly the edits marked). It skips loudly
# where Node/Playwright/Chromium are missing; the Python half always runs.
#
# Exit: 0 on PASS (or browser SKIP), 1 on FAIL.

set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../skills/init/assets/scripts/create_reader.py"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp}"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
if python3 -c "import markdown" 2>/dev/null; then PY=(python3); else PY=(uv run --quiet --with markdown python3); fi
run() { "${PY[@]}" "${script}" "$@"; }

cat > "${tmp}/prev.md" <<'MD'
# Yourproject — Screens, draft 1

Intro paragraph.

## 1. Writing

The page while you write. Four marks can appear.

- First item stays.
- Second item stays.

### The changes

| # | Old | New |
|---|---|---|
| 1 | A | B |

## 2. Old section

Nothing new here & nothing <b>changed</b>.
MD
sed -e 's/draft 1/draft 2/' -e 's/Four marks can appear./Five marks can appear./' \
    -e 's/^- Second item stays./- A new item.\n- Second item stays./' "${tmp}/prev.md" > "${tmp}/cur.md"
printf '\n## 3. Wishes\n\nNotes with a To do.\n' >> "${tmp}/cur.md"

run --input "${tmp}/cur.md" --output-dir "${tmp}/o" --since "${tmp}/prev.md" --no-markdown \
    --name Yourproject >"${tmp}/log" 2>&1 || { cat "${tmp}/log" >&2; fail "--since <file> did not build"; }
html="$(ls "${tmp}"/o/*-reader.html)"
grep -q '<title>Yourproject — Screens, draft 2 (annotatable)</title>' "${html}" \
    || fail "the title does not name the document by its heading"
grep -q 'var SPEC_SINCE={"label": "prev"' "${html}" || fail "the earlier version's hashes are not embedded"
grep -q 'id="toast" role="status" aria-live="polite"' "${html}" || fail "#698: the toast is not a live region"
run --input "${tmp}/cur.md" --output-dir "${tmp}/p" --no-markdown --name Yourproject >/dev/null 2>&1
grep -q 'var SPEC_SINCE=null' "${tmp}"/p/*-reader.html || fail "a reader without --since carries marks data"
run --input-dir "${tmp}" --since "${tmp}/prev.md" >/dev/null 2>&1 && fail "--since without --input was accepted"
run --input "${tmp}/cur.md" --since no-such-rev --output-dir "${tmp}/q" >/dev/null 2>&1 \
    && fail "an unknown --since was accepted"
# A git revision of the input.
git -C "${tmp}" init -q && cp "${tmp}/prev.md" "${tmp}/doc.md" && git -C "${tmp}" add doc.md \
    && git -C "${tmp}" -c user.name=t -c user.email=t@example.com commit -qm v1 && cp "${tmp}/cur.md" "${tmp}/doc.md"
run --input "${tmp}/doc.md" --since HEAD --output-dir "${tmp}/g" --no-markdown --name Yourproject >/dev/null 2>&1 \
    || fail "--since HEAD did not read the committed version"
grep -q 'var SPEC_SINCE={"label": "HEAD"' "${tmp}"/g/*-reader.html || fail "--since HEAD embedded nothing"
echo "PASS: --since builds, titles name the document, toast is a live region"

skip() { echo "SKIP: reader_since browser half NOT RUN — $1; the marks themselves are untested here" >&2; exit 0; }
command -v node >/dev/null 2>&1 || skip "no node"
node -e "require('playwright').chromium.launch().then(b => b.close())" >/dev/null 2>&1 || skip "no playwright/chromium"
run --input "${tmp}/prev.md" --output-dir "${tmp}/s" --since "${tmp}/prev.md" --no-markdown --name Yourproject >/dev/null 2>&1
out=$(node - "${html}" "$(ls "${tmp}"/s/*-reader.html)" <<'JS' 2>&1
const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage();const r=[];
for(const f of process.argv.slice(2)){await p.goto('file://'+f);
  r.push(await p.evaluate(()=>({chg:[...document.querySelectorAll('.chg')].map(e=>e.firstChild.textContent.trim()),
    secNew:[...document.querySelectorAll('.sec-new')].map(e=>e.id),secChg:[...document.querySelectorAll('.sec-chg')].map(e=>e.id)})));}
// #698: a block note's field is labelled by its own label.
await p.goto('file://'+process.argv[2]);await p.click('.bn-btn');
r.push(await p.evaluate(()=>{const t=document.querySelector('.bnote textarea');return t.labels.length;}));
// A block note sits inside the serif body: it must not take the body's weight (reported three times).
r.push(await p.evaluate(()=>{const w=s=>getComputedStyle(document.querySelector(s)).fontWeight;
  return w('.bnote .note-ta')===w('.note:not(.bnote) .note-ta')&&w('.bnote .note-ta')==='400';}));
// A change mark beside a list item is a bar, not a dot that reads as a second bullet.
r.push(await p.evaluate(()=>{const c=getComputedStyle(document.querySelector('li.chg'),'::before');
  return parseFloat(c.height)>parseFloat(c.width)*2;}));
console.log(JSON.stringify(r));await b.close();})();
JS
)
want='[{"chg":["The page while you write. Five marks can appear.","A new item.","Notes with a To do."],"secNew":["s-spec-3"],"secChg":["s-spec-1"]},{"chg":[],"secNew":[],"secChg":[]},1,true,true]'
[[ "${out}" == "${want}" ]] || fail "marks differ: got ${out}, want ${want}"
echo "PASS: --since marks exactly the new and changed blocks, none against its own source; block notes are labelled"
