#!/usr/bin/env bash
# create_reader_test.sh — the reader's two round-trip properties.
#
# Both defects this covers were found downstream, on a vendored copy (#219): the
# reseeding path asked for a `notes.json` that nothing produces, and a title that
# strips to nothing named the export `-spec-notes-<date>.md`. Neither is visible
# from generating a reader and looking at it — they only show on the way back in.
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
READER="${SCRIPT_DIR}/../skills/init/assets/scripts/create_reader.py"
[[ -f "${READER}" ]] || { echo "FAIL: create_reader.py not found" >&2; exit 1; }
# The skill documents `uv run --with markdown python3` for exactly this reason:
# `markdown` is not a project dependency. Falling straight to SKIP would leave a
# test that never runs anywhere, which is the inert-gate failure this repo keeps
# finding in other people's checks.
if python3 -c "import markdown" 2>/dev/null; then
    PY=(python3)
elif command -v uv >/dev/null 2>&1; then
    PY=(uv run --quiet --with markdown python3)
else
    # CI sets CI=true and installs markdown: a skip there is a reader nobody tested.
    [[ -n "${CI:-}" ]] && { echo "FAIL: no markdown in CI; the reader would go untested" >&2; exit 1; }
    echo "SKIP: no python3 with markdown, and no uv to supply it" >&2; exit 0
fi

# The directory is the "repo" the output names carry; mktemp's own is not a git
# repo, so its name is what create_reader falls back to.
base=$(mktemp -d)
tmp="${base}/yourproject"
mkdir -p "${tmp}"
trap 'rm -rf "${base}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
# Pin the clock (read as UTC) so the `<YYYY-MM-DD-HHMM>` stamp in every name is known.
export SOURCE_DATE_EPOCH=1760462100
today=$(python3 -c 'import sys,time; print(time.strftime("%Y-%m-%d-%H%M", time.gmtime(int(sys.argv[1]))))' "${SOURCE_DATE_EPOCH}")
SPEC_HTML="${tmp}/status/yourproject-spec-v1-${today}-reader.html"
SPEC_MD="${tmp}/status/yourproject-spec-v1-${today}-annotated.md"

mkdir -p "${tmp}/status"
cat > "${tmp}/status/specification.md" <<'EOF'
# Widget Overhaul

Intro prose.

## Problem

The widget is bad.

## Success criteria

The widget is good.
EOF

run_reader() { (cd "${tmp}" && "${PY[@]}" "${READER}" "$@" 2>&1); }

# --- 0: the GitHub copy never overwrites an input (#632) ---
mkdir -p "${tmp}/clash"
printf '# Clash\n\n## 1. A\n\nbody\n' > "${tmp}/clash/x.md"
out=$(run_reader --input clash/x.md --output clash/x.html 2>&1) && fail "--output x.html over input x.md was accepted"
grep -q "refusing to overwrite" <<<"${out}" || fail "the collision was not explained: ${out}"
grep -q '^# Clash' "${tmp}/clash/x.md" || fail "the input was overwritten"
run_reader --input clash/x.md --output clash/x.html --no-markdown >/dev/null || fail "--no-markdown should avoid the collision"


# --- 0a: pictures in the GitHub copy — code is left alone, reference-style ones are copied (#632) ---
mkdir -p "${tmp}/pic/shots"
printf 'png1' > "${tmp}/pic/shots/s01.svg"; printf 'png2' > "${tmp}/pic/shots/s02.svg"
cat > "${tmp}/pic/doc.md" <<'MD'
# Pics

## 1. Shots

Inline ![One](shots/s01.svg) and a span `![Span](shots/s01.svg)` here.

![Two][two]

[two]: shots/s02.svg

```md
![Fenced](shots/s01.svg)
<img src="shots/s01.svg">
[two]: shots/s01.svg
```
MD
# Edge cases: escaped backticks, inline "fences", spans across paragraphs and code-span defs.
mkdir -p "${tmp}/pic2/shots"
printf 'a' > "${tmp}/pic2/shots/real.svg"; printf 'b' > "${tmp}/pic2/shots/example.svg"
cat > "${tmp}/pic2/doc.md" <<'MD'
# E

## 1. Edge

\` ![Esc](shots/real.svg) \`

```example```

![Inl](shots/real.svg)

`first

![Para](shots/real.svg)

