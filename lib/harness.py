#!/usr/bin/env python3
"""The recording side of a dry run (run.sh).

  harness.py finish --run DIR --raw DIR     redacts the turns' event streams into <run>/transcript.jsonl, writes metrics.json, network-audit.json,
                                            final-message.md and copies driver.json
  harness.py redact FILE...                 redacts files in place

Secrets and what identifies the machine are removed from everything that is committed: the exact values of this machine's secrets (the model key and
the identity provider's passwords and tokens, as lib/leak_check.py reads them), JWTs, Authorization values, password/secret/key assignments, well-known
token shapes, the home folder, the operating-system user name wherever it appears (for example in `ls -l` output and in paths -Users-<name>-).
The raw streams stay in <raw> (git-ignored) on the machine that ran the agent.
"""
import argparse, getpass, glob, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import leak_check

REDACTIONS = [
    (re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*"), "[jwt]"),
    (re.compile(r"(?i)(authorization:\s*(?:token|bearer)\s+)\S+"), r"\1[redacted]"),
    (re.compile(r"(?i)\b(bearer\s+)[A-Za-z0-9._~+/=-]{24,}"), r"\1[redacted]"),
    (re.compile(r"(?i)\b(sk-" + r"ant-[A-Za-z0-9_-]{16,}|sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16})\b"), "[token]"),
    (re.compile(r"(?i)((?:password|passwd|secret|signing[_-]?key|api[_-]?key|private[_-]?key|client[_-]?secret|masterkey|pat)[A-Za-z0-9_.:\"']{0,12}\s*[:=]\s*\\?[\"']?)([^\s\"',}\\]{4,})"), r"\1[redacted]"),
]
HOME = os.path.expanduser("~")
_values = None

def account_names():
    """Names that must not reach a committed file: the OS user, the home folder's name, and any in REDACT_NAMES (comma separated). Shorter than four characters is too common a word."""
    names = {os.path.basename(HOME.rstrip("/")), *filter(None, os.environ.get("REDACT_NAMES", "").split(","))}
    try:
        names.add(getpass.getuser())
    except Exception:
        pass
    return sorted((n for n in names if len(n) >= 4), key=len, reverse=True)

def redact_account(text: str) -> str:
    text = re.sub(r"(?:/private)?/var/folders/[^/\s\"'\\]+/[^/\s\"'\\]+(?:/T(?=[/\s\"'\\]|$))?/*", "$TMPDIR/", text)
    harness = os.path.realpath(os.path.join(HERE, ".."))
    for h in {harness, harness.replace("/private/", "/", 1) if harness.startswith("/private/") else harness}:
        text = text.replace(h + "/", "<harness>/")
    text = re.sub(r"(?:/private)?/tmp/claude-\d+/", "$TMPDIR/", text)
    tmp = os.environ.get("TMPDIR", "").rstrip("/")
    if len(tmp) > 4 and tmp not in ("/tmp", "/var/tmp"):
        text = text.replace(tmp + "/", "$TMPDIR/")
    text = text.replace(HOME, "~")
    for name in account_names():
        text = re.sub(r"(?<![A-Za-z0-9])" + re.escape(name) + r"(?![A-Za-z0-9])", "user", text, flags=re.IGNORECASE)
    return text

def redact(text: str) -> str:
    global _values
    if _values is None:
        _values = sorted(leak_check.values(), key=len, reverse=True)
    for v in _values:
        text = text.replace(v, "[secret]")
    text = redact_account(text)
    for rx, repl in REDACTIONS:
        text = rx.sub(repl, text)
    return text

def redact_obj(o):
    if isinstance(o, str):
        return redact(o)
    if isinstance(o, list):
        return [redact_obj(x) for x in o]
    if isinstance(o, dict):
        return {k: redact_obj(v) for k, v in o.items()}
    return o

ALLOWED = json.load(open(os.path.join(HERE, "allowed-hosts.json")))["suffixes"]
URL = re.compile(r"https?://[^\s\"'`)>\]]+")

def url_allowed(u):
    m = re.match(r"^https?://(\[::1\]|[^/:?#]+)", u)
    host = (m.group(1) if m else "").lower()
    return host in ("localhost", "127.0.0.1", "[::1]") or any(host == s or host.endswith("." + s) for s in ALLOWED)

def finish(a):
    events, turns = [], sorted(glob.glob(os.path.join(a.raw, "turn*.jsonl")))
    with open(os.path.join(a.run, "transcript.jsonl"), "w") as f:
        for t in turns:
            for line in open(t, errors="replace"):
                line = line.strip()
                if not line:
                    continue
                try:
                    e = json.loads(line)
                except json.JSONDecodeError:
                    e = {"type": "unparsed", "text": line}
                e["_turn"] = os.path.basename(t)[4:6]
                events.append(e)
                f.write(json.dumps(redact_obj(e), ensure_ascii=False) + "\n")
    tools, flagged = {}, []
    for e in events:
        if e.get("type") == "assistant":
            for c in (e.get("message", {}).get("content") or []):
                if isinstance(c, dict) and c.get("type") == "tool_use":
                    tools[c["name"]] = tools.get(c["name"], 0) + 1
                    blob = json.dumps(c.get("input", {}))
                    if c["name"] in ("WebFetch", "WebSearch"):
                        flagged.append({"tool": c["name"], "input": redact(blob)[:300]})
                    for u in URL.findall(blob):
                        if not url_allowed(u):
                            flagged.append({"tool": c["name"], "url": redact(u)[:200]})
    drv = {}
    p = os.path.join(a.raw, "driver.json")
    if os.path.exists(p):
        drv = json.load(open(p))
    results = [e for e in events if e.get("type") == "result"]
    init = next((e for e in events if e.get("type") == "system" and e.get("subtype") == "init"), {})
    last = results[-1] if results else {}
    usage = last.get("usage", {})
    metrics = {
        "model": init.get("model"), "session_id": init.get("session_id"), "claude_code_version": init.get("claude_code_version"),
        # the cost of the run is the LAST total_cost_usd of the session; the sum of the turns is shown only to document the old driver's error
        "cost_usd": last.get("total_cost_usd"), "cost_rule": "last total_cost_usd of the session, not the sum of the turns",
        "turns": len(results), "wall_seconds": drv.get("wall_seconds"), "stop": drv.get("stop"), "void": drv.get("void"),
        "input_tokens": usage.get("input_tokens"), "output_tokens": usage.get("output_tokens"),
        "cache_read_input_tokens": usage.get("cache_read_input_tokens"), "cache_creation_input_tokens": usage.get("cache_creation_input_tokens"),
        "tool_calls": tools, "tool_calls_total": sum(tools.values()),
        "mcp_servers": [s for s in (init.get("mcp_servers") or []) if isinstance(s, dict)], "tools_offered": init.get("tools"),
        "steps": [{k: s.get(k) for k in ("step", "done", "turns", "questions", "secs", "cost_usd", "tools", "denied", "timed_out", "checks")} for s in drv.get("steps", [])],
    }
    json.dump(redact_obj(metrics), open(os.path.join(a.run, "metrics.json"), "w"), indent=2)
    json.dump({"flagged": flagged, "note": "Tool calls that name a URL outside the allowed hosts, or use a web tool. A non-empty list is read by the reviewer; it is not proof of a violation."},
              open(os.path.join(a.run, "network-audit.json"), "w"), indent=2)
    open(os.path.join(a.run, "final-message.md"), "w").write(redact(last.get("result") or "") + "\n")
    print(json.dumps({k: metrics[k] for k in ("model", "turns", "cost_usd", "wall_seconds", "tool_calls_total")}))
    print(f"{len(flagged)} flagged network use(s).")
    return 0

def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("finish"); f.add_argument("--run", required=True); f.add_argument("--raw", required=True)
    r = sub.add_parser("redact"); r.add_argument("files", nargs="+")
    a = ap.parse_args()
    if a.cmd == "redact":
        for top in a.files:
            paths = [top] if os.path.isfile(top) else [os.path.join(d, n) for d, _, ns in os.walk(top) for n in ns]
            for p in paths:
                if os.path.islink(p) or os.path.getsize(p) > 5_000_000:
                    continue
                try:
                    s = open(p, encoding="utf-8").read()
                except (UnicodeDecodeError, OSError):
                    continue   # binary files are left as they are (the leak check still reads them)
                r = redact(s)
                if r != s:
                    open(p, "w", encoding="utf-8").write(r)
        return 0
    return finish(a)

if __name__ == "__main__":
    sys.exit(main())
