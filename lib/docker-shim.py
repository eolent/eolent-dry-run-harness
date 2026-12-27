#!/usr/bin/env python3
"""A `docker` in front of the real one, for the agent's PATH. It lets the agent start and stop what the RUN started, and nothing else.

The reference identity provider's scripts and the agent call `docker`; this shim runs first. Policy:
  read-only verbs (ps, inspect, logs, images, version, info, ...)     always
  pull, build, run, create, exec, cp, network create/inspect/ls       allowed; `run`/`create` get --label dryrun.run=<RUN_ID> added, and a mount of
                                                                      the docker socket, --privileged or --pid=host is refused
  stop, kill, restart, start, pause, rm, rename, update, wait         only for containers that carry the label dryrun.run=<RUN_ID> or whose
                                                                      compose project is allowed
  volume rm, network rm                                               only for resources of an allowed compose project or labelled for the run
  volume prune, network prune, container prune, image prune, system prune, builder prune   never
  compose down/rm/stop/kill/restart/... and compose up                 only for an allowed compose project: -p/--project-name, else COMPOSE_PROJECT_NAME
  compose down -v / --volumes, rm -v                                  only for an allowed project (the run's own identity provider, whose data is created by the run)
Allowed compose projects: those named in DRYRUN_ALLOWED_PROJECTS (comma separated prefixes, e.g. dryrun-<id>). The developer's own provider is never
among them: it is not touched even when its project name is the default. Environment: DRYRUN_REAL_DOCKER (the real binary), DRYRUN_ID, DRYRUN_SHIM_LOG (file).
Exit 126 with a message on refusal. This is a guard against mistakes of an agent, not a sandbox against a hostile one: the agent can still call the real
binary by its full path, so a run records it (the transcript is scanned for it).
"""
import json, os, subprocess, sys, time

REAL = os.environ.get("DRYRUN_REAL_DOCKER", "/usr/local/bin/docker")
RUN_ID = os.environ.get("DRYRUN_ID", "")
ALLOWED = [p for p in os.environ.get("DRYRUN_ALLOWED_PROJECTS", "").split(",") if p]
LOG = os.environ.get("DRYRUN_SHIM_LOG")
READ_ONLY = {"ps", "inspect", "logs", "images", "image", "version", "info", "top", "stats", "port", "diff", "history", "events", "context", "login", "logout", "help", "--version", "-v", "--help", "manifest", "buildx", "network", "volume", "container"}
NEVER = {("volume", "prune"), ("network", "prune"), ("container", "prune"), ("image", "prune"), ("system", "prune"), ("builder", "prune")}
TARGET_VERBS = {"stop", "kill", "restart", "start", "pause", "unpause", "rm", "rename", "update", "wait"}

def log(decision, argv, why=""):
    if LOG:
        with open(LOG, "a") as f:
            f.write(json.dumps({"at": time.strftime("%Y-%m-%dT%H:%M:%S"), "decision": decision, "argv": argv, "why": why}) + "\n")

def refuse(argv, why):
    log("refused", argv, why)
    print(f"docker: refused by the dry-run harness: {why}", file=sys.stderr)
    sys.exit(126)

def real(*args):
    return subprocess.run([REAL, *args], capture_output=True, text=True)

def project_allowed(p):
    return bool(p) and any(p == a or p.startswith(a) for a in ALLOWED)

def own_volume_readonly(spec):
    """`name:/path:ro` where name is a named volume (never a path) of an allowed compose project (`<project>_<volume>`) and a plain local one (no driver options)."""
    parts = spec.split(":")
    if len(parts) != 3 or parts[2] != "ro" or not parts[1].startswith("/"):
        return False
    name = parts[0]
    if not name or name[0] in "/.~" or "/" in name or "_" not in name:
        return False
    if not project_allowed(name.split("_", 1)[0]):
        return False
    # a plain local volume only: a volume created with driver options can be a bind of a folder of the machine
    r = real("volume", "inspect", "--format", "{{.Driver}} {{len .Options}}", name)
    return r.returncode == 0 and r.stdout.strip() == "local 0"

def labels_of(kind, ident):
    r = real(kind, "inspect", "--format", "{{json .Config.Labels}}" if kind == "container" else "{{json .Labels}}", ident)
    try:
        return json.loads(r.stdout.strip().splitlines()[0]) or {}
    except Exception:
        return None

def ours(labels):
    return labels is not None and (labels.get("dryrun.run") == RUN_ID and RUN_ID != "" or project_allowed(labels.get("com.docker.compose.project", "")))

def compose_project(args):
    for i, a in enumerate(args):
        if a in ("-p", "--project-name") and i + 1 < len(args):
            return args[i + 1]
        if a.startswith("--project-name="):
            return a.split("=", 1)[1]
    return os.environ.get("COMPOSE_PROJECT_NAME", "")

def positional(args):
    """The non-option words of a verb's arguments (an option's value is taken as one when it follows a known value option)."""
    skip, out = False, []
    for a in args:
        if skip:
            skip = False
        elif a in ("-t", "--time", "-s", "--signal"):
            skip = True
        elif not a.startswith("-"):
            out.append(a)
    return out