last`

- `item
- ![Item](shots/real.svg)
- end`

`quote
> ![Quote](shots/real.svg)
> end`

![Shot][shot]

`example
[shot]: shots/example.svg
end`

[shot]: shots/real.svg
MD
run_reader --input pic2/doc.md --output-dir pic2/out >/dev/null || fail "edge-case picture run failed"
e_md=$(ls "${tmp}"/pic2/out/*-reader.md)
[[ $(grep -c '!\[\(Inl\|Para\|Esc\|Item\|Quote\)\](.*-img/' "${e_md}") -eq 5 ]] || fail "an image after an escaped backtick, an inline fence or across paragraphs was not rewritten"
grep -q '^\[shot\]: shots/example.svg$' "${e_md}" || fail "a reference definition inside a code span was rewritten"
grep -q '^\[shot\]: .*-img/' "${e_md}" || fail "the real reference definition was not rewritten"
out=$(run_reader --input pic/doc.md --output-dir pic/out) || fail "picture run failed: ${out}"
pic_md=$(ls "${tmp}"/pic/out/*-reader.md)
grep -q '^!\[Fenced\](shots/s01.svg)$' "${pic_md}" || fail "a fenced image example was rewritten"
grep -q '^<img src="shots/s01.svg">$' "${pic_md}" || fail "a fenced <img> example was rewritten"
grep -q '`!\[Span\](shots/s01.svg)`' "${pic_md}" || fail "an inline-code image example was rewritten"
grep -q '^\[two\]: shots/s01.svg$' "${pic_md}" || fail "a fenced reference definition was rewritten"
grep -q '^\[two\]: .*-img/[0-9][0-9]-' "${pic_md}" || fail "the reference-style image was not rewritten"
grep -q '^Inline !\[One\](.*-img/' "${pic_md}" || fail "the inline image was not rewritten"
[[ $(ls "${tmp}"/pic/out/*-img | wc -l) -eq 2 ]] || fail "expected exactly the two real pictures copied"
# --- 0b: the baked copy's own name and every discovered source are protected ---
mkdir -p "${tmp}/bk/status"
printf '# Bk\n\n## 1. A\n\nbody\n' > "${tmp}/bk/status/specification.md"
out=$(cd "${tmp}/bk" && "${PY[@]}" "${READER}" --output status/specification.html 2>&1) \
    && fail "auto-discovered source overwritten by the GitHub copy: ${out}"
grep -q "refusing to overwrite" <<<"${out}" || fail "discovered-source collision unexplained: ${out}"
grep -q '^# Bk' "${tmp}/bk/status/specification.md" || fail "the discovered source was overwritten"
(cd "${tmp}/bk" && "${PY[@]}" "${READER}" --output-dir status --name Bk >/dev/null 2>&1) || fail "bk seed run failed"
exp=$(ls "${tmp}"/bk/status/*-annotated.md | head -1)
rev=$(ls "${tmp}"/bk/status/*-reader.html | head -1); rev="${rev%-reader.html}-reviewed.md"
cp "${exp}" "${rev}"; echo sentinel >> "${rev}"
out=$(cd "${tmp}/bk" && "${PY[@]}" "${READER}" --bake --notes "${rev#"${tmp}/bk/"}" --output-dir status --name Bk 2>&1) \
    && fail "--bake overwrote the --notes file: ${out}"
grep -q sentinel "${rev}" || fail "the notes file was overwritten by --bake"

# --- 1: the reader and its export say what they are: repo, doc, version, date (#505) ---
echo "an older reader" > "${tmp}"/status/spec-reader.html
echo "a date-only reader" > "${tmp}"/status/yourproject-spec-v1-2026-01-02-reader.html
run_reader --input status/specification.md --output-dir status --name "Widget Overhaul" >/dev/null \
    || fail "generating a reader failed"
[[ -f "${SPEC_HTML}" && -f "${SPEC_MD}" ]] \
    || fail "outputs are not named <repo>-<doc>-v<N>-<YYYY-MM-DD-HHMM>: $(ls "${tmp}/status")"
grep -q "'yourproject-spec-v1-'+stamp()+'-notes'" "${SPEC_HTML}" \
    || fail "the export filename does not follow the reader's naming"
[[ ! -e "${tmp}"/status/spec-reader.html ]] || fail "the undated reader it supersedes was left behind"
[[ ! -e "${tmp}"/status/yourproject-spec-v1-2026-01-02-reader.html ]] \
    || fail "a date-only reader from before the HHMM stamp was left behind"

# --- 1a: --json names the written files, so a wrapper never guesses the name (#623) ---
json_out=$(cd "${tmp}" && "${PY[@]}" "${READER}" --input status/specification.md --output-dir status \
    --name "Widget Overhaul" --json 2>/dev/null) || fail "--json run failed"
json_html=$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["html"])' <<<"${json_out}") \
    || fail "--json did not print one JSON object on stdout: ${json_out}"
[[ "${json_html}" == "${SPEC_HTML}" || "${json_html}" == "status/$(basename "${SPEC_HTML}")" || "${json_html}" == */status/"$(basename "${SPEC_HTML}")" ]] \
    || fail "--json html path is not the written reader: ${json_html}"
echo "PASS: --json reports the reader's real path"

# --- 1b: two workspace specs built the same day get different names (#517) ---
for ws in alpha beta; do
    mkdir -p "${tmp}/ws/${ws}"; printf '# %s\n\n## Goal\n\nText.\n' "${ws}" > "${tmp}/ws/${ws}/spec.md"
done
# Each lands beside its own spec; the collision was in the Downloads folder both
# end up in, so it is the basenames that must differ.
(SOURCE_DATE_EPOCH=1760462100 run_reader --input ws/alpha/spec.md >/dev/null) \
    || fail "workspace reader alpha failed"
(SOURCE_DATE_EPOCH=1760462400 run_reader --input ws/beta/spec.md >/dev/null) \
    || fail "workspace reader beta failed"
names=$(find "${tmp}/ws" -name '*-reader.html' -exec basename {} \; | sort -u | wc -l)
[[ ${names} -eq 2 ]] || fail "two specs built the same day share a file name: $(find "${tmp}/ws" -name '*-reader.html')"
# ...and their notes must not share browser storage: every file:// page has one
# localStorage origin, so one workspace's notes came up in the other's reader.
ns_ws=$(find "${tmp}/ws" -name '*-reader.html' -exec grep -o "var NS = '[^']*'" {} \; | sort -u | wc -l)
[[ ${ns_ws} -eq 2 ]] || fail "two workspace specs share a note namespace"

# --- 1c: a bare <title> placeholder does not swallow the rest of the document (#517) ---
printf '# T\n\n## One\n\nContinue with <title> here.\n\nAfter <script>x</script> it.\n\n## Two\n\nStill visible.\n' \
    > "${tmp}/ws/tags.md"
run_reader --input ws/tags.md --output-dir tags >/dev/null || fail "a document with raw tags failed"
tags_html=$(find "${tmp}/tags" -name '*-reader.html' | head -1)
grep -q 'Continue with &lt;title> here' "${tags_html}" || fail "a bare <title> was not escaped"
grep -q 'After &lt;script>x&lt;/script> it' "${tags_html}" || fail "a bare <script> was not escaped"
grep -q 'Still visible' "${tags_html}" || fail "content after a raw tag is missing"

# --- 1d: a single document reads as one: flat contents, no repeated part band,
#     and its `**Key**: value` header lines stay one per line ---
grep -q 'class="toc-flat"' "${SPEC_HTML}" || fail "a single document's contents are nested under a part"
grep -q 'class="part-title"' "${SPEC_HTML}" && fail "a single document repeats its title in a part band"
printf '# H\n\n**Revision**: 2\n**Status**: draft\n\n## A\n\nText.\n' > "${tmp}/ws/fields.md"
run_reader --input ws/fields.md --output-dir fields >/dev/null || fail "a document with header fields failed"
grep -q '<strong>Revision</strong>: 2<br' "$(find "${tmp}/fields" -name '*-reader.html' | head -1)" \
    || fail "header field lines ran together into one sentence"

# --- 2: a title that strips to nothing still names a file ---
#     `--name "项目"` left file_slug as `-spec`, and the download as
#     `-spec-notes-<date>.md` — a dotfile-adjacent name on some systems and
#     meaningless on all of them.
#     The export is named for the repo now, but the title still keys the notes'
#     storage namespace, which has the same failure.
run_reader --input status/specification.md --output-dir status --name "项目" >/dev/null \
    || fail "generating a reader with a non-ASCII title failed"
grep -q "var NS = '-spec" "${SPEC_HTML}" \
    && fail "an empty slug still produces a leading-dash namespace"
grep -qE "var NS = 'doc-[0-9a-f]{8}-spec-v1:'" "${SPEC_HTML}" \
    || fail "an empty slug did not fall back to a usable stem"

# --- 2b: and two such titles do not share that stem ---
#     A fixed `doc` named every one of them the same, so two readers exported
#     the same filename and shared a localStorage namespace: one project's
#     notes came up under another project's headings.
first=$(grep -o "doc-[0-9a-f]\{8\}-spec-v1:" "${SPEC_HTML}" | head -1)
run_reader --input status/specification.md --output-dir status --name "項目乙" >/dev/null \
    || fail "generating a reader with a second non-ASCII title failed"
second=$(grep -o "doc-[0-9a-f]\{8\}-spec-v1:" "${SPEC_HTML}" | head -1)
[[ -n "${first}" && -n "${second}" ]] || fail "no fallback stem found in one of the readers"
[[ "${first}" != "${second}" ]] \
    || fail "two titles that strip to nothing still share a stem: ${first}"
# ...and the stem is stable, or the notes stored under it are lost on the next run.
run_reader --input status/specification.md --output-dir status --name "項目乙" >/dev/null
[[ "$(grep -o "doc-[0-9a-f]\{8\}-spec-v1:" "${SPEC_HTML}" | head -1)" == "${second}" ]] \
    || fail "the fallback stem changed between runs — the storage namespace would not survive"

# --- 3: seeding accepts what the page actually exports ---
#     buildExport() returns Markdown with the note data in a trailing
#     SPEC-NOTES-DATA comment. The instructions said to hand it back as
#     notes.json, which is a JSON decode error on the file the page produced.
domid=$(grep -o 'data-key="[^"]*"' "${SPEC_HTML}" | head -1 | sed 's/data-key="//; s/"//')
[[ -n "${domid}" ]] || fail "no annotatable section found in the generated reader"
cat > "${tmp}/status/returned-export.md" <<EOF
# Specification notes

_Exported 2026-08-25 · 1 note._

## Widget Overhaul

**Problem**  \`S1\`
> the note a reviewer wrote

<!-- SPEC-NOTES-DATA
{"${domid}": "the note a reviewer wrote"}
-->
EOF
out=$(run_reader --input status/specification.md --output-dir status \
        --name "Widget Overhaul" --notes status/returned-export.md)
grep -q "seeding from" <<<"${out}" || fail "the returned export was not read as a seed: ${out}"
grep -q "the note a reviewer wrote" "${SPEC_MD}" \
    || fail "the seeded note did not reach the annotated Markdown"
grep -q "the note a reviewer wrote" "${SPEC_HTML}" \
    || fail "the seeded note did not reach the HTML reader"

# --- 4: a plain JSON object still seeds, and a bad file is reported ---
printf '{"%s": "from plain json"}\n' "${domid}" > "${tmp}/status/notes.json"
out=$(run_reader --input status/specification.md --output-dir status --name "Widget Overhaul")
grep -q "seeding from" <<<"${out}" || fail "notes.json is still the default seed: ${out}"
grep -q "from plain json" "${SPEC_MD}" || fail "the JSON seed did not apply"

printf 'just prose, no notes anywhere\n' > "${tmp}/status/notes.json"
out=$(run_reader --input status/specification.md --output-dir status --name "Widget Overhaul")
grep -q "could not read" <<<"${out}" || fail "an unreadable seed file should be reported: ${out}"
grep -q "✓" <<<"${out}" || fail "an unreadable seed should not stop the reader being written: ${out}"

# --- 6: a note that quotes the export marker still round-trips ---
#     The block was matched as `{.*?}` up to a `-->`, so a note containing one
#     ended the object early; the truncated JSON read as unparseable and the
#     reviewer's notes were dropped on the way back in.
cat > "${tmp}/status/marker-export.md" <<EOF
# Specification notes

<!-- SPEC-NOTES-DATA
{"${domid}": "the block ends at } --> or so I assumed", "x": "second note"}
-->
EOF
out=$(run_reader --input status/specification.md --output-dir status \
        --name "Widget Overhaul" --notes status/marker-export.md)
grep -q "seeding from" <<<"${out}" || fail "a note quoting the marker broke the seed: ${out}"
grep -q "or so I assumed" "${SPEC_MD}" \
    || fail "the note quoting the marker did not reach the annotated Markdown"

# --- 6b: a note that quotes the export MARKER still round-trips ---
#     Selection ran FORWARD from the first marker, and the first one in an
#     export is inside the reviewer's own prose — the note is embedded verbatim
#     above the data block. Decoding there failed, the export was rejected whole,
#     and the reader was regenerated without the notes it had just been handed.
cat > "${tmp}/status/quoted-marker.md" <<EOF
# Specification notes

**Problem**  \`S1\`
> I went looking for the <!-- SPEC-NOTES-DATA block

<!-- SPEC-NOTES-DATA
{"${domid}": "I went looking for the <!-- SPEC-NOTES-DATA block"}
-->
EOF
out=$(run_reader --input status/specification.md --output-dir status \
        --name "Widget Overhaul" --notes status/quoted-marker.md)
grep -q "seeding from" <<<"${out}" || fail "a note quoting the marker broke the seed: ${out}"
grep -q "went looking for" "${SPEC_MD}" \
    || fail "the note quoting the marker did not survive the round trip"
# The page's own Import button parses the same file with its own scanner, and it
# had the same defect — a plain lastIndexOf lands inside that note's JSON string.
grep -q "SPEC-NOTES-DATA/gm" "${SPEC_HTML}" \
    || fail "the in-page importer does not anchor the marker to a line start"

# --- 7: a note that is not text is reported, not raised ---
printf '{"%s": {"nested": 1}}\n' "${domid}" > "${tmp}/status/bad-types.json"
out=$(run_reader --input status/specification.md --output-dir status \
        --name "Widget Overhaul" --notes status/bad-types.json)
grep -q "Traceback" <<<"${out}" && fail "a non-string note value must not raise: ${out}"
grep -q "must be strings" <<<"${out}" || fail "a non-string note value should be named: ${out}"

# --- 8: an unreadable seed that is also the output is refused, not overwritten ---
#     `spec-annotated.md` carries no SPEC-NOTES-DATA block, so pointing --notes
#     at it always fails to parse — and continuing rewrote the very file whose
#     notes could not be read.
printf 'notes a reviewer typed straight into the annotated file\n' \
    > "${SPEC_MD}"
out=$(run_reader --input status/specification.md --output-dir status \
        --name "Widget Overhaul" --notes "${SPEC_MD#"${tmp}/"}"); rc=$?
[[ ${rc} -ne 0 ]] || fail "overwriting an unreadable seed with this run's own output must fail"
grep -q "refusing to overwrite" <<<"${out}" || fail "the refusal should say why: ${out}"
grep -q "reviewer typed straight" "${SPEC_MD}" \
    || fail "the file that could not be read was overwritten anyway"

# --- 5: --notes pointing at nothing is an error, not a silent empty seed ---
out=$(run_reader --input status/specification.md --output-dir status --notes status/nope.md); rc=$?
[[ ${rc} -ne 0 ]] || fail "--notes with a missing file should fail loudly"

# --- 6: the export names the revision it annotates (#468) ---
#     No `**Revision**` line (the spec above) keeps the old name; one adds -r<N>.
run_reader --input status/specification.md --output-dir status --name "Widget Overhaul" >/dev/null \
    || fail "regenerating the reader failed"
grep -q "'yourproject-spec-v1-'+stamp()+'-notes'" "${SPEC_HTML}" \
    || fail "a spec with no Revision header should be named version 1"
perl -0pi -e 's/^Intro prose\.$/**Revision**: 3\n\nIntro prose./m' "${tmp}/status/specification.md"
run_reader --input status/specification.md --output-dir status --name "Widget Overhaul" >/dev/null \
    || fail "generating a revisioned reader failed"
V3_HTML="${tmp}/status/yourproject-spec-v3-${today}-reader.html"
[[ -f "${V3_HTML}" ]] || fail "the reader filename does not carry the spec's revision: $(ls "${tmp}/status")"
[[ ! -e "${SPEC_HTML}" ]] || fail "the v1 reader was left beside the v3 one"
grep -q "var NS = '[^']*-spec-v3:'" "${V3_HTML}" \
    || fail "revision 3 reuses an earlier revision's note namespace — applied notes come back"
grep -q "'yourproject-spec-v3-'+stamp()+'-notes'" "${V3_HTML}" \
    || fail "the export filename does not carry the spec's revision"
grep -q '<meta name="arsenal-source-sha256" content="[0-9a-f]\{64\}">' "${V3_HTML}" \
    || fail "the reader does not record the digest of the source it rendered"
perl -0pi -e 's/^\*\*Revision\*\*: 3\n[^\n]*\n//m' "${tmp}/status/specification.md"
run_reader --input status/specification.md --output-dir status --name "Widget Overhaul" >/dev/null \
    || fail "regenerating the unrevisioned reader failed"

# --- 10a: a clip in a screens review plays in place, and the GitHub copy links it ---
#     `![what moves](shots/x.webm)` is written like a picture; the page shows a muted,
#     looping <video> with controls, embedded so it travels with the HTML.
mkdir -p "${tmp}/clips/shots"
printf 'not really webm' > "${tmp}/clips/shots/s01.webm"
printf '# Clips\n\n## S01 · Open\n\nThe panel opens.\n\n![panel opening](shots/s01.webm)\n' > "${tmp}/clips/screens.md"
run_reader --input clips/screens.md --output-dir clips --name Clips >/dev/null || fail "a screens reader with a clip failed"
CLIP_HTML="${tmp}/clips/yourproject-screens-v1-${today}-reader.html"
grep -q '<video class="clip" src="data:video/webm;base64,[^"]*" aria-label="panel opening"' "${CLIP_HTML}" \
    || fail "the clip was not embedded as a <video>"
grep -q '<video class="clip"[^>]* muted loop playsinline controls' "${CLIP_HTML}" || fail "the clip lost muted/loop/controls"
grep -q 'prefers-reduced-motion' "${CLIP_HTML}" || fail "the page starts clips even under reduced motion"
grep -q '\[▶ panel opening\](yourproject-screens-v1-[^)]*-img/[^)]*\.webm)' "${CLIP_HTML%.html}.md" \
    || fail "the GitHub copy does not link the clip: $(grep -n webm "${CLIP_HTML%.html}.md")"

# --- 10: a screens review: pictures inline, notes bake, a wrong export is refused ---
#     The page is opened from Downloads or a phone, where `shots/s01.png` resolves
#     to nothing, so the picture has to travel inside the HTML.
mkdir -p "${tmp}/screens/shots"
python3 -c 'import base64,sys; open(sys.argv[1],"wb").write(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))' "${tmp}/screens/shots/s01.png"
printf '# Demo\n\n## S01 · Start\n\nThe first screen.\n\n![start](shots/s01.png)\n' > "${tmp}/screens/screens.md"
run_reader --input screens/screens.md --output-dir screens --name Demo >/dev/null || fail "a screens reader failed"
SCR_HTML="${tmp}/screens/yourproject-screens-v1-${today}-reader.html"
[[ -f "${SCR_HTML}" ]] || fail "screens.md is not named as a screens doc: $(ls "${tmp}/screens")"
grep -q 'src="data:image/png;base64,' "${SCR_HTML}" || fail "the screenshot was not inlined as a data: URI"
skey=$(grep -o 'data-key="[^"]*"' "${SCR_HTML}" | sed -n 2p | sed 's/data-key="//; s/"//')
printf '<!-- SPEC-NOTES-DOC yourproject-screens-v1 -->\n<!-- SPEC-NOTES-DATA\n{"%s": "make the hint a full line"}\n-->\n' "${skey}" \
    > "${tmp}/screens/notes.md"
sed 's/yourproject-screens-v1/yourproject-spec-v4/' "${tmp}/screens/notes.md" > "${tmp}/screens/other.md"
out=$(run_reader --input screens/screens.md --output-dir screens --notes screens/other.md); rc=$?
[[ ${rc} -eq 2 ]] || fail "an export from another document seeded this one: ${out}"
out=$(run_reader --input screens/screens.md --output-dir screens --bake); rc=$?
[[ ${rc} -eq 2 ]] || fail "--bake without --notes should be refused: ${out}"
out=$(run_reader --input screens/screens.md --output-dir screens --name Demo --notes screens/notes.md --bake) \
    || fail "baking the returned notes failed: ${out}"
BAKED_HTML="${tmp}/screens/yourproject-screens-v1-${today}-reviewed.html"
[[ -f "${BAKED_HTML}" ]] || fail "--bake wrote no -reviewed.html: $(ls "${tmp}/screens")"
grep -q 'var BAKED = true;' "${BAKED_HTML}" || fail "the reviewed copy is still editable"
grep -q 'make the hint a full line' "${BAKED_HTML}" || fail "the reviewed copy lost the returned note"
run_reader --input screens/screens.md --output-dir screens --name Demo >/dev/null || fail "rebuilding after a bake failed"
[[ -f "${BAKED_HTML}" ]] || fail "a rebuild removed the reviewed copy"
grep -q 'redact' <<<"${out}" && fail "a clean note was flagged as personal data: ${out}"
sed 's#make the hint a full line#ask me@example.com, see /home/someone/x#' "${tmp}/screens/notes.md" > "${tmp}/screens/pii.md"
out=$(run_reader --input screens/screens.md --output-dir screens --name Demo --notes screens/pii.md --bake)
grep -q "me@example.com.*redact" <<<"${out}" || fail "--bake did not warn on an email in a note: ${out}"
grep -q "/home/someone.*redact" <<<"${out}" || fail "--bake did not warn on a home path in a note: ${out}"
# The GitHub copy (#630): the HTML shows as source on GitHub, so every run writes a
# Markdown copy with the pictures as files and each note as an alert.
SCR_MD="${SCR_HTML%.html}.md"
SCR_IMG="${tmp}/screens/yourproject-screens-v1-${today}-img"
[[ -f "${SCR_MD}" ]] || fail "a reader wrote no -reader.md: $(ls "${tmp}/screens")"
pic=$(ls "${SCR_IMG}" 2>/dev/null | head -1)
[[ -n "${pic}" ]] || fail "the screenshot was not written to ${SCR_IMG##*/}/"
grep -qF "![start](${SCR_IMG##*/}/${pic})" "${SCR_MD}" || fail "the -reader.md does not link its picture: $(cat "${SCR_MD}")"
grep -q 'data:' "${SCR_MD}" && fail "the -reader.md carries a data: URI"
grep -q '\[!NOTE\]' "${SCR_MD}" && fail "a reader without notes shows notes"
skey=$(grep -o 'data-key="[^"]*"' "${SCR_HTML}" | sed -n 1p | sed 's/data-key="//; s/"//')
printf '<!-- SPEC-NOTES-DOC yourproject-screens-v1 -->\n<!-- SPEC-NOTES-DATA\n{"%s": "make the hint\\na full line", "%s~b1": "too wordy", "%s~b1~q": "The first screen."}\n-->\n' \
    "${skey}" "${skey}" "${skey}" > "${tmp}/screens/both.md"
run_reader --input screens/screens.md --output-dir screens --name Demo --notes screens/both.md --bake >/dev/null \
    || fail "baking section and anchored notes failed"
BAKED_MD="${BAKED_HTML%.html}.md"
[[ -f "${BAKED_MD}" ]] || fail "--bake wrote no -reviewed.md: $(ls "${tmp}/screens")"
grep -qF '> **Review note** · S01 · Start' "${BAKED_MD}" || fail "the section note is not under its section: $(cat "${BAKED_MD}")"
grep -qF '> a full line' "${BAKED_MD}" || fail "a multi-line note lost its second line"
grep -qF '> **Review note** on _“The first screen.”_' "${BAKED_MD}" || fail "the anchored note lost its quote"
[[ $(grep -c '^> \[!NOTE\]' "${BAKED_MD}") -eq 2 ]] || fail "the -reviewed.md does not hold exactly two notes"
rm -f "${tmp}/screens/"*-reviewed.* "${SCR_MD}"; rm -rf "${SCR_IMG}"
run_reader --input screens/screens.md --output-dir screens --name Demo --no-markdown >/dev/null \
    || fail "--no-markdown failed"
[[ -e "${SCR_MD}" || -e "${SCR_IMG}" ]] && fail "--no-markdown still wrote the GitHub copy"
grep -q 'class="fab"' "${SCR_HTML}" && fail "the floating buttons are back"
grep -q 'id="btn-import"' "${SCR_HTML}" || fail "Import is missing from the top bar"

# --- 0b: two html outputs sharing one picture folder are refused (#688) ---
mkdir -p "${tmp}/dup"
printf '# Dup\n\n## 1. A\n\nbody\n' > "${tmp}/dup/d.md"
run_reader --input dup/d.md --output dup/x-reader.html >/dev/null || fail "the first reader of a stem failed"
out=$(run_reader --input dup/d.md --output dup/x.html); rc=$?
[[ ${rc} -ne 0 ]] || fail "x.html beside x-reader.html (both x-img/) was accepted: ${out}"
grep -q "x-img/" <<<"${out}" || fail "the picture-folder collision was not explained: ${out}"
# A baked x.html (title says reviewed, no pictures, so no x-reviewed-img/) is no clash.
mkdir -p "${tmp}/dup2"
printf '<!-- SPEC-NOTES-DATA\n{}\n-->\n' > "${tmp}/dup2/n.md"
run_reader --input dup/d.md --output dup2/x.html --notes dup2/n.md --bake >/dev/null || fail "baking x.html failed"
out=$(run_reader --input dup/d.md --output dup2/x-reader.html) || fail "x-reader.html beside a baked x.html was refused: ${out}"
# An unrelated x-reviewed-img/ doesn't hide a plain x.html that does take x-img/.
mkdir -p "${tmp}/dup3/x-reviewed-img"
run_reader --input dup/d.md --output dup3/x.html >/dev/null || fail "plain x.html failed"
out=$(run_reader --input dup/d.md --output dup3/x-reader.html); rc=$?
[[ ${rc} -ne 0 ]] || fail "x-reader.html beside a plain x.html was accepted: ${out}"

# A `.htm` output takes part in the collision check too.
mkdir -p "${tmp}/dup4"
run_reader --input dup/d.md --output dup4/x.htm >/dev/null || fail "plain x.htm failed"
out=$(run_reader --input dup/d.md --output dup4/x-reader.html); rc=$?
[[ ${rc} -ne 0 ]] || fail "x-reader.html beside x.htm (both x-img/) was accepted: ${out}"

# --- 0b2: a picture the document reads is never overwritten by an output of the same name ---
mkdir -p "${tmp}/keep/x-img"
printf '<svg>mine</svg>\n' > "${tmp}/keep/x-img/01-1-shots.svg"
printf '# K\n\n## 1. Shots\n\n![a](x-img/01-1-shots.svg)\n' > "${tmp}/keep/k.md"
out=$(run_reader --input keep/k.md --output keep/x-reader.html) || fail "a document picture inside the output's image dir failed the run: ${out}"
grep -q 'mine' "${tmp}/keep/x-img/01-1-shots.svg" || fail "the input picture was overwritten by an output"
[[ -f "${tmp}/keep/x-img/02-1-shots.svg" ]] || fail "the copy did not take a free name beside the input picture"
# Two document pictures: the first copy must not take the second input's name.
mkdir -p "${tmp}/keep2/x-img"
printf '<svg>one</svg>\n' > "${tmp}/keep2/x-img/01-1-shots.svg"
printf '<svg>two</svg>\n' > "${tmp}/keep2/x-img/02-1-shots.svg"
printf '# K\n\n## 1. Shots\n\n![a](x-img/01-1-shots.svg)\n![b](x-img/02-1-shots.svg)\n' > "${tmp}/keep2/k.md"
out=$(run_reader --input keep2/k.md --output keep2/x-reader.html) || fail "two document pictures failed the run: ${out}"
grep -q 'one' "${tmp}/keep2/x-img/01-1-shots.svg" || fail "the first input picture was overwritten"
grep -q 'two' "${tmp}/keep2/x-img/02-1-shots.svg" || fail "the second input picture was overwritten by the first copy"
# The second picture linked through a symlink alias: its target is still reserved.
mkdir -p "${tmp}/keep3/x-img"
printf '<svg>one</svg>\n' > "${tmp}/keep3/x-img/01-1-shots.svg"
printf '<svg>two</svg>\n' > "${tmp}/keep3/x-img/02-1-shots.svg"
ln -s x-img/02-1-shots.svg "${tmp}/keep3/alias.svg"
printf '# K\n\n## 1. Shots\n\n![a](x-img/01-1-shots.svg)\n![b](alias.svg)\n' > "${tmp}/keep3/k.md"
out=$(run_reader --input keep3/k.md --output keep3/x-reader.html) || fail "a symlinked document picture failed the run: ${out}"
grep -q 'two' "${tmp}/keep3/x-img/02-1-shots.svg" || fail "a picture linked through a symlink was overwritten"
# A later section reaching it through a reference-style definition.
mkdir -p "${tmp}/keep4/x-img"
printf '<svg>one</svg>\n' > "${tmp}/keep4/x-img/01-1-shots.svg"
printf '<svg>two</svg>\n' > "${tmp}/keep4/x-img/02-1-shots.svg"
ln -s x-img/02-1-shots.svg "${tmp}/keep4/alias.svg"
printf '# K\n\n## 1. Shots\n\n![a](x-img/01-1-shots.svg)\n\n## 2. More\n\n![b][second]\n\n[second]: alias.svg\n' > "${tmp}/keep4/k.md"
out=$(run_reader --input keep4/k.md --output keep4/x-reader.html) || fail "a reference-style document picture failed the run: ${out}"
grep -q 'two' "${tmp}/keep4/x-img/02-1-shots.svg" || fail "a later section's reference-style picture was overwritten"

# --- 0c: a rebake warns about legacy reviewed pictures in <stem>-img/, never deletes (#687) ---
mkdir -p "${tmp}/leg/leg-img"
printf '# Leg\n\n## 1. A\n\nbody\n' > "${tmp}/leg/l.md"
printf 'x' > "${tmp}/leg/leg-img/01-old.png"
printf 'x' > "${tmp}/leg/leg-img/02-kept.png"
printf '![a](leg-img/01-old.png)\n![b](leg-img/02-kept.png)\n' > "${tmp}/leg/leg-reviewed.md"
printf '![b](leg-img/02-kept.png)\n' > "${tmp}/leg/leg-reader.md"
printf '<!-- SPEC-NOTES-DATA\n{}\n-->\n' > "${tmp}/leg/n.md"
out=$(run_reader --input leg/l.md --output leg/leg-reviewed.html --notes leg/n.md --bake) || fail "legacy rebake failed: ${out}"
grep -q "1 legacy reviewed picture.*leg-img" <<<"${out}" || fail "no legacy-picture warning: ${out}"
[[ -f "${tmp}/leg/leg-img/01-old.png" ]] || fail "the legacy picture was deleted"

# --- 9: ```drawspec fences render to inline SVG (#466) ---
#     A fake drawspec via ARSENAL_DRAWSPEC, so none of this needs the network.
#     It logs every call, fails `validate` on a document containing BROKEN, and
#     renders a marked SVG.
fake="${tmp}/fake-drawspec"
calls="${tmp}/drawspec-calls.log"
cat > "${fake}" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "${calls}"
doc=\$(cat)
case "\$1" in
  validate) if grep -q BROKEN <<<"\${doc}"; then echo "/nodes/0/text: fake violation" >&2; exit 1; fi
            echo "- : a valid flow document" ;;
  render) echo '<svg xmlns="http://www.w3.org/2000/svg" data-fake="drawspec"><text>drawn</text></svg>' ;;
  *) exit 2 ;;
