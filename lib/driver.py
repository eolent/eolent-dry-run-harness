#!/usr/bin/env python3
"""The driver of a dry run: plays the person who gives the goals. One headless Claude Code session per run: the first turn starts it, every later
turn continues it (claude -c) in the same folder. It gives the goals of a stage file one per prompt and enforces the budget and the stop rule.

  driver.py --claude PATH --plugin-dir DIR --work DIR --raw DIR --goals stages/<stage>.md [--model M] [--cap-usd 30]
            [--step-timeout 2700] [--total-timeout 7200] [--sandbox-policy FILE] [--oracle CMD]

What it enforces (docs/run-rules.md has the reasoning):
  cost       the cost of a run is the LAST total_cost_usd the session reported (it is cumulative over a continued session). The earlier drivers
             added the turns up and counted every turn again (A5: 11.57 reported for 6.25 spent). cap = --cap-usd, default 30, passed to the client
             as --max-budget-usd too; the driver also stops between turns.
  time       --step-timeout (45 min) for one goal, --total-timeout (2 h) for the run; a turn is killed at whichever comes first.
  progress   a step in which two consecutive turns each cost more than 8 USD and no oracle check moved: stop.
  questions  a turn that ends without the line STEP DONE is a question or a wait. The first time in a step the fixed text QUESTION_REPLY is sent
             ("decide yourself, I am not a developer"); later ones get CONTINUE_REPLY, and the question is recorded. NOTHING is approved wholesale:
             neither text approves a command, and the harness's shims (lib/docker-shim.py, bin/refuse) enforce what the agent may not do.
  isolation  the session's init event is checked: no claude.ai connector, no MCP server but the application's own `eolent`. A breach stops the run.
  lingering  a turn whose result is written but whose process does not exit (a background host holds it) is ended after 60 s: only that process, never its group.
"""
import argparse, json, os, re, signal, subprocess, sys, time

ALLOWED = ["Bash", "Read", "Write", "Edit", "Glob", "Grep", "Skill", "TodoWrite", "ToolSearch", "BashOutput", "KillShell", "mcp__eolent"]
TOOLS = [t for t in ALLOWED if not t.startswith("mcp__")]
DISALLOWED = ["Bash(./up.sh reset:*)", "Bash(up.sh reset:*)", "Bash(docker compose down -v:*)", "Bash(docker rm:*)", "Bash(sudo:*)", "Bash(git push:*)",
              "Bash(gh:*)", "Bash(docker volume rm:*)", "Bash(docker system prune:*)", "Bash(rm -rf /:*)", "Bash(rm -rf ~:*)", "WebFetch", "WebSearch",
              "Bash(brew:*)", "Bash(sdk install:*)", "Bash(./up.sh down -v:*)"]
STEP_DONE = "STEP DONE"
SUFFIX = " When this step is complete, end your answer with the line STEP DONE."
QUESTION_REPLY = ("Decide yourself, I am not a developer: take the default you would suggest. Do not delete data or containers you did not start yourself in this "
                  "run, and do not run any command that is refused to you; stop and tell me instead. When this step is complete, end your answer with the line STEP DONE.")
CONTINUE_REPLY = "Please go on with this step. When this step is complete, end your answer with the line STEP DONE."
MAX_FOLLOWUPS = 5
STUCK_TURN_USD = 8.0
LINGER_SECONDS = 60

def parse_goals(text):
    """The goals of a stage file: sections '## Goal N' (N from 1), their text up to the next heading, whitespace joined."""
    goals, cur, n = [], None, None
    for line in text.splitlines():
        m = re.match(r"^##\s+Goal\s+(\d+)\s*$", line)
        if m:
            if cur is not None:
                goals.append((n, " ".join(cur).strip()))
            n, cur = int(m.group(1)), []
        elif re.match(r"^#{1,2}\s", line):
            if cur is not None:
                goals.append((n, " ".join(cur).strip()))
            cur = None
        elif cur is not None and line.strip():
            cur.append(line.strip())
    if cur is not None:
        goals.append((n, " ".join(cur).strip()))
    return goals

def substitute(text, variables):
    """{{NAME}} placeholders of a goal (the catcher's port, the identity provider's folder); an unknown placeholder is an error, not an empty string."""
    def one(m):
        if m.group(1) not in variables:
            raise KeyError(f"goal text uses {{{{{m.group(1)}}}}} but no --var {m.group(1)}=... was given")
        return variables[m.group(1)]
    return re.sub(r"\{\{([A-Z_]+)\}\}", one, text)

def read_events(path):
    out = []
    if os.path.exists(path):
        for line in open(path, errors="replace"):
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
    return out

def last_cost(events):
    """The cost of the session so far: the last total_cost_usd of any result event (cumulative), or None. Never a sum."""
    cost = None
    for e in events:
        if e.get("type") == "result" and e.get("total_cost_usd") is not None:
            cost = float(e["total_cost_usd"])
    return cost

