#!/usr/bin/env bash
# Everything that needs no agent, no model key, no identity provider and no network except Docker's local daemon.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
fail=0
echo "== python"; out="$(mktemp)"; python3 -m unittest discover -s test -p "*_test.py" >"$out" 2>&1 && tail -3 "$out" || { cat "$out"; fail=1; }; rm -f "$out"
echo "== node"; out="$(mktemp)"; node --test --test-timeout=60000 test/*.test.mjs >"$out" 2>&1 && grep -E "^ℹ (pass|fail)" "$out" || { cat "$out"; fail=1; }; rm -f "$out"
echo "== guards"; test/guards.test.sh || fail=1
[[ -x test/oracle.test.sh ]] && { echo "== oracle self-tests"; test/oracle.test.sh || fail=1; }
exit $fail