esac
EOF
chmod +x "${fake}"
: > "${calls}"

#     A document with no fence never runs drawspec — it must not become a
#     dependency of every reader.
ARSENAL_DRAWSPEC="${fake}" run_reader --input status/specification.md --output-dir status \
    --name "Widget Overhaul" >/dev/null || fail "a fence-free document failed with drawspec configured"
[[ ! -s "${calls}" ]] || fail "a document with no drawspec fence invoked drawspec: $(cat "${calls}")"
ARSENAL_DRAWSPEC="${tmp}/no-such-drawspec" run_reader --input status/specification.md \
    --output-dir status --name "Widget Overhaul" >/dev/null \
    || fail "a fence-free document needed a runnable drawspec"

mkdir -p "${tmp}/diagrams"
cat > "${tmp}/diagrams/plan.md" <<'EOF'
# Diagram Plan

## Flow

Before the picture.

```drawspec
{"version": 1, "kind": "flow", "nodes": [{"id": "a", "text": "A step"}]}
```

After the picture.

## Code

```json
{"not": "a diagram"}
```
EOF
out=$(ARSENAL_DRAWSPEC="${fake}" run_reader --input diagrams/plan.md --output-dir diagrams --name demo) \
    || fail "a document with a valid drawspec fence failed: ${out}"
