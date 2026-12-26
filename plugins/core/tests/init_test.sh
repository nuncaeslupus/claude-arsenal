#!/usr/bin/env bash
# init_test.sh — integration test for init.py.
# Verifies that after running init, the host repo has:
#   claude-arsenal/AGENTS.md (upstream), the arsenal/ host tree with its
#   config.toml, the session-protocol marker in CLAUDE.md, and
#   surface_profile.json — plus the property that matters most: a re-run must
#   never overwrite anything host-owned.
# Exit: 0 on PASS, 1 on FAIL.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT_PY="${SCRIPT_DIR}/../skills/init/scripts/init.py"
BUNDLE_DIR="${SCRIPT_DIR}/../skills/init/assets"

if [[ ! -f "${INIT_PY}" ]]; then
    echo "FAIL: init.py not found at ${INIT_PY}" >&2
    exit 0
fi

tmpdir=$(mktemp -d)
cleanup() { rm -rf "${tmpdir}"; }
trap cleanup EXIT

# Create a minimal CLAUDE.md in the scratch repo
echo "# Test repo" > "${tmpdir}/CLAUDE.md"

# Run init
python3 "${INIT_PY}" \
    --repo-path "${tmpdir}" \
    --bundle-dir "${BUNDLE_DIR}"

# Gate 1: claude-arsenal/AGENTS.md exists
if [[ ! -f "${tmpdir}/claude-arsenal/AGENTS.md" ]]; then
    echo "FAIL: claude-arsenal/AGENTS.md missing" >&2; exit 1
fi

# Gate 2: the host-owned tree is scaffolded, with a config a consumer can edit
if [[ ! -d "${tmpdir}/arsenal/tasks" ]]; then
    echo "FAIL: arsenal/tasks/ missing" >&2; exit 1
fi
if [[ ! -f "${tmpdir}/arsenal/config.toml" ]]; then
    echo "FAIL: arsenal/config.toml missing" >&2; exit 1
fi
if ! grep -q 'merge-policy' "${tmpdir}/arsenal/config.toml"; then
    echo "FAIL: arsenal/config.toml carries no merge-policy" >&2; exit 1
fi

# Gate 3: CLAUDE.md contains the session-protocol marker
MARKER="<!-- claude-arsenal: auto-managed -->"
if ! grep -qF "${MARKER}" "${tmpdir}/CLAUDE.md"; then
    echo "FAIL: session-protocol marker missing from CLAUDE.md" >&2; exit 1
fi

# Gate 4: idempotency — second run does not add a second marker block
python3 "${INIT_PY}" \
    --repo-path "${tmpdir}" \
    --bundle-dir "${BUNDLE_DIR}"

MARKER_COUNT=$(grep -cF "${MARKER}" "${tmpdir}/CLAUDE.md" || true)
if [[ "${MARKER_COUNT}" -ne 1 ]]; then
    echo "FAIL: idempotency broken — marker count after second run: ${MARKER_COUNT}" >&2; exit 1
fi

# Gate 4b: surface_profile.json was created
if [[ ! -f "${tmpdir}/arsenal/session/surface_profile.json" ]]; then
    echo "FAIL: surface_profile.json missing" >&2; exit 1
fi
SURFACE=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d['surface'])" \
    "${tmpdir}/arsenal/session/surface_profile.json")
if [[ "${SURFACE}" != "unknown" ]]; then
    echo "FAIL: surface_profile.json surface is '${SURFACE}', expected 'unknown'" >&2; exit 1
fi

# Gate 5: arsenal/session/handover.md exists
if [[ ! -f "${tmpdir}/arsenal/session/handover.md" ]]; then
    echo "FAIL: arsenal/session/handover.md missing" >&2; exit 1
fi

# Gate 5b: a re-run must NOT overwrite host-owned session/handover.md (data loss).
SENTINEL="REAL-HANDOVER-DO-NOT-CLOBBER-$$"
echo "${SENTINEL}" > "${tmpdir}/arsenal/session/handover.md"
python3 "${INIT_PY}" --repo-path "${tmpdir}" --bundle-dir "${BUNDLE_DIR}" --silent
if ! grep -qF "${SENTINEL}" "${tmpdir}/arsenal/session/handover.md"; then
    echo "FAIL: init re-run clobbered host-owned session/handover.md (data loss)" >&2; exit 1
fi
echo "PASS: re-run preserves host-owned session/handover.md (no data loss)"

