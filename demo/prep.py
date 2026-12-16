#!/usr/bin/env python3
"""Prepare demo/build/ for the promo video: run the real arsenal scripts on a throwaway repo.

Nothing here is mocked: the board states come from query_status.py, the selection from
task_select.py, the gate result from gate_run.sh, the skills from the installed SKILL.md files.
"""
import html
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "demo" / "build"

TASKS = {
    "t-aaaa1111": ("Add a --json flag to the CLI", 5, [], "python3 cli.py --json | python3 -m json.tool"),
    "t-bbbb2222": ("Document the JSON output", 10, ["t-aaaa1111"], "grep -q -- '--json' README.md"),
    "t-cccc3333": ("Cache the config lookup", 5, [], "python3 -c 'import cli; assert cli.config() is cli.config()'"),
}
CLI = '''import json
import sys


_CFG = {"theme": "dark"}


def config():
    return _CFG


if __name__ == "__main__":
    print(json.dumps(config()) if "--json" in sys.argv else "theme: dark")
'''


def run(cmd, cwd, **kw):
    return subprocess.run(cmd, cwd=cwd, text=True, capture_output=True, **kw)


def main() -> int:
    BUILD.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix="arsenal-demo-"))
    try:
        run(["git", "init", "-q", "-b", "main"], tmp)
        run(["git", "config", "user.email", "demo@example.com"], tmp)
        run(["git", "config", "user.name", "demo"], tmp)
        (tmp / "README.md").write_text("# yourproject\n\nUsage: `python3 cli.py --json`\n")
        (tmp / "cli.py").write_text(CLI)
        run(["git", "add", "."], tmp)
        run(["git", "commit", "-qm", "init"], tmp)
        init = ROOT / "plugins/core/skills/init/scripts/init.py"
        r = run([sys.executable, str(init), "--repo-path", ".", "--profile", "general", "--quiet"], tmp)
        if not (tmp / "claude-arsenal/scripts/query_status.py").is_file():
            print(r.stdout, r.stderr, file=sys.stderr)
            return 1
        (tmp / "arsenal/tasks").mkdir(parents=True, exist_ok=True)
        for tid, (title, prio, deps, gate) in TASKS.items():
            (tmp / f"arsenal/tasks/{tid}.md").write_text(
                f'---\nid: {tid}\ntitle: "{title}"\npriority: {prio}\ndeps: [{", ".join(deps)}]\n---\n\n'
                f"## Acceptance gate\n```bash\n{gate}\n```\n"
            )
        # The first task file, exactly as the agent sees it.
        shutil.copy(tmp / "arsenal/tasks/t-aaaa1111.md", BUILD / "task.md")

        # Board: three snapshots of the issues the queue reads (labels and state, no body).
        def issues(state):
            out = []
            for n, tid in enumerate(TASKS, 1):
                title = TASKS[tid][0]
                st = state.get(tid, "open")
                out.append({
                    "number": n, "title": title, "state": "closed" if st == "done" else "open",
                    "stateReason": "completed" if st == "done" else None,
                    "labels": [{"name": "arsenal:task"}] + ([{"name": "arsenal:claimed"}] if st == "claimed" else []),
                    "assignees": [],
                })
            return out

        steps = [
            ("3 tasks, each with a gate", {}),
            ("claim_task.sh → won", {"t-aaaa1111": "claimed"}),
            ("gate_run.sh → passed", {"t-aaaa1111": "claimed"}),
            ("PR merged → next task unblocked", {"t-aaaa1111": "done"}),
        ]
        cols = ["Open", "Claimed", "Done"]
        cards = {tid: {"id": tid, "title": TASKS[tid][0], "stages": []} for tid in TASKS}
        for label, state in steps:
            f = tmp / "issues.json"
            f.write_text(json.dumps(issues(state)))
            q = run([sys.executable, "claude-arsenal/scripts/query_status.py", "--issues", "issues.json", "--json", "--no-remote-check"], tmp)
            rows = {}
            for line in q.stdout.splitlines():
                line = line.strip()
                if line.startswith("{"):
                    d = json.loads(line)
                    rows[d.get("id")] = d
            if len(rows) != len(TASKS):
                print("query_status gave no rows:", q.stdout, q.stderr, file=sys.stderr)
                return 1
            for tid, d in rows.items():
                st = d.get("state")
                cards[tid]["stages"].append({"open": 0, "blocked": 0, "claimed": 1, "done": 2}[st])
                cards[tid].setdefault("blocked", []).append(", ".join(d.get("blocked_by") or []))
        (BUILD / "board.json").write_text(json.dumps({
            "columns": cols, "cards": list(cards.values()), "steps": [s[0] for s in steps]}, indent=1))

        # Real selector output for the chat.
        f = tmp / "issues.json"
        f.write_text(json.dumps(issues({})))
        sel = run([sys.executable, "claude-arsenal/scripts/task_select.py", "--issues", "issues.json"], tmp)
        d = json.loads(sel.stdout.strip().splitlines()[0])
        (BUILD / "select.txt").write_text(f"$ task_select.py\n{d['display']}\n  priority {d['priority']}, gate: {str(d['gate']).lower()}\n  {d['path']}\n")

        # Real gate run on the task.
        g = run(["bash", "claude-arsenal/bin/gate_run.sh", "t-aaaa1111"], tmp)
        out = (g.stdout + g.stderr).strip()
        (BUILD / "gate.txt").write_text(f"$ gate_run.sh t-aaaa1111\n{out}\nexit {g.returncode}\n")
        if g.returncode != 0:
            print("gate failed:", out, file=sys.stderr)
            return 1

        # Skills: name + first sentence of the real description, as cards.
        picks = ["explore-idea", "specify", "design", "execution", "review", "ship", "queue-next", "github"]
        cards_html = []
        for name in picks:
            t = (tmp / f".claude/skills/{name}/SKILL.md").read_text()
            desc = re.search(r"^description:\s*(.+)$", t, re.M).group(1).strip().strip('"')
            first = re.split(r"\. ", desc)[0].rstrip(".")
            cards_html.append(
                '<div style="font-family:Inter,sans-serif;padding:16px;height:100%;background:#fff;color:#111">'
                f'<div style="font:700 27px JetBrains Mono,DejaVu Sans Mono,monospace;color:#2d4fd8">/{html.escape(name)}</div>'
                f'<div style="font-size:21px;line-height:1.28;margin-top:8px;color:#333">{html.escape(first)}.</div></div>'
            )
        (BUILD / "skills.json").write_text(json.dumps(cards_html))
        n = len([p for p in (tmp / ".claude/skills").iterdir() if p.is_dir()])
        (BUILD / "skill_count.txt").write_text(str(n))
        print(f"prepared {BUILD}: {n} skills")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
