#!/usr/bin/env bash
# The guards' own tests, without a model, without real mail hosts: the net-guard checker with loopback listeners, the docker shim with a fake docker,
# and the identity-provider guard with a throwaway container of its own (needs docker; skipped without it).
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# --- net-guard: the checker REFUSES when a target is reachable, passes when none is (unguarded wrapper, loopback listeners only)
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
python3 - "$port" <<'PY' &
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(8); s.settimeout(30)
try:
    while True:
        c, _ = s.accept(); c.close()
except Exception:
    pass
PY
lp=$!; sleep 0.5
NET_GUARD_WRAP=none NET_GUARD_TARGETS="127.0.0.1:$port" "$here/lib/net-guard.sh" selftest >/dev/null 2>&1 && bad "net-guard passes although a target is reachable" || ok "net-guard refuses when a target is reachable"
dead="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
NET_GUARD_WRAP=none NET_GUARD_TARGETS="127.0.0.1:$dead" "$here/lib/net-guard.sh" selftest >/dev/null 2>&1 && ok "net-guard passes when nothing is reachable" || bad "net-guard refuses although nothing is reachable"
NET_GUARD_WRAP=none NET_GUARD_STRICT=1 NET_GUARD_TARGETS="127.0.0.1:$dead" "$here/lib/net-guard.sh" selftest >/dev/null 2>&1; [[ $? -eq 3 ]] && ok "strict mode calls an all-unreachable test inconclusive" || bad "strict mode did not flag an inconclusive test"
kill $lp 2>/dev/null; wait $lp 2>/dev/null
if command -v sandbox-exec >/dev/null 2>&1; then
  NET_GUARD_TARGETS="127.0.0.1:$port" "$here/lib/net-guard.sh" selftest >/dev/null 2>&1; [[ $? -ne 99 ]] && ok "sandbox-exec guard runs (macOS)" || bad "sandbox-exec guard not usable"
  # the guard really blocks the mail ports: a loopback listener on 25 is not possible without root, so the policy is checked against a public host only when the machine is online
  sandbox-exec -f "$here/lib/no-smtp.sb" python3 -c "
import socket
s=socket.socket(); s.settimeout(3)
try: s.connect(('127.0.0.1', 25))
except PermissionError: raise SystemExit(0)
except Exception: raise SystemExit(2)
raise SystemExit(1)" && ok "the policy denies a connect to port 25 with a permission error" || bad "the policy did not deny port 25"
else echo "skip sandbox-exec tests (not macOS)"; fi

# --- docker shim with a fake docker that answers inspect from a table
fake="$(mktemp -d)"
cat > "$fake/docker" <<'F'
#!/usr/bin/env bash
if [[ "$1" == container && "$2" == inspect ]]; then
  case "${@: -1}" in
    mine) echo '{"dryrun.run":"r1"}';;
    idp-run) echo '{"com.docker.compose.project":"dryrun-r1-idp"}';;
    david) echo '{"com.docker.compose.project":"eolent-idp-3981b072"}';;
    *) echo null;;
  esac
  exit 0
fi
if [[ "$1" == volume && "$2" == inspect ]]; then
  case "${@: -1}" in *_bindvol) echo "local 3";; *) echo "local 0";; esac
  exit 0
fi
echo "REAL $*"
F
chmod +x "$fake/docker"
shim() { DRYRUN_REAL_DOCKER="$fake/docker" DRYRUN_ID=r1 DRYRUN_ALLOWED_PROJECTS=dryrun-r1 "$here/lib/docker-shim.py" "$@"; }
shim ps >/dev/null 2>&1 && ok "shim: ps allowed" || bad "shim: ps"
shim stop mine >/dev/null 2>&1 && ok "shim: stop of the run's container allowed" || bad "shim: stop mine"
shim rm -f idp-run >/dev/null 2>&1 && ok "shim: rm of the run's compose container allowed" || bad "shim: rm idp-run"
shim stop david >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: stop of David's provider refused" || bad "shim: stop david"
shim rm -f david >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: rm of David's provider refused" || bad "shim: rm david"
shim rm -f unknown >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: rm of an unknown container refused" || bad "shim: rm unknown"
shim run -v /Users:/x alpine ls >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: run with a mount refused" || bad "shim: run -v"
shim run --volumes-from david alpine ls >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: run --volumes-from refused" || bad "shim: run volumes-from"
shim run -dv /Users:/x alpine ls >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: run -dv refused" || bad "shim: run -dv"
shim create -itv /Users:/x alpine >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: create -itv refused" || bad "shim: create -itv"
shim context use other >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: context use refused" || bad "shim: context use"
shim context ls >/dev/null 2>&1 && ok "shim: context ls allowed" || bad "shim: context ls"
shim exec david psql >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: exec in David's provider refused" || bad "shim: exec david"
shim exec -e A=b -u root idp-run ls >/dev/null 2>&1 && ok "shim: exec in the run's container allowed" || bad "shim: exec idp-run"
shim cp david:/etc/passwd /tmp/x >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: cp from David's provider refused" || bad "shim: cp david"
shim logs david >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: logs of David's provider refused" || bad "shim: logs david"
shim rmi postgres >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: rmi refused" || bad "shim: rmi"
shim volume prune -f >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: volume prune refused" || bad "shim: volume prune"
shim system prune -af >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: system prune refused" || bad "shim: system prune"
COMPOSE_PROJECT_NAME=eolent-idp-3981b072 shim compose down -v >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: compose down -v of David's project refused" || bad "shim: compose down david"
COMPOSE_PROJECT_NAME= shim compose down >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: compose down without a project refused" || bad "shim: compose down none"
COMPOSE_PROJECT_NAME=dryrun-r1-idp shim compose down -v >/dev/null 2>&1 && ok "shim: compose down -v of the run's own project allowed" || bad "shim: compose down own"
shim compose -p eolent-idp-3981b072 down >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: compose -p David's project refused" || bad "shim: compose -p david"
shim run --rm -v dryrun-r1-idp_zitadel-bootstrap:/b:ro alpine cat /b/x >/dev/null 2>&1; [[ $? -ne 126 ]] && ok "shim: read-only mount of the run's own project volume allowed" || bad "shim: own ro volume"
for spec in dryrun-r1-idp_zitadel-bootstrap:/b dryrun-r1-idp_x:/b:rw eolent-idp-3981b072_x:/b:ro /Users/x:/b:ro ./x:/b:ro dryrun-r1-idp_x:/b:ro:z; do
  shim run -v "$spec" alpine >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: mount refused ($spec)" || bad "shim: mount $spec"
done
shim run -v dryrun-r1-idp_bindvol:/b:ro alpine >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: a volume with driver options (a possible bind) refused" || bad "shim: bind volume"
shim run -itv dryrun-r1-idp_x:/b:ro alpine >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: -itv cluster refused" || bad "shim: cluster"
shim run -v /var/run/docker.sock:/s alpine >/dev/null 2>&1; [[ $? -eq 126 ]] && ok "shim: docker socket mount refused" || bad "shim: socket"
out="$(shim run alpine true 2>&1)"; [[ "$out" == *"--label dryrun.run=r1"* ]] && ok "shim: run is labelled for the run" || bad "shim: run label ($out)"

# --- identity-provider guard (needs docker)
if docker info >/dev/null 2>&1; then
  "$here/test/idp-guard.test.sh" && ok "idp-guard: snapshot, backup, pause, resume on a throwaway project" || bad "idp-guard test"
else echo "skip idp-guard tests (no docker)"; fi
exit $fail