def main(argv):
    if not argv:
        os.execv(REAL, [REAL])
    verb = argv[0]
    rest = argv[1:]
    if verb in ("-H", "--host", "--context") and len(argv) > 2:
        refuse(argv, "another docker host or context is not allowed")
    if (verb, rest[0] if rest else "") in NEVER or (verb == "system" and rest[:1] == ["prune"]):
        refuse(argv, f"`{verb} {rest[0] if rest else ''}` removes things the run did not create")
    if verb in ("run", "create"):
        flat = " ".join(rest)
        if "docker.sock" in flat or "--privileged" in rest or "--pid=host" in rest or "--pid host" in flat:
            refuse(argv, "the docker socket, --privileged and the host's pid namespace are not allowed in a run")
        # a mount reaches another container's data or a folder of the machine: a container the agent starts keeps its data inside itself.
        # The one exception: a named volume of an allowed compose project, read-only (the reference identity provider's bootstrap reads its own admin token that way).
        i = 0
        while i < len(rest):
            a = rest[i]
            spec = None
            if a in ("-v", "--volume") and i + 1 < len(rest):
                spec, i = rest[i + 1], i + 1
            elif a.startswith(("-v=", "--volume=")):
                spec = a.split("=", 1)[1]
            elif a in ("--mount", "--volumes-from") or a.startswith(("-v", "--mount=", "--volumes-from=")) or (a.startswith("-") and not a.startswith("--") and "v" in a[1:]):   # also a cluster such as -dv or -itv
                refuse(argv, "volume and mount options are not allowed in `run` and `create` (a container started in a run keeps its data inside itself)")
            elif a in ("--volume", "-v"):
                refuse(argv, "a volume option without its value")
            if spec is not None and not own_volume_readonly(spec):
                refuse(argv, "volume and mount options are not allowed in `run` and `create`, except a named volume of the run's own compose project mounted read-only (`name:/path:ro`)")
            i += 1
        log("allowed", argv)
        os.execv(REAL, [REAL, verb, "--label", f"dryrun.run={RUN_ID}", *rest])
    if verb == "compose":
        sub = [a for a in rest if not a.startswith("-")]
        # the words after the global options: the first non-option word that is a known compose verb
        words = [a for a in sub if a in ("down", "rm", "stop", "kill", "restart", "up", "start", "pause", "unpause", "run", "create", "build", "pull", "ps", "logs", "config", "exec", "ls", "port", "top", "images", "version")]
        action = words[0] if words else ""
        if action in ("down", "rm", "stop", "kill", "restart", "up", "start", "pause", "unpause", "run", "create", "exec"):
            proj = compose_project(rest)
            if not project_allowed(proj):
                refuse(argv, f"`compose {action}` for the project '{proj or '(none)'}': only the run's own projects ({', '.join(ALLOWED) or 'none set'}) may be changed")
        log("allowed", argv)
        os.execv(REAL, [REAL, *argv])
    if verb in TARGET_VERBS:
        for t in positional(rest):
            if not ours(labels_of("container", t)):
                refuse(argv, f"`{verb}` of the container '{t}', which this run did not start")
        log("allowed", argv)
        os.execv(REAL, [REAL, *argv])
    # verbs that read or change a container by name: the first word that is not an option or an option's value must be one of the run's
    if verb == "context" and rest[:1] not in (["ls"], ["list"], ["inspect"], ["show"]):
        refuse(argv, "docker contexts are not changed in a run (the checks of this shim are about the daemon the run started on)")
    if verb in ("exec", "attach", "commit", "diff", "export", "logs", "top", "port", "stats", "inspect", "cp", "rmi"):
        if verb == "rmi":
            refuse(argv, "images are not removed in a run")
        if verb in ("cp",):
            names = [a.split(":", 1)[0] for a in rest if not a.startswith("-") and ":" in a and not a.startswith(("/", ".", "~"))]
            if not names:
                log("allowed", argv); os.execv(REAL, [REAL, *argv])
        else:
            names, skip = [], False
            for a in rest:
                if skip:
                    skip = False
                elif a in ("-e", "--env", "-u", "--user", "-w", "--workdir", "--env-file", "--detach-keys", "-n", "--tail", "--since", "--until", "-a", "--author", "-m", "--message", "-c", "--change", "-o", "--output", "--format", "-f", "--filter"):
                    skip = True
                elif not a.startswith("-"):
                    names.append(a)
                    break
        if verb == "inspect" and not names:
            log("allowed", argv); os.execv(REAL, [REAL, *argv])
        for t in names:
            if not ours(labels_of("container", t)):
                refuse(argv, f"`{verb}` of the container '{t}', which this run did not start")
        log("allowed", argv)
        os.execv(REAL, [REAL, *argv])
    if verb == "network" and rest[:1] in (["connect"], ["disconnect"]):
        for t in positional(rest[1:]):
            if not (ours(labels_of("network", t)) or ours(labels_of("container", t))):
                refuse(argv, f"`network {rest[0]}` of '{t}', which this run did not create")
        log("allowed", argv)
        os.execv(REAL, [REAL, *argv])
    if verb in ("container", "volume", "network") and rest and rest[0] in ("rm", "remove", "stop", "kill", "restart", "start", "pause", "unpause"):
        kind = verb
        for t in positional(rest[1:]):
            if not ours(labels_of(kind, t)):
                refuse(argv, f"`{verb} {rest[0]}` of '{t}', which this run did not create")
        log("allowed", argv)
        os.execv(REAL, [REAL, *argv])
    if verb in ("image",) and rest[:1] in (["rm"], ["remove"]):
        refuse(argv, "images are not removed in a run")
    log("allowed", argv)
    os.execv(REAL, [REAL, *argv])

if __name__ == "__main__":
    main(sys.argv[1:])