html="${tmp}/diagrams/yourproject-plan-v1-${today}-reader.html"
grep -q '<figure class="drawspec"><svg xmlns="http://www.w3.org/2000/svg" data-fake="drawspec">' "${html}" \
    || fail "the drawspec fence was not rendered to inline SVG"
grep -q 'DRAWSPEC-FIGURE' "${html}" && fail "a drawspec placeholder leaked into the reader"
grep -qE '^!\[diagram\]\(yourproject-plan-v1-[0-9-]+-img/01-flow-diagram\.svg\)$' "${html%.html}.md" \
    || fail "the -reader.md does not link the diagram as an SVG file: $(cat "${html%.html}.md")"
grep -q 'data-fake="drawspec"' "${tmp}/diagrams/"*-img/01-flow-diagram.svg || fail "the diagram SVG file is not the render"
grep -q '&quot;kind&quot;: &quot;flow&quot;' "${html}" \
    && fail "the drawspec source was shown as code instead of drawn"
grep -q '<code class="language-json">' "${html}" || fail "an ordinary JSON fence stopped rendering as code"
grep -q '^validate -$' "${calls}" || fail "drawspec validate was not run before render: $(cat "${calls}")"
[[ "$(head -1 "${calls}")" == "validate -" ]] || fail "render ran before validate: $(cat "${calls}")"
grep -q '^```drawspec$' "${tmp}/diagrams/yourproject-plan-v1-${today}-annotated.md" \
    || fail "the annotated Markdown lost the drawspec source"

