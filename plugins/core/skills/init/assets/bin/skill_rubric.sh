#!/usr/bin/env bash
# skill_rubric.sh — run skill-workshop's validator on the skills a change touches.
#
# Reads changed paths (one per line) on stdin, as fast_gate.sh's
# ARSENAL_CHANGED_FILES. Every skill folder they fall in — `.claude/skills/<name>/`
# or `plugins/<plugin>/skills/<name>/` — that the host wrote itself (no
# `.arsenal-vendored` marker) is validated with the vendored
# `.claude/skills/skill-workshop/scripts/validate.py`.
#
# Why: the skill-edit hook only makes a session LOAD the rubric. Nothing ran it,
# so a host's skills shipped having passed no check at all. fast_gate.sh calls
# this on every gate run, so the preflight and the pre-PR gate both enforce it.
#
# Exit: 0 when every touched skill passes (or none was touched); 1 when one fails,
#       or when one needs checking and the validator cannot run.

set -uo pipefail

root="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "skill_rubric: not in a git repo" >&2; exit 1; }
cd "${root}" || exit 1

skills="$(sed -n -e 's#^\(\.claude/skills/[^/]*\)/.*#\1#p' -e 's#^\(plugins/[^/]*/skills/[^/]*\)/.*#\1#p' | sort -u)"
todo=()
while IFS= read -r d; do
    [[ -n "${d}" && -f "${d}/SKILL.md" && ! -f "${d}/.arsenal-vendored" ]] && todo+=("${d}")
done <<<"${skills}"
(( ${#todo[@]} )) || exit 0

validator=""
for v in .claude/skills/skill-workshop/scripts/validate.py \
         plugins/skill-workshop/skills/skill-workshop/scripts/validate.py; do
    [[ -f "${v}" ]] && { validator="${v}"; break; }
done
if [[ -z "${validator}" ]]; then
    echo "skill_rubric: ${#todo[@]} skill(s) changed but skill-workshop is not vendored — set skill-authoring = \"on\" in arsenal/config.toml and re-run init" >&2
    exit 1
fi
if command -v uv >/dev/null 2>&1; then
    run=(uv run --quiet --no-project --with pyyaml python3 "${validator}")
elif python3 -c 'import yaml' 2>/dev/null; then
    run=(python3 "${validator}")
else
    echo "skill_rubric: validate.py needs PyYAML — install uv or pyyaml; ${#todo[@]} skill(s) left unchecked" >&2
    exit 1
fi

rc=0
for d in "${todo[@]}"; do
    if out="$("${run[@]}" "${d}" 2>&1)"; then
        echo "skill_rubric: ${d} passed"
    else
        rc=1
        echo "skill_rubric: ${d} FAILED — fix it with the skill-workshop skill:" >&2
        tail -n 25 <<<"${out}" | sed 's/^/  /' >&2
    fi
done
exit "${rc}"
