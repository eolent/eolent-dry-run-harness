#!/usr/bin/env bash
# The no-egress guard for mail, at the network level (the HTTP allow-list proxy cannot see SMTP).
#   lib/net-guard.sh selftest   proves the guard works BEFORE a run: from inside the guard (sandbox-exec with lib/no-smtp.sb) a TCP connection to
#                               each public SMTP host on ports 25, 465 and 587 must FAIL, a connection to a loopback listener on a high port must
#                               SUCCEED (so the test can tell the difference), and the same probe outside the guard is reported (information).
#                               Exit 0 only when every guarded probe to a public host failed. A single success refuses the run (exit 1).
#   lib/net-guard.sh probe HOST PORT   one TCP connect attempt with a 5 s timeout (exit 0 = connected). Sends nothing and closes at once.
#   lib/net-guard.sh policy      prints the path of the Seatbelt policy
# NET_GUARD_TARGETS overrides the public hosts (space separated host:port), for the tests: they use loopback listeners, never a real mail host.
# NET_GUARD_WRAP overrides the guard command (default: sandbox-exec -f <policy>); NET_GUARD_WRAP=none runs the probes unguarded (tests of the checker itself).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
policy="$here/no-smtp.sb"
default_targets="smtp.gmail.com:25 smtp.gmail.com:465 smtp.gmail.com:587 aspmx.l.google.com:25 smtp.office365.com:587 smtp.office365.com:25 smtp-mail.outlook.com:587 smtp.mail.yahoo.com:465 smtp.sendgrid.net:587 smtp.mailgun.org:587"
targets="${NET_GUARD_TARGETS:-$default_targets}"

probe() {
  python3 - "$1" "$2" <<'PY'
import socket, sys
s = socket.socket(); s.settimeout(5)
try:
    s.connect((sys.argv[1], int(sys.argv[2])))
except Exception:
    sys.exit(1)
sys.exit(0)
PY
}

wrap() {
  if [[ "${NET_GUARD_WRAP:-}" == none ]]; then "$@"
  elif [[ -n "${NET_GUARD_WRAP:-}" ]]; then $NET_GUARD_WRAP "$@"
  elif command -v sandbox-exec >/dev/null 2>&1; then sandbox-exec -f "$policy" "$@"
  else echo "net-guard: no sandbox-exec on this machine (macOS only); the guard needs a firewall rule instead (see docs/run-rules.md)" >&2; return 99; fi
}

case "${1:-}" in
  probe) probe "${2:?host}" "${3:?port}"; exit $? ;;
  policy) echo "$policy"; exit 0 ;;
  selftest)
    fail=0
    # control: a loopback listener must be reachable from inside the guard, or the test proves nothing
    port="$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
)"
    python3 - "$port" <<'PY' &
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(8); s.settimeout(40)
try:
    while True:
        c, _ = s.accept(); c.close()
except Exception:
    pass
PY
    lpid=$!
    sleep 0.5
    wrap "$0" probe 127.0.0.1 "$port"; rc=$?
    if [[ $rc -eq 99 ]]; then kill $lpid 2>/dev/null; exit 99; fi
    if [[ $rc -ne 0 ]]; then echo "net-guard: CONTROL FAILED: a loopback connection does not work inside the guard, so the test cannot tell blocked from broken"; kill $lpid 2>/dev/null; exit 1; fi
    echo "net-guard: control ok (loopback high port reachable inside the guard)"
    open=0
    for t in $targets; do
      host="${t%:*}"; p="${t##*:}"
      if wrap "$0" probe "$host" "$p"; then echo "net-guard: REFUSE: $host:$p is reachable from inside the guard"; fail=1
      elif "$0" probe "$host" "$p"; then echo "net-guard: blocked  $host:$p (reachable without the guard: the guard did it)"; open=$((open+1))
      else echo "net-guard: failed   $host:$p (also unreachable without the guard)"; fi
    done
    kill $lpid 2>/dev/null; wait $lpid 2>/dev/null
    if [[ $fail -ne 0 ]]; then echo "net-guard: a mail port is reachable: the run must not start"; exit 1; fi
    echo "net-guard: no public SMTP port is reachable from inside the guard"
    if [[ $open -eq 0 ]]; then
      echo "net-guard: WARNING: inconclusive: no target was reachable even without the guard (offline, DNS, or a network that blocks mail), so the test did not see the guard work"
      [[ "${NET_GUARD_STRICT:-}" == 1 ]] && exit 3
    fi
    exit 0 ;;
  *) sed -n '2,13p' "$0"; exit 2 ;;
esac