#     A diagram drawspec refuses fails the run, names the block, and writes nothing.
rm -f "${html}"
perl -pi -e 's/"A step"/"BROKEN step"/' "${tmp}/diagrams/plan.md"
out=$(ARSENAL_DRAWSPEC="${fake}" run_reader --input diagrams/plan.md --output-dir diagrams --name demo); rc=$?
[[ ${rc} -ne 0 ]] || fail "an invalid drawspec diagram did not fail the build"
grep -q "diagrams/plan.md § Flow, drawspec block 1" <<<"${out}" || fail "the failure does not name the block: ${out}"
grep -q "fake violation" <<<"${out}" || fail "drawspec's own message was not passed on: ${out}"
[[ ! -f "${html}" ]] || fail "a reader was written despite the broken diagram"

#     No runnable drawspec and a fence to draw: a loud failure, not a dropped picture.
out=$(ARSENAL_DRAWSPEC="${tmp}/no-such-drawspec" run_reader --input diagrams/plan.md \
        --output-dir diagrams --name demo); rc=$?
[[ ${rc} -ne 0 ]] || fail "a drawspec fence with no drawspec to run did not fail"
grep -q "ARSENAL_DRAWSPEC" <<<"${out}" || fail "the missing-drawspec failure does not say what to set: ${out}"
echo "PASS: drawspec fences render, validate first, fail loudly, and cost fence-free documents nothing"