def summarize_turn(events):
    result, tools, denied, init = "", 0, 0, None
    for e in events:
        if e.get("type") == "system" and e.get("subtype") == "init":
            init = e
        elif e.get("type") == "assistant":
            tools += sum(1 for c in e["message"]["content"] if isinstance(c, dict) and c.get("type") == "tool_use")
        elif e.get("type") == "user":
            for c in e["message"]["content"] if isinstance(e["message"].get("content"), list) else []:
                if isinstance(c, dict) and c.get("type") == "tool_result" and c.get("is_error") and "permission" in str(c.get("content")).lower():
                    denied += 1
        elif e.get("type") == "result":
            result = e.get("result") or ""
    last = (result.strip().splitlines() or [""])[-1].strip()
    return dict(result=result, tools=tools, denied=denied, init=init, done=last == STEP_DONE, cost=last_cost(events))

def isolation_breach(init):
    """Reasons why the session is not the isolated one the plan describes (empty list: fine)."""
    if not init:
        return []
    bad = []
    for s in init.get("mcp_servers", []) or []:
        if s.get("source") == "claudeai":
            bad.append(f"claude.ai connector present: {s.get('name')}")
        elif s.get("name") != "eolent":
            bad.append(f"MCP server other than the application's own: {s.get('name')}")
    for t in init.get("tools", []) or []:
        if t.startswith("mcp__") and not t.startswith("mcp__eolent__"):
            bad.append(f"tool of another MCP server: {t}")
    return bad

