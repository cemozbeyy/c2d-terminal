#!/usr/bin/env python3
"""ADR-049 probe: does `permissions.deny: ["mcp__<server>"]` in the launch --settings take a server's tools AND its
instructions out of the request prefix? SPENDS MODEL USAGE (one tiny `claude -p` per arm, Haiku). Run by hand:
  python3 mcp_profile_probe.py [--keep claude-in-chrome] [--reps 2]
Prefix = input + cache_write + cache_read of a one-turn "Reply OK" call (provider-reported). The init event lists the
MCP servers and tools the session got.
"""
import argparse, json, subprocess, tempfile


def call(settings, extra=()):
    d = tempfile.mkdtemp(prefix="mcp-probe-")
    p = subprocess.run(["claude", "-p", "Reply with exactly OK.", "--model", "haiku", "--max-turns", "1",
                        "--output-format", "stream-json", "--verbose", "--settings", json.dumps(settings), *extra],
                       cwd=d, capture_output=True, text=True, timeout=300)
    init, usage = {}, {}
    for line in p.stdout.splitlines():
        try: e = json.loads(line)
        except ValueError: continue
        if e.get("type") == "system" and e.get("subtype") == "init": init = e
        if e.get("type") == "result": usage = e.get("usage") or {}
    prefix = sum(usage.get(k) or 0 for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"))
    servers = sorted(s.get("name") for s in init.get("mcp_servers") or [])
    mcp_tools = [t for t in init.get("tools") or [] if t.startswith("mcp__")]
    return prefix, servers, len(mcp_tools)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--keep", default="claude-in-chrome", help="server left loaded in the 'profile' arm")
    ap.add_argument("--reps", type=int, default=2)
    a = ap.parse_args()
    _, servers, _ = call({})
    norm = lambda s: "".join(c if c.isalnum() or c in "_-" else "_" for c in s)   # tool-name form of a server name
    deny_all = [f"mcp__{norm(s)}" for s in servers]
    profile = [x for x in deny_all if x != f"mcp__{norm(a.keep)}"]
    arms = {"base": ({}, ()), "deny_all": ({"permissions": {"deny": deny_all}}, ()),
            "profile": ({"permissions": {"deny": profile}}, ()), "strict": ({}, ("--strict-mcp-config",))}
    print("servers:", servers)
    for r in range(a.reps):
        for arm, (s, extra) in arms.items():
            prefix, srv, n = call(s, extra)
            print(json.dumps({"arm": arm, "rep": r, "prefix": prefix, "mcp_tools": n, "servers": srv}), flush=True)


if __name__ == "__main__":
    main()
