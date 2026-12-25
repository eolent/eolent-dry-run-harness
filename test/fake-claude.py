#!/usr/bin/env python3
"""A stand-in for the claude command in the driver's tests: prints a stream-json session from a script file (FAKE_CLAUDE_SCRIPT), turn by turn.
The script is JSON: a list of turns {"cost": cumulative cost, "text": final text, "init": optional init event fields}; the turn number is kept in a counter file."""
import json, os, sys
script = json.load(open(os.environ["FAKE_CLAUDE_SCRIPT"]))
counter = os.environ["FAKE_CLAUDE_SCRIPT"] + ".n"
n = int(open(counter).read()) if os.path.exists(counter) else 0
open(counter, "w").write(str(n + 1))
t = script[min(n, len(script) - 1)]
init = {"type": "system", "subtype": "init", "session_id": "s1", "mcp_servers": [], "tools": ["Bash"]}
init.update(t.get("init", {}))
print(json.dumps(init, separators=(",", ":")), flush=True)
print(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash", "input": {"command": "true"}}]}}, separators=(",", ":")), flush=True)
print(json.dumps({"type": "result", "subtype": "success", "result": t["text"], "total_cost_usd": t["cost"], "num_turns": 1}, separators=(",", ":")), flush=True)
if t.get("linger"):
    import time; time.sleep(120)
