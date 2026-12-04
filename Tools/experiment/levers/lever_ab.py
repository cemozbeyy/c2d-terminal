#!/usr/bin/env python3
"""ADR-044 lever A/B: one agentic fix task per row, arms differ only in C2D's launch levers.

SPENDS MODEL USAGE (one `claude -p` per row). Run by hand:
  python3 lever_ab.py --model opus --reps 3 --out results.jsonl
Each row: fresh copy of fixture/ in a temp dir, the same prompt, then a hidden check (hidden/test_hidden.py:
the bug fixed at its boundary, a second cart case, tests/test_cart.py unchanged). Usage and cost are the
CLI's own `--output-format json` fields (provider-reported usage; cost is the CLI's API-price estimate).
Small n: report the numbers, never call a difference significant or "saved".
"""
import argparse, json, os, random, shutil, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
READ_STEER = ("When you need a file's contents, use the Read tool (with offset and limit for large files) instead of "
              "cat, sed, head or tail in Bash. Use grep -n first to find the lines you need.")  # = TokenSaverLevers.readSteer
ARMS = {
    "base": ([], {}),
    "lean": (["--strict-mcp-config", "--disable-slash-commands"], {}),
    "lean2": (["--strict-mcp-config", "--settings", '{"skillListingBudgetFraction":0.0005}'], {}),  # = shipped lever
    "effort_low": ([], {"CLAUDE_CODE_EFFORT_LEVEL": "low"}),
    "read_steer": (["--append-system-prompt", READ_STEER], {}),
}
PROMPT = ("The test suite in this folder fails. Find and fix the bug in the shop package; do not edit anything under "
          "tests/. Run the tests with `python3 -m unittest discover -s tests -t .` to confirm.")
TOOLS = "Read Edit Grep Glob Bash(python3:*) Bash(cat:*) Bash(sed:*) Bash(head:*) Bash(tail:*) Bash(grep:*) Bash(ls:*) Bash(find:*)"


def run(arm, rep, model):
    flags, env_add = ARMS[arm]
    root = Path(tempfile.mkdtemp(prefix=f"lever-{arm}-"))
    work = root / "w"
    shutil.copytree(HERE / "fixture", work)
    (root / ".tests_sha").write_text(subprocess.run(["shasum", "-a", "256", "tests/test_cart.py"], cwd=work,
                                                    capture_output=True, text=True).stdout.split()[0])
    env = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_CODE_EFFORT_LEVEL", "CLAUDE_CODE_AUTO_COMPACT_WINDOW")}
    env.update(env_add)
    t0 = time.time()
    p = subprocess.run(["claude", "-p", PROMPT, "--model", model, "--output-format", "json", "--allowedTools", TOOLS,
                        "--permission-mode", "acceptEdits"] + flags, cwd=work, env=env, capture_output=True, text=True, timeout=900)
    elapsed = time.time() - t0
    try:
        d = json.loads(p.stdout)
    except ValueError:
        d = {"is_error": True, "result": p.stdout[-300:] + p.stderr[-300:]}
    shutil.copy(HERE / "hidden" / "test_hidden.py", work / "zz_hidden_check.py")
    chk = subprocess.run([sys.executable, "-m", "unittest", "zz_hidden_check"], cwd=work, capture_output=True, text=True)
    u = d.get("usage") or {}
    row = {"arm": arm, "rep": rep, "model": model, "success": chk.returncode == 0, "is_error": d.get("is_error"),
           "turns": d.get("num_turns"), "cost_usd": d.get("total_cost_usd"), "elapsed_s": round(elapsed, 1),
           "input": u.get("input_tokens"), "cache_write": u.get("cache_creation_input_tokens"),
           "cache_read": u.get("cache_read_input_tokens"), "output": u.get("output_tokens"),
           "models": sorted((d.get("modelUsage") or {}).keys())}
    shutil.rmtree(root, ignore_errors=True)
    return row


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="opus")
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--arms", default=",".join(ARMS))
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    arms = a.arms.split(",")
    rows = [(arm, r) for r in range(a.reps) for arm in random.Random(r).sample(arms, len(arms))]  # shuffled per rep
    with open(a.out, "a") as f:
        for arm, r in rows:
            row = run(arm, r, a.model)
            print(json.dumps(row), flush=True)
            f.write(json.dumps(row) + "\n"); f.flush()


if __name__ == "__main__":
    main()