#     One real render, when drawspec can be had here (PATH, or uvx and a network).
if command -v drawspec >/dev/null 2>&1 || { command -v uvx >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 && \
        timeout 180 uvx --quiet --from 'drawspec>=0.2,<0.3' drawspec --version \
        >/dev/null 2>&1; }; then
    perl -pi -e 's/"BROKEN step"/"A step"/' "${tmp}/diagrams/plan.md"
    out=$(cd "${tmp}" && env -u ARSENAL_DRAWSPEC "${PY[@]}" "${READER}" --input "${tmp}/diagrams/plan.md" \
            --output-dir "${tmp}/diagrams" --name demo 2>&1) || fail "a real drawspec render failed: ${out}"
    grep -q '<figure class="drawspec"><svg[^>]*viewBox=' "${html}" \
        || fail "the real drawspec render did not land in the reader"
    echo "PASS: a real drawspec render lands in the reader"
else
    echo "SKIP: real drawspec smoke — no drawspec on PATH and no uvx/network to fetch it" >&2
fi

echo "PASS: create_reader_test — all gates passed"

# --- a storage failure must not silence the unload warning ------------------
# `save()` sets `dirty` on the SUCCESS path only. When the first
# `localStorage.setItem` throws — a private window, blocked site data — the
# catch marked storage unusable and left `dirty` false, so `beforeunload` said
# nothing and the note the reviewer had just typed was lost on navigation. The
# one place their work exists is the one place that must not fail quietly.
reader_html="$(find "$tmp" -name '*reader*.html' | head -1)"
[ -n "$reader_html" ] || reader_html="$(find "$tmp" -name 'spec-reader.html' | head -1)"
if [ -n "$reader_html" ] && [ -f "$reader_html" ]; then
    grep -q "dirty=true;lsOK=false" "$reader_html" \
        || fail "a localStorage write failure leaves dirty false — the unload warning never fires"
    echo "PASS: a storage failure still arms the unload warning"

    # And a blocked download must not be reported as a saved backup: in the
    # no-storage mode the download IS the only copy, so clearing `dirty` after
    # it failed removes the last thing standing between the reviewer and losing
    # their notes.
    grep -q "var saved=download" "$reader_html" \
        || fail "the export handler ignores download()'s result"
    grep -q "Download blocked" "$reader_html" \
        || fail "a blocked download is not reported to the reviewer"
    echo "PASS: a blocked download is reported, not counted as a backup"
