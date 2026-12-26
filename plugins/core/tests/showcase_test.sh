#!/usr/bin/env bash
# showcase_test.sh — audit_showcase.py against a temp repo, offline.
#
# What must hold:
#   * a bare repo reports each gap; an unpinned action is a GAP, a local one is not
#   * scaffold writes the missing files, substitutes the repo, never overwrites
#   * a second audit passes the checks scaffold covers; --fail-on-gaps and --json work
#   * demo unset is a NOTE; --demo writes demo.yml + a reelspec demo/board.yaml and sets demo = "on",
#     --demo promo writes the promo.cjs fallback; audit accepts either storyboard, and
#     the workflow, Makefile target and README embed are checked
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SC="${SCRIPT_DIR}/../skills/showcase/scripts/audit_showcase.py"

fail() { echo "FAIL: $1" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
r="${tmp}/repo"
mkdir -p "${r}/.github/workflows"
printf '# demo\n\nNo badges here.\n' > "${r}/README.md"
printf 'on: push\njobs:\n  x:\n    steps:\n      - uses: actions/checkout@v4\n      - uses: ./local\n' > "${r}/.github/workflows/ci.yml"
printf 'on:\n  release:\njobs:\n  x:\n    steps:\n      - run: echo hi\n' > "${r}/.github/workflows/release.yml"
printf '{"name":"x"}\n' > "${r}/server.json"

# --- 1: gaps ------------------------------------------------------------------
out=$(python3 "${SC}" audit --repo-path "${r}") || fail "audit exit non-zero: ${out}"
for want in "GAP  ci badge" "GAP  scorecard workflow" "GAP  scorecard badge" "GAP  deepwiki badge" \
    "GAP  actions pinned: 1 not pinned" "GAP  CODE_OF_CONDUCT" "GAP  CONTRIBUTING" "GAP  SECURITY" \
    "GAP  CHANGELOG" "GAP  CITATION.cff" "GAP  context7.json" "GAP  glama.json" "GAP  llms.txt" \
    "GAP  AGENTS.md/CLAUDE.md" "GAP  why this, not X" "GAP  demo image" "GAP  provenance" "GAP  issue templates" \
    "GAP  token permissions" "GAP  fuzz harness" "GAP  signed releases" "GAP  hero image" "GAP  dependency updates" \
    "PASS readme opening"; do
    [[ "${out}" == *"${want}"* ]] || fail "audit missing '${want}': ${out}"
done
[[ "${out}" == *"./local"* ]] && fail "local action reported: ${out}"
python3 "${SC}" audit --repo-path "${r}" --fail-on-gaps >/dev/null && fail "--fail-on-gaps should exit 1"
python3 "${SC}" audit --repo-path "${r}" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d[0]["level"]' \
    || fail "--json not parseable"

# --- 2: scaffold --------------------------------------------------------------
echo "keep me" > "${r}/context7.json"
out=$(python3 "${SC}" scaffold --repo-path "${r}" --repo o/r --description 'A "quoted" thing.') || fail "scaffold exit non-zero: ${out}"
for f in CODE_OF_CONDUCT.md .github/workflows/scorecard.yml .github/workflows/sign-release.yml .github/workflows/codeql.yml .github/dependabot.yml CITATION.cff glama.json; do
    [[ -f "${r}/${f}" ]] || fail "scaffold did not write ${f}: ${out}"
done
[[ "$(cat "${r}/context7.json")" == "keep me" ]] || fail "scaffold overwrote context7.json"
grep -q 'matrix.language }}' "${r}/.github/workflows/codeql.yml" || fail "codeql.yml not verbatim"
cmp -s "${r}/CODE_OF_CONDUCT.md" "${SCRIPT_DIR}/../skills/showcase/assets/CODE_OF_CONDUCT.md" || fail "CoC not verbatim"
grep -q 'github.com/o/r' "${r}/CITATION.cff" || fail "repo not substituted"
grep -q '"o"' "${r}/glama.json" || fail "owner not substituted in glama.json"
grep -q '{{' "${r}/CITATION.cff" "${r}/glama.json" && fail "placeholder left behind"
python3 "${SC}" scaffold --repo-path "${r}" --repo o/r | grep -q '^wrote' && fail "second scaffold wrote again"

# --- 3: second audit ----------------------------------------------------------
out=$(python3 "${SC}" audit --repo-path "${r}")
for want in "PASS CODE_OF_CONDUCT" "PASS scorecard workflow" "PASS dependency updates" "PASS codeql workflow" "PASS signed releases" "PASS CITATION.cff" "PASS context7.json" "PASS glama.json"; do
    [[ "${out}" == *"${want}"* ]] || fail "second audit missing '${want}': ${out}"
done

# --- 4: a fully pinned, badged repo passes those checks ------------------------
printf 'on: push\npermissions: {}\njobs:\n  x:\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7\n      - uses: github/codeql-action/init@819595899d1cfe1cc8699600736abce75d59edb3 # v4\n' > "${r}/.github/workflows/ci.yml"
cat > "${r}/README.md" <<'MD'
[![CI](https://github.com/o/r/actions/workflows/ci.yml/badge.svg)](x)
[![Scorecard](https://api.scorecard.dev/projects/github.com/o/r/badge)](https://scorecard.dev/viewer/?uri=github.com/o/r)
[![Built with](https://img.shields.io/badge/built-x-blue)](https://github.com/o/other)
[![DeepWiki](https://img.shields.io/badge/Ask-DeepWiki-blue)](https://deepwiki.com/o/r)
<img src="docs/hero.png" alt="hero">
![demo](docs/demo.gif)
## Why this, not X
MD
rm "${r}/.github/workflows/release.yml"
printf 'permissions: {}\n' >> "${r}/.github/workflows/scorecard.yml"
printf 'import atheris\n' > "${r}/fuzz.py"
out=$(python3 "${SC}" audit --repo-path "${r}")
out=$(python3 "${SC}" audit --repo-path "${r}")
printf '## Quick start\n## Example\n' >> "${r}/README.md"
out=$(python3 "${SC}" audit --repo-path "${r}")
[[ "${out}" == *"GAP  readme order"*"'Why this, not X' comes before 'Quick start'"* ]] || fail "out-of-order sections not flagged: ${out}"
[[ "${out}" == *"GAP  readme opening: no one-line pitch"* ]] || fail "README without a pitch not flagged: ${out}"
sed -i.bak '/^## Quick start$/d; /^## Example$/d' "${r}/README.md"
out=$(python3 "${SC}" audit --repo-path "${r}")
for want in "PASS readme order" "PASS badge targets" "PASS scorecard domain" "PASS token permissions" "PASS fuzz harness" \
    "PASS ci badge" "PASS scorecard badge" "PASS deepwiki badge" "PASS actions pinned" \
    "PASS why this, not X" "PASS demo image" "PASS codeql workflow" "PASS hero image" "PASS dependency updates"; do
    [[ "${out}" == *"${want}"* ]] || fail "final audit missing '${want}': ${out}"
done

# --- 4b: the first screen is title, pitch, picture; badges come after ----------
o="${tmp}/opening"; mkdir -p "${o}"
badge='[![CI](https://github.com/o/r/actions/workflows/ci.yml/badge.svg)](x)'; pic='<p align="center">\n  <img src="docs/hero.png" alt="a hero">\n</p>'
opening() { printf "# <img src=\"logo.png\"> r\n\n<!-- mcp-name: x -->\n\n$1\n\n$2\n\n$3\n\n## Quick start\n" > "${o}/README.md"; python3 "${SC}" audit --repo-path "${o}" | grep 'readme opening'; }
[[ "$(opening '**Pitch.**' "${pic}" "${badge}")" == "PASS"* ]] || fail "right opening not accepted"
[[ "$(opening '**Pitch.**' "${badge}" "${pic}")" == *"the badges come before the picture"* ]] || fail "badges above the picture not flagged"
[[ "$(opening "${badge}" "${pic}" '**Pitch.**')" == *"the picture comes before the pitch"* ]] || fail "picture above the pitch not flagged"
[[ "$(opening "${badge}" '**Pitch.**' '')" == *"the badges come before the pitch"* ]] || fail "badges above the pitch not flagged"

for title in '<h1 align="center">r</h1>' 'r\n==='; do
    printf "${title}\n\n${badge}\n\n\`\`\`\npip install r\n\`\`\`\n" > "${o}/README.md"
    [[ "$(python3 "${SC}" audit --repo-path "${o}")" == *"GAP  readme opening: no one-line pitch"* ]] || fail "title or code taken for the pitch: ${title}"
done

# --- 5: deepwiki.com/badge.svg does not render through GitHub's proxy ---------
sed -i.bak 's#https://img.shields.io/badge/Ask-DeepWiki-blue#https://deepwiki.com/badge.svg#' "${r}/README.md"
out=$(python3 "${SC}" audit --repo-path "${r}")
[[ "${out}" == *"GAP  deepwiki badge"* ]] || fail "deepwiki.com/badge.svg not flagged: ${out}"

# --- 6: a badge naming a sibling repo, the old domain, a top-level write ------
printf '[![Context7](https://img.shields.io/badge/Context7-docs-0a7cff)](https://context7.com/o/sibling)\n' >> "${r}/README.md"
printf '[![S](https://api.securityscorecards.dev/projects/github.com/o/r/badge)](x)\n' >> "${r}/README.md"
printf 'on: push\npermissions:\n  contents: write\njobs:\n  y:\n    steps:\n      - run: echo\n' > "${r}/.github/workflows/w.yml"
out=$(python3 "${SC}" audit --repo-path "${r}")
for want in "GAP  badge targets: badge names o/sibling instead of o/r" "GAP  scorecard domain" "GAP  token permissions"; do
    [[ "${out}" == *"${want}"* ]] || fail "audit missing '${want}': ${out}"
done

# --- 7: the demo GIF setting --------------------------------------------------
[[ "${out}" == *"NOTE demo gif"* ]] || fail "unset demo not a NOTE: ${out}"
mkdir -p "${r}/arsenal" && printf '[models]\nx = 1\n' > "${r}/arsenal/config.toml"
out=$(python3 "${SC}" scaffold --repo-path "${r}" --repo o/r --demo) || fail "scaffold --demo exit non-zero: ${out}"
[[ -f "${r}/.github/workflows/demo.yml" && -f "${r}/demo/board.yaml" ]] || fail "--demo did not write files: ${out}"
[[ ! -e "${r}/demo/promo.cjs" && ! -e "${r}/demo/storyboard.json" ]] || fail "--demo wrote the promo fallback by default: ${out}"
grep -q 'sub: "Replace with one line on what r does"' "${r}/demo/board.yaml" || fail "name not substituted in board.yaml"
grep -q 'pace: hold' "${r}/demo/board.yaml" || fail "starter board lacks pace: hold"
grep -q 'url: "github.com/o/r"' "${r}/demo/board.yaml" || fail "repo not substituted in the board's outro"
grep -q 'run: make demo' "${r}/.github/workflows/demo.yml" || fail "demo.yml does not run make demo"
head -1 "${r}/arsenal/config.toml" | grep -q '^demo = "on"$' || fail "demo not set above the first table: $(cat "${r}/arsenal/config.toml")"
[[ "${out}" == *"todo   Makefile"* ]] || fail "no Makefile todo: ${out}"
out=$(python3 "${SC}" audit --repo-path "${r}")
for want in "PASS demo workflow" "PASS demo storyboard" "GAP  demo target" "GAP  demo embed"; do
    [[ "${out}" == *"${want}"* ]] || fail "demo audit missing '${want}': ${out}"
done
[[ "${out}" == *"demo placement"* ]] && fail "placement reported with no GIF: ${out}"
printf 'demo:\n\tnode demo/promo.cjs demo/storyboard.json --out demo/demo\n' > "${r}/Makefile"
printf '<img src="https://raw.githubusercontent.com/o/r/demo/demo.gif">\n' >> "${r}/README.md"
rm -f "${r}/demo/board.yaml"
out=$(python3 "${SC}" audit --repo-path "${r}")
[[ "${out}" == *"GAP  demo storyboard"* ]] || fail "missing board not flagged: ${out}"
out=$(python3 "${SC}" scaffold --repo-path "${r}" --repo o/r --demo promo) || fail "scaffold --demo promo exit non-zero: ${out}"
[[ -f "${r}/demo/promo.cjs" && -f "${r}/demo/storyboard.json" && ! -e "${r}/demo/board.yaml" ]] || fail "--demo promo did not write the fallback: ${out}"
grep -q 'use <span class=\\"hl\\">r</span>' "${r}/demo/storyboard.json" || fail "name not substituted in storyboard.json"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "${r}/demo/storyboard.json" || fail "storyboard.json is not valid JSON"
cmp -s "${r}/demo/promo.cjs" "$(dirname "${SC}")/../assets/promo.cjs" || fail "promo.cjs was not copied verbatim (its {{name}} comment must survive)"
[[ "$(python3 "${SC}" audit --repo-path "${r}")" == *"PASS demo storyboard"* ]] || fail "promo storyboard not accepted"
rm -f "${r}/demo/storyboard.json"
out=$(python3 "${SC}" audit --repo-path "${r}")
[[ "${out}" == *"GAP  demo storyboard"* ]] || fail "missing storyboard not flagged: ${out}"
printf '{}\n' > "${r}/demo/storyboard.json"
out=$(python3 "${SC}" audit --repo-path "${r}")
for want in "PASS demo target" "PASS demo embed" "GAP  demo placement"; do
    [[ "${out}" == *"${want}"* ]] || fail "demo audit missing '${want}': ${out}"
done
sed -i.bak '/demo\/demo.gif/d' "${r}/README.md"
sed -i.bak 's#^\(\[!\[CI\].*\)$#\1\n<img src="https://raw.githubusercontent.com/o/r/demo/demo.gif">#' "${r}/README.md"
[[ "$(python3 "${SC}" audit --repo-path "${r}")" == *"PASS demo placement"* ]] || fail "GIF above the first section not accepted: $(cat "${r}/README.md")"
sed -i.bak 's/^demo = "on"$/demo = "off"/' "${r}/arsenal/config.toml"
out=$(python3 "${SC}" audit --repo-path "${r}")
[[ "${out}" == *"demo gif"* || "${out}" == *"demo target"* ]] && fail "demo = off still audited: ${out}"

# --- 8: re-enabling rewrites the one demo line, keeps the TOML valid ----------
printf 'a = 1\n\ndemo = "off"  # later\n[models]\nx = 1\n' > "${r}/arsenal/config.toml"
python3 "${SC}" scaffold --repo-path "${r}" --repo o/r --demo >/dev/null || fail "re-scaffold failed"
python3 -c 'import sys,tomllib; d=tomllib.load(open(sys.argv[1],"rb")); assert d["demo"]=="on" and d["a"]==1, d' "${r}/arsenal/config.toml" \
    || fail "demo off->on broke config.toml: $(cat "${r}/arsenal/config.toml")"
printf 'demo = ""\n' > "${r}/arsenal/config.toml"
out=$(python3 "${SC}" audit --repo-path "${r}")
[[ "${out}" == *"NOTE demo gif"* ]] || fail "empty demo not treated as unset: ${out}"
python3 "${SC}" scaffold --repo-path "${r}" --repo o/r --demo >/dev/null
[[ "$(grep -c '^demo' "${r}/arsenal/config.toml")" == 1 ]] || fail "duplicate demo key: $(cat "${r}/arsenal/config.toml")"

# --- 9: --hero writes the sheet generator, records the style, honours your own ---
h=$(mktemp -d); trap 'rm -rf "${h}"' RETURN 2>/dev/null || true
out=$(python3 "${SC}" scaffold --repo-path "${h}" --repo o/hx --hero) || fail "scaffold --hero failed: ${out}"
for f in tools/hero.py tools/claude-arsenal-logo.svg docs/hero.toml; do
    [[ -f "${h}/${f}" ]] || fail "--hero did not write ${f}: ${out}"
done
grep -q 'head = "hx"' "${h}/docs/hero.toml" || fail "name not substituted in hero.toml"
python3 -c 'import sys,tomllib; tomllib.load(open(sys.argv[1],"rb"))' "${h}/docs/hero.toml" || fail "hero.toml is not TOML"
grep -q '^hero = "sheet"' "${h}/arsenal/config.toml" || fail "hero style not recorded"
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "${h}/tools/hero.py" || fail "hero.py does not parse"
h2=$(mktemp -d)
printf 'print("my style")\n' > "${h}/mine.py"
out=$(python3 "${SC}" scaffold --repo-path "${h2}" --repo o/hy --hero "${h}/mine.py") || fail "own style failed: ${out}"
cmp -s "${h}/mine.py" "${h2}/tools/hero.py" || fail "own style not copied: ${out}"
[[ -f "${h2}/docs/hero.toml" ]] && fail "own style also wrote the sheet's hero.toml"
out=$(python3 "${SC}" scaffold --repo-path "${h2}" --repo o/hy --hero nope.py)
[[ "${out}" == *"error  --hero nope.py"* ]] || fail "missing style file not reported: ${out}"
rm -rf "${h}" "${h2}"

echo "PASS: showcase_test"