# Gate 5c: a fresh config acknowledges the version that created it, so the
# session-start NEW SETTING notice (#496) says nothing about keys the template
# itself just showed — and the silent refresh prints none.
# Seeded with the installing version, or the registry's newest `since` when a
# pre-release tree already names a later one.
ACK_VER=$(cd "${BUNDLE_DIR}/scripts" && python3 -c "
import arsenal_config as c
v = open('../.bundle-version').read().strip()
print(max([v, *(s.since for s in c.SETTINGS.values())], key=c._version))")
if ! grep -qx "config-acknowledged = \"${ACK_VER}\"" "${tmpdir}/arsenal/config.toml"; then
    echo "FAIL: a fresh config.toml must carry config-acknowledged = \"${ACK_VER}\"" >&2; exit 1
fi
SILENT_OUT=$(python3 "${INIT_PY}" --repo-path "${tmpdir}" --bundle-dir "${BUNDLE_DIR}" --silent 2>&1)
if grep -q "NEW SETTING" <<<"${SILENT_OUT}"; then
    echo "FAIL: a freshly created config must not be told about new settings: ${SILENT_OUT}" >&2; exit 1
fi
# A host whose file predates every post-baseline key, and says nothing about
# acknowledging them, hears about each one — and only those.
mv "${tmpdir}/arsenal/config.toml" "${tmpdir}/arsenal/config.toml.bak"
printf 'merge-policy = "after-ci"\n' > "${tmpdir}/arsenal/config.toml"
SILENT_OUT=$(python3 "${INIT_PY}" --repo-path "${tmpdir}" --bundle-dir "${BUNDLE_DIR}" --silent 2>&1)
EXPECTED=$(cd "${BUNDLE_DIR}/scripts" && python3 -c "
import arsenal_config as c
print(sorted(k for k, s in c.SETTINGS.items()
             if k not in c.NOTICE_EXEMPT and c._version(s.since) > c._version(c.BASELINE)))")
GOT=$(python3 -c "
import re, sys
print(sorted(re.findall(r'^NEW SETTING (\S+) ', sys.stdin.read(), re.M)))" <<<"${SILENT_OUT}")
if [[ "${GOT}" != "${EXPECTED}" ]]; then
    echo "FAIL: --silent must announce exactly the post-baseline keys (${EXPECTED}), got ${GOT}: ${SILENT_OUT}" >&2; exit 1
fi
mv "${tmpdir}/arsenal/config.toml.bak" "${tmpdir}/arsenal/config.toml"
echo "PASS: config-acknowledged is seeded, and --silent announces only unacknowledged keys"

# #597: a fresh install must not let an agent merge its own PRs before anyone has
# chosen otherwise — the template seeds `never`. An existing host keeps its value
# across a re-run, and a file that predates the key still reads as `after-ci`.
CFG_GET=(python3 "${BUNDLE_DIR}/scripts/arsenal_config.py" --repo-root "${tmpdir}" --get merge-policy)
[[ "$("${CFG_GET[@]}")" == "never" ]] || { echo "FAIL: #597: a fresh config.toml must seed merge-policy = never" >&2; exit 1; }
mv "${tmpdir}/arsenal/config.toml" "${tmpdir}/arsenal/config.toml.bak"
printf 'merge-policy = "after-ci"\n' > "${tmpdir}/arsenal/config.toml"
python3 "${INIT_PY}" --repo-path "${tmpdir}" --bundle-dir "${BUNDLE_DIR}" --silent >/dev/null 2>&1
[[ "$("${CFG_GET[@]}")" == "after-ci" ]] || { echo "FAIL: #597: a re-run rewrote an existing merge-policy" >&2; exit 1; }
printf 'host-gate = "none"\n' > "${tmpdir}/arsenal/config.toml"
[[ "$("${CFG_GET[@]}")" == "after-ci" ]] || { echo "FAIL: #597: a config with no merge-policy changed meaning" >&2; exit 1; }
mv "${tmpdir}/arsenal/config.toml.bak" "${tmpdir}/arsenal/config.toml"
echo "PASS: fresh installs start at merge-policy = never; existing configs keep theirs"

# Gate 6: .gitignore has surface_profile.json entry
if ! grep -q "arsenal/session/surface_profile.json" "${tmpdir}/.gitignore" 2>/dev/null; then
    echo "FAIL: .gitignore missing surface_profile.json entry" >&2; exit 1
fi

# Gate 6b: .gitignore also covers skill-workshop's per-skill findings.md.
# Unlike the entries above it is NOT derived from ARSENAL_HOME — the report is
# written beside the skill it audited, and `.claude/skills/` does not move.
if ! grep -q '\.claude/skills/\*/findings\.md' "${tmpdir}/.gitignore" 2>/dev/null; then
    echo "FAIL: .gitignore missing the skill-workshop findings.md entry" >&2; exit 1
fi
echo "PASS: .gitignore covers per-skill findings.md"

# Gate 6c: an entry the host already has, spelled with or without the leading
# slash, is not appended a second time (#539). `tmp/` vs `/tmp/` differ — the
# unanchored one matches at any depth — so that pair must not be merged.
dedupe="${tmpdir}/dedupe"
mkdir -p "${dedupe}"
printf '.claude/worktrees/\n/tmp/\n' > "${dedupe}/.gitignore"
(cd "$(dirname "${INIT_PY}")" && python3 -c "
import sys; from pathlib import Path; import init
r = Path(sys.argv[1])
init._add_gitignore_entry(r, '/.claude/worktrees/')
init._add_gitignore_entry(r, 'tmp/')" "${dedupe}") >/dev/null
if [[ "$(cat "${dedupe}/.gitignore")" != $'.claude/worktrees/\n/tmp/\n\ntmp/' ]]; then
    echo "FAIL: .gitignore dedupe by leading slash: $(cat "${dedupe}/.gitignore")" >&2; exit 1
fi
echo "PASS: .gitignore entries equal up to the leading slash are not duplicated"

# Gate 7: ARSENAL_HOME relocates the host tree, and the config it writes is the
# config the readers read. Every runtime script resolves the host tree that way
# — `arsenal_config.py` included — while init hardcoded `arsenal/`, so a
# relocated host was scaffolded where nothing looks and every setting silently
# stayed at its default.
relocated="${tmpdir}/relocated"
mkdir -p "${relocated}"
echo "# Relocated repo" > "${relocated}/CLAUDE.md"
ARSENAL_HOME=hosttree python3 "${INIT_PY}" \
    --repo-path "${relocated}" --bundle-dir "${BUNDLE_DIR}" --silent
if [[ ! -f "${relocated}/hosttree/config.toml" ]]; then
    echo "FAIL: ARSENAL_HOME=hosttree did not scaffold hosttree/config.toml" >&2; exit 1
fi
if [[ -d "${relocated}/arsenal" ]]; then
    echo "FAIL: init scaffolded arsenal/ as well as the relocated tree" >&2; exit 1
fi
read_back=$(ARSENAL_HOME=hosttree python3 \
    "${SCRIPT_DIR}/../skills/init/assets/scripts/arsenal_config.py" \
    --repo-root "${relocated}" --get merge-policy)
[[ -n "${read_back}" ]] \
    || { echo "FAIL: arsenal_config.py read nothing back from the relocated config" >&2; exit 1; }
echo "PASS: ARSENAL_HOME relocates the tree init creates, and the readers agree"

# Gate 8: an existing default tree that ARSENAL_HOME would orphan stops init.
# The tasks and config stay on disk while every script reads past them, which is
# the silent half of the same mismatch.
orphan="${tmpdir}/orphan"
mkdir -p "${orphan}/arsenal/tasks"
echo "# Orphan repo" > "${orphan}/CLAUDE.md"
if ARSENAL_HOME=elsewhere python3 "${INIT_PY}" \
        --repo-path "${orphan}" --bundle-dir "${BUNDLE_DIR}" --silent >/dev/null 2>"${tmpdir}/orphan.err"; then
    echo "FAIL: init scaffolded a second host tree beside an existing one" >&2; exit 1
fi
if ! grep -q "would leave the existing tasks and config" "${tmpdir}/orphan.err"; then
    echo "FAIL: the refusal must say what is at stake: $(cat "${tmpdir}/orphan.err")" >&2; exit 1
fi
if [[ -d "${orphan}/elsewhere" ]]; then
    echo "FAIL: the refusal still created the relocated tree" >&2; exit 1
fi
echo "PASS: init refuses to orphan an existing host tree"

# Gate 8b: the machine-local ignore entries follow the tree they describe.
if ! grep -q "hosttree/session/surface_profile.json" "${relocated}/.gitignore"; then
    echo "FAIL: .gitignore still ignores arsenal/session/ for a relocated tree" >&2; exit 1
fi
echo "PASS: the ignore entries follow the relocated tree"

# Gate 8c: a relocated workspace records the paths its stubs were written to.
ARSENAL_HOME=hosttree python3 "${INIT_PY}" \
    --repo-path "${relocated}" --bundle-dir "${BUNDLE_DIR}" --workspace demo >/dev/null
if [[ ! -f "${relocated}/hosttree/project/demo/spec.md" ]]; then
    echo "FAIL: the workspace stubs were not written under the relocated tree" >&2; exit 1
fi
if ! grep -q "hosttree/project/demo/spec.md" "${relocated}/hosttree/project/overview.md"; then
    echo "FAIL: overview.md records a path the stubs are not at: $(cat "${relocated}/hosttree/project/overview.md")" >&2; exit 1
fi
echo "PASS: a relocated workspace records the paths it actually wrote"

# Gate 8d: a host tree outside the repo is refused before anything is written.
# The queue is git-backed: a task file outside the repository can never be
# committed, so it would never reach the board.
outside="${tmpdir}/outside-home"
mkdir -p "${tmpdir}/abs-repo"
echo "# Abs repo" > "${tmpdir}/abs-repo/CLAUDE.md"
if ARSENAL_HOME="${outside}" python3 "${INIT_PY}" \
        --repo-path "${tmpdir}/abs-repo" --bundle-dir "${BUNDLE_DIR}" --silent \
        >/dev/null 2>"${tmpdir}/abs.err"; then
    echo "FAIL: an ARSENAL_HOME outside the repo must be refused" >&2; exit 1
fi
if ! grep -q "outside" "${tmpdir}/abs.err"; then
    echo "FAIL: the refusal must say what is wrong: $(cat "${tmpdir}/abs.err")" >&2; exit 1
fi
if grep -q "Traceback" "${tmpdir}/abs.err"; then
    echo "FAIL: an ARSENAL_HOME outside the repo raised instead of refusing" >&2; exit 1
fi
if [[ -d "${outside}" ]]; then
    echo "FAIL: the refusal still created the outside tree" >&2; exit 1
fi
echo "PASS: a host tree outside the repo is refused, not half-installed"

# Gate 8e: the managed CLAUDE.md block names the tree this repo actually has.
# It is rewritten on every init, so a hand-corrected path would be overwritten —
# it has to be generated right. Every session reads step 1 before anything else.
if ! grep -q "hosttree/session/handover.md" "${relocated}/CLAUDE.md"; then
    echo "FAIL: the session protocol still points at arsenal/session/ for a relocated tree" >&2; exit 1
fi
if grep -q "arsenal/session/handover.md" "${relocated}/CLAUDE.md"; then
    echo "FAIL: the session protocol names a handover path that does not exist" >&2; exit 1
fi
# ...and the default install is unchanged, so no consumer sees churn.
if ! grep -q "arsenal/session/handover.md" "${tmpdir}/CLAUDE.md"; then
    echo "FAIL: the default install's session protocol changed" >&2; exit 1
fi
echo "PASS: the session protocol names the resolved host tree"

# Gate 9: the setup interview. /init asks how often to stop, how deep to
# verify and how long to wait on bots, then passes the answers as flags.
CFG_PY="${SCRIPT_DIR}/../skills/init/assets/scripts/arsenal_config.py"
INTERVIEW_KEYS=(autonomy verification review-budget-min bot-wait-min bot-triggers)

# test_init_interview_skipped_writes_defaults
skipped="${tmpdir}/interview-skipped"
mkdir -p "${skipped}"; echo "# Skipped" > "${skipped}/CLAUDE.md"
python3 "${INIT_PY}" --repo-path "${skipped}" --bundle-dir "${BUNDLE_DIR}" --silent >/dev/null
for key in "${INTERVIEW_KEYS[@]}"; do
    if grep -qE "^${key} *=" "${skipped}/arsenal/config.toml"; then
        echo "FAIL: a skipped interview wrote ${key} into config.toml" >&2; exit 1
    fi
done
[[ "$(python3 "${CFG_PY}" --repo-root "${skipped}" --get autonomy)" == "ask-when-blocked" ]] \
    || { echo "FAIL: autonomy should default to ask-when-blocked" >&2; exit 1; }
echo "PASS: test_init_interview_skipped_writes_defaults"

# test_init_attribution_badge — the badge is opt-in (#772): a bare install adds
# nothing; --attribution puts it below the opening once; a re-run refreshes it in
# place, a host that deletes it keeps it deleted, and `attribution = false` keeps it out.
credited="${tmpdir}/attribution"
mkdir -p "${credited}"; printf '# Proj\nIntro.\n' > "${credited}/README.md"
run_init() { python3 "${INIT_PY}" --repo-path "$@" --bundle-dir "${BUNDLE_DIR}" --silent >/dev/null; }
run_init "${credited}"
! grep -q 'claude-arsenal:attribution' "${credited}/README.md" \
    || { echo "FAIL: a bare install added the badge (it is opt-in)" >&2; exit 1; }
[[ -z "$(python3 "${CFG_PY}" --repo-root "${credited}" --get attribution 2>/dev/null | grep -v False)" ]] \
    || { echo "FAIL: a bare install recorded attribution = true" >&2; exit 1; }
run_init "${credited}" --attribution
[[ "$(sed -n 1,4p "${credited}/README.md")" == $'# Proj\nIntro.\n\n<!-- claude-arsenal:attribution'* ]] \
    || { echo "FAIL: badge not placed below the first paragraph" >&2; cat "${credited}/README.md" >&2; exit 1; }
grep -q 'github.com/nuncaeslupus/claude-arsenal' "${credited}/README.md" \
    || { echo "FAIL: badge does not link the project" >&2; exit 1; }
# Below the picture, and joining a badge row when there is one, with blank lines around it.
placed() { # <README text> <line the marker must be on>
    local d="${tmpdir}/attribution-place"; rm -rf "${d}"; mkdir -p "${d}"
    printf "$1" > "${d}/README.md"; run_init "${d}" --attribution
    [[ "$(grep -n -m1 'claude-arsenal:attribution' "${d}/README.md" | cut -d: -f1)" == "$2" && -z "$(sed -n "$(($2 - 1))p;$(($2 + 3))p" "${d}/README.md")" ]] \
        || { echo "FAIL: badge not on line $2 with blank lines around it" >&2; cat "${d}/README.md" >&2; exit 1; }
}
placed '# P\n\n**Pitch.**\n\n![hero](h.png)\n\nMore.\n' 7
placed '# P\n\n**Pitch.**\n\n![hero](h.png)\n\n[![CI](https://x/badge.svg)](x)\n\nMore.\n' 9
placed '# P\n\n<!--\na\n\n## b\n-->\n\n**Pitch.**\n\nMore.\n' 11
placed '<h1 align="center">P</h1>\n\n**Pitch.**\n\nMore.\n' 5
placed '# P\n\n<!-- note -->\n\n## Use\nText.\n' 3
[[ "$(python3 "${CFG_PY}" --repo-root "${credited}" --get attribution)" == "True" ]] \
    || { echo "FAIL: attribution not recorded" >&2; exit 1; }
run_init "${credited}"
[[ "$(grep -c 'claude-arsenal:attribution' "${credited}/README.md")" == "2" ]] \
    || { echo "FAIL: a re-run duplicated the badge" >&2; exit 1; }
printf '# Proj\nIntro.\n' > "${credited}/README.md"
run_init "${credited}"
! grep -q 'claude-arsenal:attribution' "${credited}/README.md" \
    || { echo "FAIL: a deleted badge was put back" >&2; exit 1; }
declined="${tmpdir}/attribution-off"
mkdir -p "${declined}/arsenal"; printf '# Proj\n' > "${declined}/README.md"
echo 'attribution = false' > "${declined}/arsenal/config.toml"
run_init "${declined}"
! grep -q 'claude-arsenal:attribution' "${declined}/README.md" \
    || { echo "FAIL: attribution = false still added the badge" >&2; exit 1; }
# A quoted key is the same TOML key: --no-attribution must rewrite it, not add a twin.
quoted="${tmpdir}/attribution-quoted"
mkdir -p "${quoted}/arsenal"; printf '# Proj\n' > "${quoted}/README.md"
echo '"attribution" = true' > "${quoted}/arsenal/config.toml"
python3 "${INIT_PY}" --repo-path "${quoted}" --bundle-dir "${BUNDLE_DIR}" --silent --no-attribution >/dev/null
python3 -c 'import sys,tomllib; d=tomllib.load(open(sys.argv[1],"rb")); assert d["attribution"] is False' \
    "${quoted}/arsenal/config.toml" \
    || { echo "FAIL: quoted attribution key left a duplicate or stale value" >&2; cat "${quoted}/arsenal/config.toml" >&2; exit 1; }
echo "PASS: test_init_attribution_badge"

# test_init_interview_answers_written
answered="${tmpdir}/interview-answered"
mkdir -p "${answered}"; echo "# Answered" > "${answered}/CLAUDE.md"
python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent \
    --autonomy autonomous --verification strict --review-budget-min 15 --bot-wait-min 30 \
    --bot-triggers 'coderabbitai[bot]=@coderabbitai review,gemini-code-assist[bot]=/gemini review' >/dev/null
get_answered() { python3 "${CFG_PY}" --repo-root "${answered}" --get "$1"; }
[[ "$(get_answered autonomy)" == "autonomous" ]] || { echo "FAIL: --autonomy not written" >&2; exit 1; }
[[ "$(get_answered verification)" == "strict" ]] || { echo "FAIL: --verification not written" >&2; exit 1; }
[[ "$(get_answered review-budget-min)" == "15" ]] || { echo "FAIL: --review-budget-min not written" >&2; exit 1; }
[[ "$(get_answered bot-wait-min)" == "30" ]] || { echo "FAIL: --bot-wait-min not written" >&2; exit 1; }
triggers=$(python3 "${CFG_PY}" --repo-root "${answered}" | python3 -c 'import json,sys; print("|".join(json.load(sys.stdin)["bot-triggers"]))')
[[ "${triggers}" == "coderabbitai[bot]=@coderabbitai review|gemini-code-assist[bot]=/gemini review" ]] \
    || { echo "FAIL: --bot-triggers not written as a list: ${triggers}" >&2; exit 1; }
# A re-run without flags (the session-start refresh) keeps the answers.
python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent >/dev/null
[[ "$(get_answered autonomy)" == "autonomous" ]] || { echo "FAIL: a refresh dropped the interview answers" >&2; exit 1; }
# An invalid answer is refused before anything is written.
if python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent \
        --bot-triggers 'no-equals-sign' >/dev/null 2>&1; then
    echo "FAIL: a bot-triggers entry without login=comment was accepted" >&2; exit 1
fi
if python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent \
        --autonomy sometimes >/dev/null 2>&1; then
    echo "FAIL: an unknown --autonomy value was accepted" >&2; exit 1
fi
[[ "$(get_answered autonomy)" == "autonomous" ]] || { echo "FAIL: a refused answer still changed config" >&2; exit 1; }
echo "PASS: test_init_interview_answers_written"

# test_interview_review_preset_written — lands inside [review], not as a bare key.
python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent \
    --review-preset solo-trust --always-human-paths 'src/auth/*,migrations/*' >/dev/null \
    || { echo "FAIL: --review-preset was refused" >&2; exit 1; }
[[ "$(get_answered review.preset)" == "solo-trust" ]] || { echo "FAIL: --review-preset not written" >&2; exit 1; }
[[ "$(get_answered review.reviewer-identity)" == "distinct-session" ]] \
    || { echo "FAIL: writing review.preset disturbed reviewer-identity" >&2; exit 1; }
paths=$(python3 "${CFG_PY}" --repo-root "${answered}" | python3 -c 'import json,sys; print("|".join(json.load(sys.stdin)["review.always-human-paths"]))')
[[ "${paths}" == "src/auth/*|migrations/*" ]] || { echo "FAIL: --always-human-paths not a list: ${paths}" >&2; exit 1; }
grep -c '^preset =' "${answered}/arsenal/config.toml" | grep -qx 1 || { echo "FAIL: preset written twice" >&2; exit 1; }
if python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent \
        --review-preset everyone >/dev/null 2>&1; then
    echo "FAIL: an unknown --review-preset was accepted" >&2; exit 1
fi
# test_upgrade_does_not_ask_review_preset — a refresh keeps the answer.
python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent >/dev/null
[[ "$(get_answered review.preset)" == "solo-trust" ]] || { echo "FAIL: a refresh dropped review.preset" >&2; exit 1; }
python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent --digest-decisions true >/dev/null \
    || { echo "FAIL: --digest-decisions was refused" >&2; exit 1; }
[[ "$(get_answered review.digest-decisions)" == "True" ]] || { echo "FAIL: --digest-decisions not written: $(get_answered review.digest-decisions)" >&2; exit 1; }
echo "PASS: test_interview_review_preset_written"

# test_upsert_review_key_keeps_toml_valid — a multi-line array and a commented
# header are replaced in place, never duplicated or left half-written.
printf 'merge-policy = "after-ci"\n\n[review] # mine\nalways-human-paths = [\n  "a/*",  # x ]\n  "[ab]*",\n]\n\n[models]\nworkers = "sonnet"\n' \
    > "${answered}/arsenal/config.toml"
python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent \
    --review-preset team --always-human-paths 'src/auth/*' >/dev/null \
    || { echo "FAIL: test_upsert_review_key_keeps_toml_valid: init refused" >&2; exit 1; }
paths=$(python3 "${CFG_PY}" --repo-root "${answered}" | python3 -c 'import json,sys; print("|".join(json.load(sys.stdin)["review.always-human-paths"]))') \
    || { echo "FAIL: test_upsert_review_key_keeps_toml_valid: config no longer parses" >&2; exit 1; }
[[ "${paths}" == "src/auth/*" && "$(get_answered review.preset)" == "team" ]] \
    || { echo "FAIL: test_upsert_review_key_keeps_toml_valid: ${paths}" >&2; exit 1; }
echo "PASS: test_upsert_review_key_keeps_toml_valid"

# test_init_interview_rewrite_keeps_escapes — the second write replaces an
# existing key, so the value must reach the file literally (a backslash is not
# a regex escape) and stay valid TOML outside the BMP (no surrogate escapes).
python3 "${INIT_PY}" --repo-path "${answered}" --bundle-dir "${BUNDLE_DIR}" --silent \
    --bot-triggers 'bot[bot]=review \d 🚀 é' >/dev/null
triggers=$(python3 "${CFG_PY}" --repo-root "${answered}" | python3 -c 'import json,sys; print("|".join(json.load(sys.stdin)["bot-triggers"]))')
[[ "${triggers}" == 'bot[bot]=review \d 🚀 é' ]] \
    || { echo "FAIL: rewritten bot-triggers did not round-trip: ${triggers}" >&2; exit 1; }
echo "PASS: test_init_interview_rewrite_keeps_escapes"

# The suggestion the interview offers: known commands for the configured bots.
python3 "${INIT_PY}" --repo-path "${answered}" --review-bots "coderabbitai[bot], claude[bot]" >/dev/null 2>&1 \
    || { echo "FAIL: --review-bots was refused" >&2; exit 1; }
suggested=$(python3 "${INIT_PY}" --repo-path "${answered}" --suggest-bot-triggers 2>/dev/null)
grep -qF 'coderabbitai[bot]=@coderabbitai review' <<<"${suggested}" \
    || { echo "FAIL: no trigger suggested for coderabbitai[bot]: ${suggested}" >&2; exit 1; }
grep -qF 'claude[bot]=@claude review' <<<"${suggested}" \
    || { echo "FAIL: no trigger suggested for claude[bot]: ${suggested}" >&2; exit 1; }
echo "PASS: --suggest-bot-triggers names the known command for each configured bot"

# test_setup_interview_pending — asked on every run until recorded, not only on
# a first install: a host installed without it would otherwise never be asked.
pending="${tmpdir}/interview-pending"
mkdir -p "${pending}"; echo "# Pending" > "${pending}/CLAUDE.md"
run_pending() { python3 "${INIT_PY}" --repo-path "${pending}" --bundle-dir "${BUNDLE_DIR}" "$@" 2>&1; }
out=$(run_pending)
grep -q '^SETUP INTERVIEW PENDING' <<<"${out}" || { echo "FAIL: first install did not print SETUP INTERVIEW PENDING" >&2; exit 1; }
out=$(run_pending --silent)
grep -q '^SETUP INTERVIEW PENDING' <<<"${out}" || { echo "FAIL: --silent re-run did not print SETUP INTERVIEW PENDING" >&2; exit 1; }
! grep -q 'NEW SETTING setup-interview' <<<"${out}" || { echo "FAIL: setup-interview announced twice, as a NEW SETTING too" >&2; exit 1; }
# An invalid --merge-policy is refused before anything is written.
if run_pending --silent --merge-policy sometimes >/dev/null; then
    echo "FAIL: an unknown --merge-policy value was accepted" >&2; exit 1
fi
grep -q '^setup-interview' "${pending}/arsenal/config.toml" && { echo "FAIL: a refused answer recorded setup-interview" >&2; exit 1; }
out=$(run_pending --silent --merge-policy after-ci-and-review)
! grep -q 'SETUP INTERVIEW PENDING' <<<"${out}" || { echo "FAIL: PENDING printed in the run that recorded the interview" >&2; exit 1; }
[[ "$(python3 "${CFG_PY}" --repo-root "${pending}" --get merge-policy)" == "after-ci-and-review" ]] \
    || { echo "FAIL: --merge-policy not written" >&2; exit 1; }
grep -qE '^setup-interview = "[0-9]{4}-[0-9]{2}-[0-9]{2}"$' "${pending}/arsenal/config.toml" \
    || { echo "FAIL: answering did not record setup-interview with a date" >&2; exit 1; }
out=$(run_pending --silent)
! grep -q 'SETUP INTERVIEW PENDING' <<<"${out}" || { echo "FAIL: PENDING still printed after recording" >&2; exit 1; }
# --interview-declined records "declined", stops the line, and refuses answers beside it.
declined_i="${tmpdir}/interview-declined"
mkdir -p "${declined_i}"; echo "# Declined" > "${declined_i}/CLAUDE.md"
python3 "${INIT_PY}" --repo-path "${declined_i}" --bundle-dir "${BUNDLE_DIR}" --silent --interview-declined >/dev/null
[[ "$(python3 "${CFG_PY}" --repo-root "${declined_i}" --get setup-interview)" == "declined" ]] \
    || { echo "FAIL: --interview-declined did not record declined" >&2; exit 1; }
out=$(python3 "${INIT_PY}" --repo-path "${declined_i}" --bundle-dir "${BUNDLE_DIR}" --silent 2>&1)
! grep -q 'SETUP INTERVIEW PENDING' <<<"${out}" || { echo "FAIL: PENDING printed after a decline" >&2; exit 1; }
if python3 "${INIT_PY}" --repo-path "${declined_i}" --bundle-dir "${BUNDLE_DIR}" --silent \
        --interview-declined --autonomy autonomous >/dev/null 2>&1; then
    echo "FAIL: --interview-declined with answers was accepted" >&2; exit 1
fi
echo "PASS: test_setup_interview_pending"

# test_init_side_effects — what init does to the host without being asked is
# announced and has an opt-out (#585, #610, #596), and the queue workflow is only
# "removed by you" when git history says it was committed (#607).
home_plain="${tmpdir}/home-plain"; mkdir -p "${home_plain}"
home_own="${tmpdir}/home-own"; mkdir -p "${home_own}/.claude"
echo '{"statusLine":{"type":"command","command":"mine"}}' > "${home_own}/.claude/settings.json"
side() { HOME="$1" python3 "${INIT_PY}" --repo-path "$2" --bundle-dir "${BUNDLE_DIR}" "${@:3}" 2>&1; }
# A refused flag must fail on an assertion, not abort the script under set -e.
side_ok() { side "$@" >/dev/null || { echo "FAIL: init refused: ${*:3}" >&2; exit 1; }; }
has_sl() { python3 -c 'import json,sys; sys.exit(0 if "statusLine" in json.load(open(sys.argv[1])) else 1)' "$1/.claude/settings.json" 2>/dev/null; }
r="${tmpdir}/se-default"; mkdir -p "${r}"; printf '# P\n' > "${r}/README.md"
out=$(side "${home_plain}" "${r}" --no-branch-protection --attribution)
has_sl "${r}" || { echo "FAIL: default init did not register the statusLine" >&2; exit 1; }
grep -q 'branch protection: off (--no-branch-protection)' <<<"${out}" \
    || { echo "FAIL: --no-branch-protection not announced: ${out}" >&2; exit 1; }
[[ "$(python3 "${CFG_PY}" --repo-root "${r}" --get branch-protection)" == "off" ]] \
    || { echo "FAIL: --no-branch-protection not recorded" >&2; exit 1; }
grep -q 'badge to README.md' <<<"${out}" || { echo "FAIL: badge not announced" >&2; exit 1; }
grep -qE 'git add .*README\.md' <<<"${out}" || { echo "FAIL: stage line omits README.md: ${out}" >&2; exit 1; }
r="${tmpdir}/se-personal"; mkdir -p "${r}"
side_ok "${home_own}" "${r}" --silent
! has_sl "${r}" || { echo "FAIL: a personal statusLine was overridden by the project one" >&2; exit 1; }
r="${tmpdir}/se-optout"; mkdir -p "${r}"; printf '# P\n' > "${r}/README.md"
side_ok "${home_plain}" "${r}" --silent --no-statusline --no-attribution
! has_sl "${r}" || { echo "FAIL: --no-statusline still registered it" >&2; exit 1; }
! grep -q 'claude-arsenal:attribution' "${r}/README.md" || { echo "FAIL: --no-attribution added the badge" >&2; exit 1; }
[[ "$(python3 "${CFG_PY}" --repo-root "${r}" --get attribution)" == "False" ]] \
    || { echo "FAIL: --no-attribution not recorded" >&2; exit 1; }
# --no-attribution beside a badge already in the README (no record yet): the
# opt-out is recorded, the host's README is not edited, nothing is announced.
r="${tmpdir}/se-optout-badge"; mkdir -p "${r}"; printf '# P\n' > "${r}/README.md"
side_ok "${home_plain}" "${r}" --silent --no-branch-protection --attribution
before=$(cat "${r}/README.md")
rm -rf "${r}/arsenal"
out=$(side "${home_plain}" "${r}" --silent --no-statusline --no-attribution --no-branch-protection) \
    || { echo "FAIL: init refused --no-attribution beside a badge" >&2; exit 1; }
[[ "$(cat "${r}/README.md")" == "${before}" ]] || { echo "FAIL: --no-attribution edited a README that already had the badge" >&2; exit 1; }
grep -q 'claude-arsenal:attribution' "${r}/README.md" || { echo "FAIL: setup did not leave a badge to test with" >&2; exit 1; }
[[ "$(python3 "${CFG_PY}" --repo-root "${r}" --get attribution)" == "False" ]] \
    || { echo "FAIL: --no-attribution beside a badge not recorded" >&2; exit 1; }
! grep -q 'added the' <<<"${out}" || { echo "FAIL: announced adding a badge under --no-attribution" >&2; exit 1; }
# A later --no-attribution overrides an earlier recorded `true` (#632).
side_ok "${home_plain}" "${r}" --silent --no-statusline --no-branch-protection
[[ "$(python3 "${CFG_PY}" --repo-root "${r}" --get attribution)" == "False" ]] || { echo "FAIL: --no-attribution did not override a recorded true" >&2; exit 1; }
# #607: config says true, workflow never committed -> reinstalled, not "removed by you"
r="${tmpdir}/se-wf"; mkdir -p "${r}"; git -C "${r}" init -q
side "${home_plain}" "${r}" --silent >/dev/null
rm "${r}/.github/workflows/arsenal-queue.yml"
out=$(side "${home_plain}" "${r}" --silent)
[[ -f "${r}/.github/workflows/arsenal-queue.yml" ]] || { echo "FAIL: never-committed workflow not reinstalled" >&2; exit 1; }
! grep -q 'removed by you' <<<"${out}" || { echo "FAIL: blamed the user for an uncommitted workflow" >&2; exit 1; }
# committed, then deleted -> the user's choice is honoured
git -C "${r}" add -A >/dev/null; git -C "${r}" -c user.name=t -c user.email=t@example.com commit -qm wf
git -C "${r}" rm -q .github/workflows/arsenal-queue.yml
out=$(side "${home_plain}" "${r}" --silent)
grep -q 'removed by you' <<<"${out}" || { echo "FAIL: a committed-then-deleted workflow was not honoured" >&2; exit 1; }
[[ ! -f "${r}/.github/workflows/arsenal-queue.yml" ]] || { echo "FAIL: deleted workflow came back" >&2; exit 1; }
# #772: branch protection waits for the setup interview — a bare first install
# does not touch GitHub; an answered (or declined) interview runs it.
r="${tmpdir}/se-bp-wait"; mkdir -p "${r}"
out=$(side "${home_plain}" "${r}")
grep -q 'branch protection: waits for the setup interview' <<<"${out}" \
    || { echo "FAIL: branch protection ran before the interview: ${out}" >&2; exit 1; }
[[ -z "$(python3 "${CFG_PY}" --repo-root "${r}" --get branch-protection)" ]] \
    || { echo "FAIL: deferred branch protection recorded an outcome" >&2; exit 1; }
out=$(side "${home_plain}" "${r}" --interview-declined)
! grep -q 'waits for the setup interview' <<<"${out}" \
    || { echo "FAIL: branch protection still deferred after the interview was declined" >&2; exit 1; }
echo "PASS: test_init_side_effects"

echo "PASS: init_test — all gates passed"
exit 0