fi

# --- #477: a cleared note stays cleared, seeds survive blocked storage, and ---
#     Copy reports success only once a copy happened.
#     1. save() removed the key for an empty note, so on reload the loader saw
#        "never touched" and put the seeded note back over a deliberate clear.
#     2. The seed was applied inside the same try as the storage read, so a
#        throwing localStorage skipped it and the reader came up empty.
#     3. modal-copy set ok=true as soon as clipboard.writeText was *called*, so a
#        rejected write still toasted "Copied to clipboard".
run_reader --input status/specification.md --output-dir status --name "Widget Overhaul" >/dev/null \
    || fail "generating a reader for the #477 checks failed"
r477="${SPEC_HTML}"
grep -q "localStorage.removeItem(k)" "${r477}" \
    && fail "save() still removes the key for an empty note — a seeded note returns after a clear"
grep -q "if(v!=null){t.value=v;}" "${r477}" \
    || fail "the loader no longer lets a stored value override the seed"
grep -q "writeText(modalTa.value).then(function(){},function(){});ok=true" "${r477}" \
    && fail "modal-copy reports success before clipboard.writeText settles"
grep -q "p.then(function(){report(true);},function(){report(false);})" "${r477}" \
    || fail "modal-copy does not wait on the clipboard promise before reporting"
echo "PASS: #477 — the generated JS stores cleared notes, seeds first, and waits on the clipboard"
grep -q 'role="dialog" aria-modal="true"' "${r477}" || fail "#541: the notes modal has no dialog semantics"

if command -v node >/dev/null 2>&1; then
    key=$(grep -o 'class="note-ta" data-key="[^"]*"' "${r477}" | head -1 | sed 's/.*data-key="\([^"]*\)"/\1/')
    [[ -n "${key}" ]] || fail "no note key found in the generated reader"
    printf '# notes\n\n<!-- SPEC-NOTES-DATA\n{"%s": "seeded note"}\n-->\n' "${key}" > "${tmp}/status/seed-notes.md"
    run_reader --input status/specification.md --output-dir status --name "Widget Overhaul" \
        --notes status/seed-notes.md >/dev/null || fail "generating a seeded reader failed"
    cat > "${tmp}/harness.js" <<'JS'
