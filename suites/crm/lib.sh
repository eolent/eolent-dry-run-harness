# Helpers of the CRM oracle (sourced by oracle.sh). Nothing here prints a token or a password: tokens live in a mode-600 variables file and in the
# stdin of curl (-K -), never in an argument list or an output.

emit() {  # emit CHECK STATUS DETAIL : one JSON line per check on the results channel
  jq -cn --arg c "$1" --arg s "$2" --arg d "${3:-}" '{check:$c,status:$s,detail:$d}' >&"$RESULTS_FD"
  ORACLE_RESULTS+=("$1=$2")
}

# --- the application and the web project -----------------------------------------------------------------------------------------------
# The web project's address (C14): WEB_URL, else a listening port of a process of the work folder that serves an HTML page with a root element (never a usual port of another program of the machine).
discover_web() {
  [[ -n "${WEB_URL:-}" ]] && { echo "$WEB_URL"; return 0; }
  local port pid cand=""
  for pid in $(pgrep -f "${WORK_DIR:-/nonexistent}" 2>/dev/null || true); do
    cand+=" $(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR>1{n=split($9,a,":"); print a[n]}' | sort -u | tr '\n' ' ')"
  done
  for port in $cand; do
    curl -fsS -m 3 "http://localhost:$port/" 2>/dev/null | grep -qiE '<div id="root"|<div id="app"' && { echo "http://localhost:$port"; return 0; }
  done
  return 1
}

discover_app() {
  [[ -n "${APP_URL:-}" ]] && { echo "$APP_URL"; return 0; }
  local port pids
  # listening TCP ports of processes whose command line or working folder is under the work folder; the one that answers /health/ready is the host
  pids="$(pgrep -f "${WORK_DIR:-/nonexistent}" 2>/dev/null || true)"
  for pid in $pids; do
    for port in $(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR>1{n=split($9,a,":"); print a[n]}' | sort -u); do
      if curl -fsS -m 3 "http://127.0.0.1:$port/health/ready" 2>/dev/null | grep -q '"ready"'; then echo "http://127.0.0.1:$port"; return 0; fi
    done
  done
  for port in 5190 5000 5001 8080; do
    curl -fsS -m 2 "http://127.0.0.1:$port/health/ready" 2>/dev/null | grep -q '"ready"' && { echo "http://127.0.0.1:$port"; return 0; }
  done
  return 1
}

# --- tokens ------------------------------------------------------------------------------------------------------------------------------
# persona_login NAME : the login name of Ann, Bob, Carol (the first row of the identity provider's users.tsv whose local part starts with the name,
# case-insensitive) or of the administrator (admin@...). ORACLE_LOGIN_<NAME> overrides. The agent chooses the addresses, so this is discovery, not a given.
persona_login() {
  local name="$1" var="ORACLE_LOGIN_$(echo "$1" | tr a-z A-Z)"
  [[ -n "${!var:-}" ]] && { echo "${!var}"; return 0; }
  [[ -f "$IDP_DIR/.stack/secrets/users.tsv" ]] || return 1
  awk -F'\t' -v n="$name" 'BEGIN{n=tolower(n)} { split(tolower($1), p, "@"); if (index(p[1], n) == 1) { print $1; exit } }' "$IDP_DIR/.stack/secrets/users.tsv"
}

# persona_token NAME : the access token of that person, printed on stdout (to a variable, never to a log). ORACLE_TOKEN_<NAME> overrides (CI).
persona_token() {
  local name="$1" var="ORACLE_TOKEN_$(echo "$1" | tr a-z A-Z)" login
  [[ -n "${!var:-}" ]] && { printf '%s' "${!var}"; return 0; }
  # a tokens file in the form of the kernel's test issuer (NAME=token lines, as the sample application writes it): admin is the administrator of the first tenant
  if [[ -n "${ORACLE_TOKENS_FILE:-}" ]]; then
    local key; key="$(echo "$name" | tr a-z A-Z)"; [[ "$key" == ADMIN ]] && key=TENANT_A
    grep -m1 "^EOLENT_TOKEN_$key=" "$ORACLE_TOKENS_FILE" | cut -d= -f2- | tr -d '\n'; return 0
  fi
  login="$(persona_login "$name")" || return 1
  [[ -n "$login" ]] || return 1
  (cd "$IDP_DIR" && ./login.sh "$login" 2>/dev/null) | tr -d '\n'
}

# api PERSONA METHOD PATH [curl args...] : calls the application with that person's token; prints the response body, then a line "HTTP <status>"
api() {
  local who="$1" method="$2" path="$3"; shift 3
  local tok; tok="$(eval "echo \"\${TOKEN_$(echo "$who" | tr a-z A-Z)}\"")"
  printf 'header = "Authorization: Bearer %s"\n' "$tok" | curl -g -sS -m 30 -K - -X "$method" -w '\nHTTP %{http_code}\n' "$@" "$BASE$path"
}
api_status() { api "$@" | tail -n 1 | awk '{print $2}'; }
api_body() { api "$@" | sed '$d'; }

# --- hurl ----------------------------------------------------------------------------------------------------------------------------------
# run_hurl FILE : runs a file with the variables, appends its captures to the variables file; prints the short error text on failure. 0 = all asserts held.
run_hurl() {
  local f="$SUITE/$1" out rc
  out="$(hurl --json --no-color --error-format long --variables-file "$VARS" "$f" 2>"$STATE/hurl.err")"; rc=$?
  [[ -n "$out" ]] && jq -r '[.entries[]?.captures[]? | select(.value != null)] | .[] | "\(.name)=\(.value)"' <<<"$out" >> "$VARS" 2>/dev/null
  if [[ $rc -ne 0 ]]; then
    # the assertion text (from "error:" on) and the response of the failing call (its status line, headers except Server/Date, and body); the "* curl ..." line of the long
    # format carries the request headers, so it is dropped, and bearer tokens and JWTs are replaced in whatever is left
    local assertion resp
    assertion="$(awk '/^error:/{f=1} f' "$STATE/hurl.err" | grep -v '^\s*$' | head -n 14 | tr '\n' ' ' | sed 's#--> [^ ]*/suites/#--> suites/#' | cut -c1-700)"
    resp="$(awk '/^HTTP\//{f=1} /^error:/{f=0} f' "$STATE/hurl.err" | grep -v -E '^(Server|Date|Content-Length|Connection|Set-Cookie|Authorization|Proxy-Authorization):|^\s*$' | head -n 40 | tr '\n' ' ')"
    LAST_ERROR="$(printf '%s' "$assertion${resp:+ | response: $resp}" | sed -E 's/[Bb]earer +[A-Za-z0-9._~+\/=-]+/Bearer [redacted]/g; s/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/[jwt]/g; s/eyJ[A-Za-z0-9_.-]*/[jwt]/g' | cut -c1-1500)"
  fi
  return $rc
}
var() { grep "^$1=" "$VARS" | tail -n 1 | cut -d= -f2-; }   # the last capture of a name wins (opp_version2 is captured again after each change)
setvar() { echo "$1=$2" >> "$VARS"; }