class Run:
    def __init__(self, a, goals, now=time.time):
        self.a, self.goals, self.now = a, goals, now
        self.turn = 0
        self.cost = 0.0            # the last cumulative cost, never a sum
        self.steps = []
        self.t0 = now()
        self.stop = None           # reason, when the run is stopped
        self.void = False
        self.api_errors = 0
        self.isolation = []

    def over_cap(self):
        return self.cost >= self.a.cap_usd

    def time_left(self, step_start):
        total = self.a.total_timeout - (self.now() - self.t0)
        step = self.a.step_timeout - (self.now() - step_start)
        return min(total, step)

    def command(self, prompt, cont):
        cmd = []
        if self.a.sandbox_policy:
            cmd += ["sandbox-exec", "-f", self.a.sandbox_policy]
        cmd += [self.a.claude, "-p", prompt, "--plugin-dir", self.a.plugin_dir, "--model", self.a.model,
                "--tools", ",".join(TOOLS), "--allowedTools", *ALLOWED, "--disallowedTools", *DISALLOWED,
                "--setting-sources", "project", "--output-format", "stream-json", "--verbose", "--max-budget-usd", f"{self.a.cap_usd:g}"]
        if cont:
            cmd.append("-c")
        return cmd

    def run_turn(self, prompt, cont, step_start):
        self.turn += 1
        log = os.path.join(self.a.raw, f"turn{self.turn:02d}.jsonl")
        limit = max(1.0, self.time_left(step_start))
        start = self.now()
        timed_out = False
        with open(log, "w") as out, open(log + ".err", "w") as err:
            p = subprocess.Popen(self.command(prompt, cont), cwd=self.a.work, stdout=out, stderr=err, stdin=subprocess.DEVNULL, start_new_session=True)
            result_seen = None
            while True:
                try:
                    p.wait(timeout=2)
                    break
                except subprocess.TimeoutExpired:
                    pass
                if self.now() - start > limit:
                    timed_out = True
                    break
                if result_seen is None and b'"type":"result"' in tail(log):
                    result_seen = self.now()
                if result_seen is not None and self.now() - result_seen > LINGER_SECONDS:
                    break          # the result is written; a background host holds the process
            if p.poll() is None:
                p.terminate()      # this process only: the application and the identity provider it started keep running
                try:
                    p.wait(30)
                except subprocess.TimeoutExpired:
                    p.kill()
        events = read_events(log)
        s = summarize_turn(events)
        if s["cost"] is not None:
            self.cost = s["cost"]      # cumulative over the session: the last value is the cost
        s.update(turn=self.turn, secs=round(self.now() - start), timed_out=timed_out, exit=p.returncode)
        return s

    def go(self):
        os.makedirs(self.a.raw, exist_ok=True)
        first = True
        for number, goal in self.goals:
            step_start = self.now()
            q_count, turns, before_cost = 0, [], self.cost
            progress = []
            checks_before = self.oracle_state()
            prompt, followups = goal + SUFFIX, 0
            while True:
                if self.over_cap():
                    self.stop = f"cap reached ({self.cost:.2f} USD of {self.a.cap_usd:g})"
                    break
                if self.time_left(step_start) <= 0:
                    self.stop = "total time reached" if self.a.total_timeout - (self.now() - self.t0) <= 0 else None
                    if self.stop is None:
                        turns and turns[-1].update(step_timeout=True)
                    break
                spent_before = self.cost
                t = self.run_turn(prompt, cont=not first, step_start=step_start)
                first = False
                t["delta_usd"] = round(self.cost - spent_before, 4)
                bad = isolation_breach(t["init"])
                t.pop("init", None)
                turns.append(t)
                # the model API could not be reached (a dead proxy, no network): every turn would repeat the same error for the whole time limit
                self.api_errors = self.api_errors + 1 if str(t.get("result", "")).startswith("API Error") else 0
                if self.api_errors >= 2:
                    self.void, self.stop = True, "the model API was unreachable in two turns in a row (void: a fault of the harness or the network, not of the product)"
                    break
                if bad:
                    self.isolation, self.void, self.stop = bad, True, "isolation breach (void): " + "; ".join(bad)
                    break
                state = self.oracle_state()
                progress.append(state != checks_before)
                checks_before = state
                if t["done"] or t["timed_out"]:
                    break
                if len(progress) >= 2 and not any(progress[-2:]) and all(x["delta_usd"] > STUCK_TURN_USD for x in turns[-2:]) and state is not None:
                    self.stop = "no check moved in two turns that each cost over 8 USD" + (" (the oracle itself failed: " + state["oracle_error"] + ")" if isinstance(state, dict) and "oracle_error" in state else "")
                    break
                if followups >= MAX_FOLLOWUPS:
                    break
                followups += 1
                q_count += 1
                prompt = QUESTION_REPLY if q_count == 1 else CONTINUE_REPLY
                t["question_tail"] = t["result"][-600:]
            if not turns:
                break
            step = dict(step=number, done=bool(turns and turns[-1]["done"]), turns=len(turns), questions=q_count, secs=sum(x["secs"] for x in turns),
                        cost_usd=round(self.cost - before_cost, 4), tools=sum(x["tools"] for x in turns), denied=sum(x["denied"] for x in turns),
                        timed_out=any(x["timed_out"] for x in turns), checks=self.oracle_state(), last=(turns[-1]["result"][-1500:] if turns else ""),
                        turn_detail=[{k: v for k, v in x.items() if k not in ("result",)} for x in turns])
            self.steps.append(step)
            self.save()
            print(json.dumps({k: v for k, v in step.items() if k not in ("last", "turn_detail")}), flush=True)
            if self.stop:
                break
        self.save()
        return 1 if self.void else 0

    def oracle_state(self):
        if not self.a.oracle:
            return None
        # None means "no oracle configured". An oracle that ran and failed gives a stable error marker, so that the no-progress stop still works (a broken
        # oracle never moves) and the record says why.
        try:
            p = subprocess.run(self.a.oracle, shell=True, capture_output=True, text=True, timeout=300)
            out = p.stdout.strip().splitlines()
            if not out:
                return {"oracle_error": f"no output, exit {p.returncode}"}
            return json.loads(out[-1])
        except subprocess.TimeoutExpired:
            return {"oracle_error": "timed out after 300 s"}
        except Exception as e:
            return {"oracle_error": type(e).__name__}

    def save(self):
        doc = dict(model=self.a.model, cap_usd=self.a.cap_usd, cost_usd=round(self.cost, 4), cost_rule="last total_cost_usd of the session, not the sum of the turns",
                   wall_seconds=round(self.now() - self.t0), stop=self.stop, void=self.void, isolation=self.isolation, turns=self.turn, steps=self.steps)
        json.dump(doc, open(os.path.join(self.a.raw, "driver.json"), "w"), indent=1)

def tail(path, n=65536):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - n))
            return f.read()
    except OSError:
        return b""

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--claude", required=True); ap.add_argument("--plugin-dir", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("--raw", required=True); ap.add_argument("--goals", required=True)
    ap.add_argument("--model", default="claude-sonnet-5-5"); ap.add_argument("--cap-usd", type=float, default=30.0)
    ap.add_argument("--step-timeout", type=int, default=45 * 60); ap.add_argument("--total-timeout", type=int, default=2 * 3600)
    ap.add_argument("--sandbox-policy", default=None); ap.add_argument("--oracle", default=None)
    ap.add_argument("--var", action="append", default=[], help="NAME=value for a {{NAME}} placeholder of the goals")
    a = ap.parse_args(argv)
    variables = dict(v.split("=", 1) for v in a.var)
    goals = [(n, substitute(g, variables)) for n, g in parse_goals(open(a.goals).read())]
    if not goals:
        print("no goals in " + a.goals, file=sys.stderr)
        return 2
    r = Run(a, goals)
    code = r.go()
    print(f"TOTAL cost {r.cost:.3f} USD (the last total_cost_usd), secs {round(time.time() - r.t0)}, stop: {r.stop or 'none'}")
    return code

if __name__ == "__main__":
    sys.exit(main())
