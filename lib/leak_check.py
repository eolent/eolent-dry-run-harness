#!/usr/bin/env python3
"""The leak check: looks for secrets in what is about to be committed or has been recorded. It never prints a secret or any text around a hit.

Two kinds of finding:
  VALUES  the exact values of this machine's secrets: the model key (environment ANTHROPIC_API_KEY, CLAUDE_CODE_OAUTH_TOKEN, or the names in
          LEAK_ENV, comma separated), the files named in LEAK_VALUE_FILES (colon separated; the whole content is one value, or for users.tsv the
          second column), and every file under the folders named in LEAK_SECRET_DIRS (the identity provider's .stack/secrets: each short file,
          each line of users.tsv's second column). Run on the machine that ran the agent.
  SHAPES  what a secret looks like, which needs no secret and so runs in CI: a model key (sk-ant-...), a JWT, a Bearer value, a GitHub token,
          an AWS key id, a private key block.

Usage:
  leak_check.py --tree              every tracked file of this repository, and inside every .tar.gz
  leak_check.py --staged            the files of the next commit (hooks/pre-commit)
  leak_check.py PATH...             files, folders (walked) and .tar.gz archives (members)
  leak_check.py --stdin-files       file paths, one per line, on standard input (CI: the changed files of a pull request)
  leak_check.py --no-values ...     shapes only (CI)
Exit 1 on any hit. Exit 0 with a note when there are no values to look for and --no-values was not given (shapes still ran).
"""
import io, os, re, subprocess, sys, tarfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MIN = 8
# Shapes are built from parts so that this file does not match its own check.
SHAPES = [
    ("model key", re.compile(r"sk-" + r"ant-[A-Za-z0-9_-]{20,}")),
    ("JWT", re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")),
    ("Bearer value", re.compile(r"(?i)bearer\s+(?!\[redacted\]|\[jwt\]|<|\{|\$)[A-Za-z0-9._~+/=-]{24,}")),
    ("GitHub token", re.compile(r"\b(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,})\b")),
    ("AWS key id", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("private key", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
]

def _file_values(path):
    out = []
    try:
        data = open(path, errors="replace").read()
    except OSError:
        return out
    if path.endswith("users.tsv"):
        for line in data.splitlines():
            cols = line.split("\t")
            if len(cols) >= 2:
                out.append(cols[1].strip())
    elif len(data) <= 400:
        out.append(data.strip())
    return out

def values():
    found = set()
    for name in filter(None, os.environ.get("LEAK_ENV", "ANTHROPIC_API_KEY,CLAUDE_CODE_OAUTH_TOKEN").split(",")):
        found.add(os.environ.get(name, "").strip())
    for f in filter(None, os.environ.get("LEAK_VALUE_FILES", "").split(":")):
        found.update(_file_values(os.path.expanduser(f)))
    for d in filter(None, os.environ.get("LEAK_SECRET_DIRS", "").split(":")):
        for dirpath, _, files in os.walk(os.path.expanduser(d)):
            for f in files:
                found.update(_file_values(os.path.join(dirpath, f)))
    return sorted(v for v in found if len(v) >= MIN)

hits = []

def look(data: bytes, where: str, needles, shapes):
    for n in needles:
        if n in data:
            hits.append(f"{where}: a secret value of this machine")
    if shapes:
        text = data.decode("utf-8", "replace")
        for label, rx in SHAPES:
            if rx.search(text):
                hits.append(f"{where}: something shaped like a {label}")

def look_archive(data: bytes, where: str, needles, shapes):
    try:
        with tarfile.open(fileobj=io.BytesIO(data)) as t:
            for m in t:
                if m.isfile():
                    look(t.extractfile(m).read(), f"{where}: {m.name}", needles, shapes)
    except tarfile.TarError:
        hits.append(f"{where}: not readable as an archive (it is refused, not skipped)")

def look_path(path, needles, shapes):
    if os.path.isdir(path):
        base = os.path.dirname(os.path.abspath(path))   # the scan root's own name counts, the folders above it do not
        for d, dirs, files in os.walk(path):
            dirs[:] = [x for x in dirs if x != ".git"]
            in_build = any(x in ("obj", "bin") for x in os.path.relpath(os.path.abspath(d), base).split(os.sep))
            for f in files:
                fp = os.path.join(d, f)
                if in_build and f.endswith((".pdb", ".dll", ".exe", ".so", ".dylib", ".nupkg", ".a", ".o")):
                    # compiled output (a .pdb holds names like "...Bearer..." that the Bearer shape matches): only the exact secret values are looked for, not the shapes
                    if needles and os.path.isfile(fp):
                        look(open(fp, "rb").read(), fp, needles, False)
                    continue
                look_path(fp, needles, shapes)
        return
    if not os.path.isfile(path):
        return
    data = open(path, "rb").read()
    look(data, path, needles, shapes)
    if path.endswith((".tar.gz", ".tgz")):
        look_archive(data, path, needles, shapes)

def git(*a, binary=False):
    out = subprocess.run(["git", "-C", root, *a], capture_output=True, check=True).stdout
    return out if binary else out.decode("utf-8", "replace")

def main(argv):
    no_values = "--no-values" in argv
    needles = [] if no_values else [v.encode() for v in values()]
    shapes = True
    if "--tree" in argv:
        for p in git("ls-files").split("\n"):
            if p:
                look_path(os.path.join(root, p), needles, shapes)
    elif "--staged" in argv:
        for p in git("diff", "--cached", "--name-only", "--diff-filter=ACMR").split("\n"):
            if p:
                data = git("show", f":{p}", binary=True)
                look(data, p, needles, shapes)
                if p.endswith(".tar.gz"):
                    look_archive(data, p, needles, shapes)
    elif "--stdin-files" in argv:
        for p in sys.stdin.read().split("\n"):
            if p.strip():
                look_path(p.strip(), needles, shapes)
    else:
        paths = [a for a in argv if not a.startswith("--")]
        if not paths:
            print(__doc__)
            return 2
        for p in paths:
            look_path(p, needles, shapes)
    for h in hits:
        print("leak-check: " + h)
    print(f"leak-check: {len(hits)} place(s); {len(needles)} secret value(s) and {len(SHAPES)} shape(s) looked for")
    if not needles and not no_values:
        print("leak-check: note: no secret values on this machine to look for (shapes only)")
    return 1 if hits else 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