// Minimal DOM stub: enough of document/window for the reader's script to run,
// so the three #477 behaviours are checked by executing them, not by grep.
const fs = require('fs');
const [, , file, key] = process.argv;
const html = fs.readFileSync(file, 'utf8');
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
const keys = [...html.matchAll(/class="note-ta" data-key="([^"]*)"/g)].map(m => m[1]);
function el() {
  return { value: '', textContent: '', style: {}, dataset: {}, h: {}, scrollHeight: 0,
    classList: (() => { const c = new Set();
      return { add: x => c.add(x), remove: x => c.delete(x), toggle() {}, contains: x => c.has(x) }; })(),
    addEventListener(t, f) { this.h[t] = f; }, click() { if (this.h.click) this.h.click({}); },
    select() {}, closest() { return null; }, querySelector() { return null; },
    appendChild() {}, insertBefore() {}, remove() {}, compareDocumentPosition() { return 4; },
    focus() { doc.activeElement = this; } };
}
let doc;
function boot(storage, clipboard, execResult, timers) {
  const byId = {}, toasts = [], win = {};
  const tas = keys.map(k => { const t = el(); t.dataset = { key: k, part: 'P', label: 'L' }; return t; });
  const document = {
    querySelectorAll: (q) => (/img/.test(q) ? [] : tas),
    getElementById(id) { if (!byId[id]) byId[id] = el(); return byId[id]; },
    execCommand: () => { if (execResult === 'throw') throw new Error('no'); return execResult; },
    createElement: el, body: { appendChild() {}, children: [el(), el()] },
  };
  doc = document;
  const window = { addEventListener(t, f) { win[t] = f; }, scrollTo() {} };
  const navigator = clipboard ? { clipboard } : {};
  // Debounced saves never fire on their own: blur, or a test's `timers` list, drives them.
  const setTimeoutStub = (f) => { if (timers) timers.push(f); return 0; };
  function FileReader() {}
  FileReader.prototype.readAsText = function (f) { this.result = f.text; this.onload(); };
  const toastEl = document.getElementById('toast');
  Object.defineProperty(toastEl, 'textContent', { set(v) { toasts.push(v); }, get() { return toasts[toasts.length - 1]; } });
  const src = scripts.join(';\n').replace(/\bvar SPEC_SEED_NOTES\b/, 'SPEC_SEED_NOTES');
  const fn = new Function('document', 'window', 'navigator', 'localStorage', 'setTimeout', 'clearTimeout',
    'confirm', 'FileReader', 'Blob', 'URL', 'SPEC_SEED_NOTES', src);
  fn(document, window, navigator, storage, setTimeoutStub, () => {}, () => true, FileReader, function () {},
     { createObjectURL() { return ''; }, revokeObjectURL() {} }, undefined);
  return { tas, byId, toasts, win, document, t: tas.find(t => t.dataset.key === key) };
}
function memStorage() {
  const m = new Map();
  return { getItem: k => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)),
           removeItem: k => m.delete(k), m };
}
const throwing = { getItem() { throw new Error('blocked'); }, setItem() { throw new Error('blocked'); },
                   removeItem() { throw new Error('blocked'); } };
const fails = [];
(async () => {
  // 1. clearing a seeded note survives a reload
  const store = memStorage();
  let a = boot(store, null, false);
  if (a.t.value !== 'seeded note') fails.push('seed not applied with working storage: ' + JSON.stringify(a.t.value));
  a.t.value = ''; a.t.h.blur();
  a = boot(store, null, false);
  if (a.t.value !== '') fails.push('a cleared seeded note came back after reload: ' + JSON.stringify(a.t.value));
  // 2. blocked storage still shows the seed
  const b = boot(throwing, null, false);
  if (b.t.value !== 'seeded note') fails.push('blocked storage dropped the seed: ' + JSON.stringify(b.t.value));
  // 3. copy: rejected clipboard + failed execCommand -> manual instruction
  const tick = () => new Promise(r => setImmediate(r));
  let c = boot(memStorage(), { writeText: () => Promise.reject(new Error('denied')) }, false);
  c.byId['modal-copy'].click(); await tick();
  if (c.toasts[c.toasts.length - 1] !== 'Select the text and copy')
    fails.push('a rejected clipboard write reported: ' + JSON.stringify(c.toasts));
  // ...and nothing claims success before the promise settles
  let resolve; c = boot(memStorage(), { writeText: () => new Promise(r => { resolve = r; }) }, false);
  c.byId['modal-copy'].click();
  if (c.toasts.includes('Copied to clipboard')) fails.push('copy reported success before writeText resolved');
  resolve(); await tick();
  if (c.toasts[c.toasts.length - 1] !== 'Copied to clipboard') fails.push('a fulfilled write did not report success');
  // legacy execCommand success, no clipboard API
  c = boot(memStorage(), null, true); c.byId['modal-copy'].click();
  if (c.toasts[c.toasts.length - 1] !== 'Copied to clipboard') fails.push('execCommand success not reported');
  // neither path available
  c = boot(memStorage(), null, 'throw'); c.byId['modal-copy'].click();
  if (c.toasts[c.toasts.length - 1] !== 'Select the text and copy') fails.push('no copy path did not show the manual instruction');

  // #541.1 an edit still inside the debounce is saved when the page goes away
  let timers = [], s541 = memStorage(), d = boot(s541, null, false, timers);
  d.t.value = 'typed then closed'; d.t.h.input();
  d.win.pagehide();
  if (!timers.length) fails.push('#541: input no longer debounces its save — the flush test proves nothing');
  if (![...s541.m.values()].includes('typed then closed'))
    fails.push('#541: an edit inside the 350 ms debounce was not saved on pagehide');
  // ...and with storage blocked, an edit inside the debounce still arms the unload warning
  d = boot(throwing, null, false, []);
  d.t.value = 'typed in a private window'; d.t.h.input();
  let warned = false; d.win.beforeunload({ preventDefault() { warned = true; } });
  if (!warned) fails.push('#541: closing within the debounce with storage blocked gave no unload warning');

  // #541.2 an imported section note whose section is gone is kept, and exports again
  d = boot(memStorage(), null, false);
  d.byId['file-import'].h.change({ target: { files: [{ text: JSON.stringify({ 'gone-section': 'orphan note' }) }], value: '' } });
  await tick();  // an import reads its files asynchronously (a .zip, pictures)
  if (d.toasts[d.toasts.length - 1] !== 'Imported 1 note')
    fails.push('#541: an imported note for a removed section was dropped: ' + JSON.stringify(d.toasts));
  d.byId['btn-export'].click(); await tick();  // export waits for the stored pictures to load
  if (!d.byId['modal-ta'].value.includes('"gone-section":"orphan note"'))
    fails.push('#541: an unplaced section note is missing from the next export');

  // #541.3 the notes modal takes focus, makes the page inert, and gives both back
  d = boot(memStorage(), null, false);
  d.t.value = 'a note'; d.document.activeElement = d.byId['btn-export'];
  d.byId['btn-export'].click(); await tick();
  if (d.document.activeElement !== d.byId['modal-copy']) fails.push('#541: focus did not move into the modal');
  if (!d.document.body.children.every(c => c.inert === true)) fails.push('#541: the page behind the modal is not inert');
  d.byId['modal'].h.keydown({ key: 'Escape' });
  if (d.document.activeElement !== d.byId['btn-export']) fails.push('#541: focus was not restored on close');
  if (d.document.body.children.some(c => c.inert)) fails.push('#541: the page stayed inert after the modal closed');
  if (fails.length) { console.error(fails.join('\n')); process.exit(1); }
})().catch(e => { console.error('harness error: ' + e.stack); process.exit(1); });
JS
    out=$(node "${tmp}/harness.js" "${r477}" "${key}" 2>&1) || fail "#477/#541 behaviour: ${out}"
    echo "PASS: #477/#541 — behavioural check (stubbed localStorage/clipboard) under node"
else
    echo "SKIP: #477 behavioural check — node not available" >&2
fi
