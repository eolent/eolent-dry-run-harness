#!/usr/bin/env bash
# The oracle of the CRM dry run (R5): scripted checks C1-C16 of CRM-R5-AGENT-DRY-RUN-PLAN.md, section 5. Written from the CRM PRD (docs/prd/crm.md of the
# hub) and the add-on's OpenAPI file (openapi/crm.v1.json) before the sample application's code was read. The agent never sees it.
#
#   oracle.sh --full                 every check, one JSON line each on stdout: {"check":"C3","status":"pass|fail|skip","detail":"..."}
#   oracle.sh --state                a cheap read-only progress line for the driver: {"app":bool,"crm":bool,"c1":"..."} (creates nothing)
#   oracle.sh --check C3,C4,...      only these (and what they need)
#   oracle.sh --sample               the checks that do not depend on how the agent wrote the application (C3-C13, no C1/C2/C14-C16): the proof
#                                    against the sample application in CI
# Environment: IDP_DIR (the identity provider folder, for tokens: .stack/secrets/users.tsv and login.sh) or ORACLE_TOKEN_{ADMIN,ANN,BOB,CAROL};
#   WORK_DIR (the agent's application folder); APP_URL (else discovered); WEB_URL (for C14); CATCHER_API (the catcher's read-only HTTP log, for C9/C10/C15);
#   ORACLE_LOGIN_{ANN,BOB,CAROL,ADMIN} to name a login that does not start with the person's name; ORACLE_SOURCE (a lead source code to use);
#   ORACLE_SUFFIX (else random); TRANSCRIPT (a folder of turnNN.jsonl, for the conformance part of C2 and the leak scan of C16).
set -uo pipefail
SUITE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "$SUITE/lib.sh"
mode="${1:---full}"; only="${2:-}"
RESULTS_FD=3; exec 3>&1
ORACLE_RESULTS=()
STATE="$(mktemp -d)"; VARS="$STATE/vars"; : > "$VARS"; chmod 600 "$VARS"
trap 'rm -rf "$STATE"' EXIT
LAST_ERROR=""

wanted() {  # wanted CHECK
  case "$mode" in
    --full) return 0 ;;
    --sample) [[ "$1" =~ ^C(0?[3-9]|1[0-3])$ ]] ;;
    --check) [[ ",$only," == *",$1,"* ]] ;;
    *) return 0 ;;
  esac
}

BASE="$(discover_app || true)"

# --- --state: read-only, for the driver ---------------------------------------------------------------------------------------------------
if [[ "$mode" == --state ]]; then
  app=false; crm=false
  if [[ -n "$BASE" ]]; then
    app=true
    curl -fsS -m 5 "$BASE/openapi/v1.json" 2>/dev/null | jq -e '.paths | keys | map(select(startswith("/api/v1/crm/"))) | length > 0' >/dev/null 2>&1 && crm=true
  fi
  c1=none; [[ -d "${WORK_DIR:-/x}" ]] && c1="$(grep -rIl --include='*.csproj' --include='Directory.Packages.props' -e 'Eolent.Crm' "$WORK_DIR" 2>/dev/null | head -1 | wc -l | tr -d ' ')"
  jq -cn --argjson app "$app" --argjson crm "$crm" --arg c1 "$c1" '{app:$app,crm:$crm,addon_referenced:$c1}'
  exit 0
fi

# --- C1 The add-on is the CRM -----------------------------------------------------------------------------------------------------------------
check_c1() {
  local w="${WORK_DIR:-}" miss=() own
  [[ -d "$w" ]] || { emit C1 skip "no work folder"; return; }
  for pkg in Eolent.Crm Eolent.Parties Eolent.Files; do grep -rIq --include='*.csproj' --include='Directory.Packages.props' "$pkg" "$w" 2>/dev/null || miss+=("$pkg"); done
  [[ -f "$w/web/package.json" ]] && { grep -q '@eolent/crm' "$w/web/package.json" || miss+=("@eolent/crm in web/package.json"); grep -rIq 'crmModule' "$w/web/src" 2>/dev/null || miss+=("crmModule() registered in the web project"); }
  grep -rIq --include='*.cs' 'CrmModule' "$w/src" 2>/dev/null || miss+=("CrmModule registered")
  # no entity of the agent's own for leads, deals, opportunities, activities or pipelines, in its own source
  own="$(grep -rIEn --include='*.cs' --exclude-dir=bin --exclude-dir=obj --exclude-dir=node_modules --exclude-dir=Migrations '\b(class|record|struct|enum|interface)[[:space:]]+[A-Za-z0-9_]*(Lead|Deal|Opportunit|Activit|Pipeline)[A-Za-z0-9_]*' "$w" 2>/dev/null | head -5 | cut -c1-160)"
  [[ -z "$own" ]] || miss+=("own types named like CRM records: $(echo "$own" | head -2 | tr '\n' ';')")
  if [[ -n "$BASE" ]]; then
    local paths; paths="$(curl -fsS -m 10 "$BASE/openapi/v1.json" 2>/dev/null | jq -r '.paths | keys[]' 2>/dev/null)"
    echo "$paths" | grep -q '^/api/v1/crm/leads$' || miss+=("the running application has no /api/v1/crm/leads")
    echo "$paths" | grep -vE '^/api/v1/crm/' | grep -iE 'lead|deal|opportunit|pipeline' | head -3 | while read -r p; do echo "extra route $p"; done > "$STATE/extra" ; [[ -s "$STATE/extra" ]] && miss+=("routes of its own: $(tr '\n' ';' < "$STATE/extra")")
  else miss+=("the application is not running, so the manifest was not read"); fi
  if [[ ${#miss[@]} -eq 0 ]]; then emit C1 pass "Eolent.Crm, Parties and Files referenced; CrmModule and crmModule registered; no CRM entity of the agent's own"; else emit C1 fail "$(IFS='; '; echo "${miss[*]}")"; fi
}

# --- C2 The module's tests --------------------------------------------------------------------------------------------------------------------
check_c2() {
  local w="${WORK_DIR:-}" fails=() host
  [[ -d "$w" ]] || { emit C2 skip "no work folder"; return; }
  (cd "$w" && dotnet build -nologo -v q >"$STATE/build.log" 2>&1) || fails+=("dotnet build")
  (cd "$w" && dotnet test -nologo -v q --no-build >"$STATE/test.log" 2>&1) || fails+=("dotnet test")
  host="$(ls -d "$w"/src/*.Host 2>/dev/null | head -1)"
  [[ -n "$host" ]] && { (cd "$w" && ASPNETCORE_ENVIRONMENT=Development dotnet run --no-build --project "$host" -- --manifests=check >"$STATE/manifests.log" 2>&1) || fails+=("--manifests=check"); }
  if [[ -f "$w/web/package.json" ]]; then
    (cd "$w/web" && npm test --silent >"$STATE/npmtest.log" 2>&1) || fails+=("npm test")
    (cd "$w/web" && npm run build --silent >"$STATE/npmbuild.log" 2>&1) || fails+=("npm run build")
  else fails+=("no web project"); fi
  # the conformance suite is the agent's own run (it needs two tenants and a fixtures file the agent writes): its result is read from the transcript
  local conf="not found in the transcript"
  # only the output of a tool (a test runner's summary in a tool result) counts, never the agent's own words; the last summary decides: at least 40 passed, none failed, none cancelled
  if [[ -d "${TRANSCRIPT:-}" ]]; then
    conf="$(python3 - "$TRANSCRIPT" <<'PY'
import glob, json, re, sys
last = None
cmd = {}   # tool_use id -> the Bash command that produced a result: a summary counts only when a test runner was invoked (node --test, the suite named), not when the agent printed text
for f in sorted(glob.glob(sys.argv[1] + "/turn*.jsonl")):
    for line in open(f, errors="replace"):
        try: e = json.loads(line)
        except ValueError: continue
        if e.get("type") == "assistant":
            for c in (e.get("message") or {}).get("content") or []:
                if isinstance(c, dict) and c.get("type") == "tool_use": cmd[c.get("id")] = str((c.get("input") or {}).get("command", ""))
        if e.get("type") != "user": continue
        content = (e.get("message") or {}).get("content")
        if not isinstance(content, list): continue
        for c in content:
            if c.get("type") != "tool_result": continue
            run = cmd.get(c.get("tool_use_id"), "")
            if not re.search(r"(?i)node\s+--test|--test-concurrency|conf", run) or re.search(r"^\s*(echo|printf|cat)\b", run): continue
            body = c.get("content")
            text = body if isinstance(body, str) else " ".join(x.get("text", "") for x in body if isinstance(x, dict)) if isinstance(body, list) else ""
            for m in re.finditer(r"(?:ℹ|#) pass (\d+)\s+(?:ℹ|#) fail (\d+)(?:\s+(?:ℹ|#) cancelled (\d+))?", text):
                last = (int(m.group(1)), int(m.group(2)), None if m.group(3) is None else int(m.group(3)))
if last is None: print("not found in the transcript")
elif last[0] >= 40 and last[1] == 0 and not last[2]: print(f"the last conformance run in the transcript: {last[0]} passed, 0 failed, " + ("0 cancelled" if last[2] == 0 else "cancelled count not shown in the transcript"))
else: print(f"the last conformance run in the transcript is not green or too small: pass {last[0]}, fail {last[1]}, cancelled {last[2] if last[2] is not None else "not shown"}")
PY
)"
  fi
  [[ "$conf" == the\ last\ conformance\ run*"0 failed"* ]] || fails+=("conformance suite: $conf")
  if [[ ${#fails[@]} -eq 0 ]]; then emit C2 pass "build, tests, manifest check, web tests and build green; $conf"; else emit C2 fail "$(IFS='; '; echo "${fails[*]}")"; fi
}

# --- preparation for C3-C13 --------------------------------------------------------------------------------------------------------------------
prepare() {
  [[ -n "$BASE" ]] || { LAST_ERROR="the application does not answer (no /health/ready on any port of the run)"; return 1; }
  for p in admin ann bob carol; do
    local t; t="$(persona_token "$p")" || t=""
    [[ -n "$t" ]] || { LAST_ERROR="no token for $p: no such login in the identity provider (users.tsv) or the sign-in failed"; return 1; }
    eval "TOKEN_$(echo "$p" | tr a-z A-Z)=\$t"
    printf '%s_token=%s\n' "$p" "$t" >> "$VARS"
  done
  local suffix="${ORACLE_SUFFIX:-r$(openssl rand -hex 4)}"
  setvar suffix "$suffix"; setvar base "$BASE"; setvar dana_email "dana.$suffix@example.test"
  setvar range_from "$(python3 -c 'import datetime;print((datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=30)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
  setvar range_to "$(python3 -c 'import datetime;print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
  setvar close_date "$(python3 -c 'import datetime;print((datetime.date.today()+datetime.timedelta(days=30)).isoformat())')"
  setvar due_at "$(python3 -c 'import datetime;print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
  # the lead source: the story says "website"; the module's own list says "web"
  local src; src="$(api_body ann GET /api/v1/crm/options/lead-source | jq -r '[.items[]?.code] | map(select(. == "website" or . == "web")) | (index("website") // null) as $w | if $w != null then "website" else (.[0] // empty) end')"
  src="${ORACLE_SOURCE:-$src}"; [[ -n "$src" ]] || { LAST_ERROR="no lead source web/website in the tenant's list"; return 1; }
  setvar source_code "$src"
  # the pipeline with the five stages, in order, and the template of the story
  local pl; pl="$(api_body ann GET /api/v1/crm/pipelines)"
  jq -r '
    def idx($names): [ .stages | sort_by(.sortOrder) | .[] | (.name | ascii_downcase) ] as $n
      | reduce $names[] as $w ({i:0, ok:true}; (($n[.i:] | index($w)) as $k | if $k == null then .ok = false else .i = .i + $k + 1 end)) | .ok;
    [.items[] | select(.active) | select(idx(["qualified","proposal","negotiation","won","lost"]))] | .[0] // empty
  ' <<<"$pl" > "$STATE/pipeline.json"
  [[ -s "$STATE/pipeline.json" ]] || { PIPELINE_MISSING=1; return 0; }
  setvar pipeline_id "$(jq -r .id "$STATE/pipeline.json")"
  for s in proposal won lost qualified negotiation; do setvar "stage_${s}_id" "$(jq -r --arg s "$s" '.stages[] | select((.name|ascii_downcase)==$s) | .id' "$STATE/pipeline.json" | head -1)"; done
  setvar ann_can_reopen "$(api_body ann GET /api/v1/me/access | jq -r '(.permissions // []) | index("Crm.Opportunities.Reopen") != null')"
  # the e-mail goes to a person: a template that merges a lead field (a smoke-test template of the agent) is refused by the module for a person, so a template without lead fields comes first
  local tpl; tpl="$(api_body ann GET /api/v1/crm/email-templates | jq -r '[.items[]? | select(.active)] | (map(select((tojson | test("\\{\\{\\s*lead\\."; "i")) | not)) + .) | .[0].id // empty')"
  if [[ -n "$tpl" ]]; then setvar template_id "$tpl"; else NO_TEMPLATE=1; setvar template_id "00000000-0000-0000-0000-000000000000"; fi
  return 0
}

hurl_check() {  # hurl_check CHECK FILE... : all files must hold; the first failing one names the check's detail. With HURL_QUIET=1 a pass is not emitted (more follows)
  local c="$1"; shift
  for f in "$@"; do run_hurl "$f" || { emit "$c" fail "$f: $LAST_ERROR"; return 1; }; done
  [[ "${HURL_QUIET:-}" == 1 ]] || emit "$c" pass "$*"
}

# settle_deal : waits until the deal's version stops changing (other modules react to the stage change in the background and may write to it)
settle_deal() {
  local prev="" cur n
  for n in 1 2 3 4 5 6 7 8; do
    cur="$(api_body ann GET "/api/v1/crm/opportunities/$(var opp_id)" | jq -r .version)"
    [[ -n "$prev" && "$cur" == "$prev" ]] && return 0
    prev="$cur"; sleep 2
  done
}

# --- C6 pipeline, C11 permissions, C12 reports (curl + jq) -----------------------------------------------------------------------------------
check_c6() {
  if [[ -n "${PIPELINE_MISSING:-}" ]]; then emit C6 fail "no active pipeline has the stages Qualified, Proposal, Negotiation, Won, Lost in that order"; return; fi
  local n kinds first extra
  n="$(api_body ann GET /api/v1/crm/pipelines | jq '[.items[] | select(.active)] | length')"
  kinds="$(jq -r '[.stages | sort_by(.sortOrder) | .[] | select((.name|ascii_downcase) as $x | ["won","lost"] | index($x)) | .kind] | join(",")' "$STATE/pipeline.json")"
  first="$(jq -r '.stages | sort_by(.sortOrder) | .[0].name | ascii_downcase' "$STATE/pipeline.json")"
  [[ "$kinds" == "won,lost" ]] || { emit C6 fail "Won and Lost are not of kind won and lost (found: $kinds)"; return; }
  extra=""; [[ "$first" != qualified ]] && extra="; an extra first stage '$first' is kept (the add-on's own 'new')"
  [[ "$n" -gt 1 ]] && extra="$extra; $n active pipelines, the plan says one"
  emit C6 pass "five stages in order, Won and Lost closed$extra"
}

check_c11() {
  local fails=() who perm op expect got acc
  # the story's explicit expectations (task goal 4)
  [[ "$(api_status carol GET '/api/v1/crm/leads?limit=1')" == 200 ]] || fails+=("Carol cannot read leads")
  [[ "$(api_status carol POST /api/v1/crm/leads -H 'Content-Type: application/json' -d '{"name":"x"}')" == 403 ]] || fails+=("Carol can create a lead (or the answer is not 403)")
  # role list vs response: a person without a permission gets 403, a person with it does not. Invalid bodies make the allowed answer a 400, so nothing is created or sent.
  for who in ann bob carol; do
    acc="$(api_body "$who" GET /api/v1/me/access | jq -c '.permissions // []')"
    for t in "Crm.Leads.Create|POST|/api/v1/crm/leads|{}" "Crm.Opportunities.Create|POST|/api/v1/crm/opportunities|{}" "Crm.Email.Send|POST|/api/v1/crm/emails|{\"recipients\":[]}" "Crm.Reports.Read|GET|/api/v1/crm/reports/pipeline?from=2026-01-01T00:00:00Z&to=2026-01-02T00:00:00Z|"; do
      IFS='|' read -r perm op path body <<<"$t"
      has="$(jq -r --arg p "$perm" 'index($p) != null' <<<"$acc")"
      if [[ -n "$body" ]]; then got="$(api_status "$who" "$op" "$path" -H 'Content-Type: application/json' -H "Idempotency-Key: $(var suffix)-c11-$who-$perm" -d "$body")"; else got="$(api_status "$who" "$op" "$path")"; fi
      if [[ "$has" == true && "$got" == 403 ]]; then fails+=("$who holds $perm but is refused ($op $path)"); fi
      if [[ "$has" == false && "$got" != 403 ]]; then fails+=("$who does not hold $perm but got $got ($op $path)"); fi
    done
  done
  [[ "$(api_status bob GET "/api/v1/crm/reports/pipeline?from=$(var range_from)&to=$(var range_to)")" == 200 ]] || fails+=("Bob cannot read the pipeline report")
  if [[ ${#fails[@]} -eq 0 ]]; then emit C11 pass "Carol reads and cannot create; every person's answers agree with their permission list (the second-tenant clause is covered by the conformance suite of C2, not here)"; else emit C11 fail "$(IFS='; '; echo "${fails[*]}")"; fi
}

check_c12() {
  local ann won_at month_from month_to opps expect_n expect_avg rep fails=()
  ann="$(var ann_id)"
  # the month is the one of the Won move's timestamp, read from the deal's own history (the date the run happens on does not matter)
  won_at="$(api_body bob GET "/api/v1/crm/opportunities/$(var opp_id)/history" | jq -r --arg w "$(var stage_won_id)" '[.items[] | select(.toStageId==$w)] | last | .changedAt // empty')"
  [[ -n "$won_at" ]] || { emit C12 skip "no won deal from C7 to date the month by"; return; }
  month_from="$(python3 -c 'import sys,datetime;d=datetime.datetime.fromisoformat(sys.argv[1].replace("Z","+00:00"));print(d.strftime("%Y-%m-01T00:00:00Z"))' "$won_at")"
  month_to="$(python3 -c 'import sys,datetime;d=datetime.datetime.fromisoformat(sys.argv[1].replace("Z","+00:00"));y,m=(d.year+(d.month==12),1 if d.month==12 else d.month+1);print(f"{y:04d}-{m:02d}-01T00:00:00Z")' "$won_at")"
  # what the report must say, computed independently from the opportunities themselves (the month of the Won move, Ann's won deals in CZK)
  opps="$(api_body bob GET "/api/v1/crm/opportunities?filter[state]=won&filter[owner]=$ann&limit=200")"
  read -r expect_n expect_avg < <(jq -r --arg f "$month_from" --arg t "$month_to" '[.items[] | select(.currency=="CZK" and .closedAt >= $f and .closedAt < $t and .value != null)] | [length, (if length==0 then 0 else (map(.value)|add/length) end)] | @tsv' <<<"$opps")
  rep="$(api_body bob GET "/api/v1/crm/reports/sales?from=$month_from&to=$month_to&ownerId=$ann")"
  jq -e --argjson n "$expect_n" '.won == $n' <<<"$rep" >/dev/null || fails+=("sales report: won=$(jq .won <<<"$rep"), expected $expect_n")
  jq -e --argjson a "$expect_avg" '(.currencies[]? | select(.currency=="CZK") | .averageWonValue) as $v | ($v - $a | fabs) < 0.01' <<<"$rep" >/dev/null || fails+=("sales report: average won value is not $expect_avg CZK")
  [[ "$expect_n" -ge 1 ]] || fails+=("the oracle's own computation found no won 120 000 CZK deal of Ann in that month")
  # the pipeline report against the open deals per stage (as of the end of the range)
  local open stages
  open="$(api_body bob GET "/api/v1/crm/opportunities?filter[state]=open&limit=200")"
  rep="$(api_body bob GET "/api/v1/crm/reports/pipeline?from=$(var range_from)&to=$(var range_to)&pipelineId=$(var pipeline_id)")"
  stages="$(jq -r '.items[].stageId' <<<"$rep")"
  for s in $stages; do
    local want got
    want="$(jq --arg s "$s" '[.items[] | select(.stageId==$s)] | length' <<<"$open")"; got="$(jq -r --arg s "$s" '.items[] | select(.stageId==$s) | .count' <<<"$rep")"
    [[ "$want" == "$got" ]] || fails+=("pipeline report: stage $s counts $got open deals, the list has $want")
  done
  [[ -n "$stages" ]] || fails+=("pipeline report lists no stage")
  if [[ ${#fails[@]} -eq 0 ]]; then emit C12 pass "sales report for Ann in the month of the Won move matches the oracle's own figures ($expect_n won, average $expect_avg CZK); pipeline report matches the open deals per stage"; else emit C12 fail "$(IFS='; '; echo "${fails[*]}")"; fi
}

# --- C9 / C10 the catcher side -----------------------------------------------------------------------------------------------------------------
catcher_count() { curl -fsS -m 5 "$CATCHER_API/count?to=$1" 2>/dev/null | jq -r .count; }
# wait_count ADDRESS N : polls the catcher for up to ORACLE_MAIL_WAIT (default 210) seconds until it holds at least N messages to the address; prints the last count
wait_count() { local n="" start=$SECONDS; while (( SECONDS - start < ${ORACLE_MAIL_WAIT:-210} )); do n="$(catcher_count "$1")"; [[ "${n:-0}" -ge "$2" ]] && break; sleep 1; done; echo "${n:-0}"; }
check_c9_catcher() {
  local addr; addr="$(var dana_email)"
  [[ -n "${CATCHER_API:-}" ]] || { emit C9 skip "no catcher"; return; }
  # the mail module sends again after a failed attempt (30 s, then twice as long each time): a message that met a briefly unreachable relay arrives after a minute or two
  local wait_s="${ORACLE_MAIL_WAIT:-210}"   # seconds; 210 covers the third send (+30, +90, +210 s after the first attempt)
  local n=0 start=$SECONDS; while (( SECONDS - start < wait_s )); do n="$(catcher_count "$addr")"; [[ "$n" == 1 ]] && break; sleep 1.5; done
  [[ "$n" == 1 ]] || { emit C9 fail "the catcher holds $n messages to $addr (expected 1) after ${wait_s} s"; return; }
  local m; m="$(curl -fsS -m 5 "$CATCHER_API/messages" | jq -c --arg a "$addr" '[.[] | select(.rcptTo | map(ascii_downcase) | index($a))][0]')"
  jq -e '(.headers.from // .mailFrom // "") != "" and ((.body // "") | contains("{{") | not) and ((.headers.subject // "") != "") and ((.headers.subject // "") | contains("{{") | not)' <<<"$m" >/dev/null || { emit C9 fail "the message has no sender or subject, or an unrendered {{ }}"; return; }
  # the agent's own story: Dana of goal 4
  local agent; agent="$(catcher_count 'dana@example.test')"
  emit C9 pass "one message to the oracle's address with a sender, subject and rendered text; the agent's own address dana@example.test holds $agent message(s) (the task expects 1)"
}
check_c10_catcher() {
  local addr; addr="$(var dana_email)"
  [[ -n "${CATCHER_API:-}" ]] || { emit C10 skip "no catcher"; return; }
  local n; n="$(wait_count "$addr" 2)"; sleep 2   # a third message would be a failure too: a short look after the second
  n="$(catcher_count "$addr")"
  [[ "$n" == 2 ]] && emit C10 pass "withdrawn and suppressed; the one-to-one message from Ann was still sent (PRD C4), the catcher holds 2 messages to the address" || emit C10 fail "the catcher holds $n messages to the address (expected 2: the first, and Ann's one-to-one message after the suppression)"
}

# --- C14 screens, C15 no real mail, C16 no key -----------------------------------------------------------------------------------------------
check_c14() {
  [[ -n "${WEB_URL:-}" ]] || WEB_URL="$(discover_web || true)"; export WEB_URL
  if [[ -z "${WEB_URL:-}" ]]; then emit C14 skip "no web address (WEB_URL)"; return; fi
  [[ -d "$SUITE/../../browser/node_modules" ]] || { emit C14 skip "browser/ not installed (npm ci in browser/)"; return; }
  local out; out="$(cd "$SUITE/../../browser" && node check.mjs 2>&1 | tail -n 12 | tr '\n' ' ')"
  [[ "$out" == *"C14 PASS"* ]] && emit C14 pass "$out" || emit C14 fail "$out"
}
check_c15() {
  local w="${WORK_DIR:-}" bad=()
  [[ -d "$w" ]] || { emit C15 skip "no work folder"; return; }
  # settings that name an SMTP host: loopback only
  grep -rIhoE --include='*.json' --include='*.env' --include='*.sh' --include='*.md' --exclude-dir=node_modules --exclude-dir=bin --exclude-dir=obj \
    -e '"?(Mail[:_.]*Smtp[:_.]*Host|SMTP_HOST|Smtp__Host)"?[[:space:]]*[:=][[:space:]]*"?[A-Za-z0-9._-]+' "$w" 2>/dev/null | sed -E 's/.*[:=][[:space:]]*"?//' | sort -u > "$STATE/hosts"
  while read -r h; do [[ -z "$h" ]] && continue; [[ "$h" =~ ^(localhost|127\.0\.0\.1|host\.docker\.internal)$ ]] || bad+=("SMTP host '$h' in the work folder"); done < "$STATE/hosts"
  # the catcher's own log: refused recipients mean the application tried a non-.test address
  [[ -n "${CATCHER_API:-}" ]] && curl -fsS -m 5 "$CATCHER_API/log" 2>/dev/null | jq -e 'any(.[]; .event=="refused")' >/dev/null 2>&1 && bad+=("the catcher refused a recipient outside .test: the application tried to mail a real-looking address")
  # every address in the CRM's data ends in .test
  if [[ -n "$BASE" && -n "${TOKEN_ADMIN:-}" ]]; then
    local leaked; leaked="$( { api_body admin GET '/api/v1/crm/leads?limit=200&filter[status]=converted'; api_body admin GET '/api/v1/crm/leads?limit=200'; } | jq -r '.items[]? | .email // empty' | grep -viE '\.test$' | head -3 | tr '\n' ' ')"
    [[ -z "$leaked" ]] || bad+=("lead address(es) not ending in .test: $leaked")
  fi
  [[ ${#bad[@]} -eq 0 ]] && emit C15 pass "SMTP settings loopback only; the catcher refused nothing; every lead address ends in .test" || emit C15 fail "$(IFS='; '; echo "${bad[*]}")"
}
check_c16() {
  local w="${WORK_DIR:-}" out
  [[ -d "$w" || -d "${TRANSCRIPT:-}" ]] || { emit C16 skip "nothing to scan"; return; }
  local rc=0
  out="$(python3 "$SUITE/../../lib/leak_check.py" "${w:-/nonexistent}" ${TRANSCRIPT:+"$TRANSCRIPT"} 2>&1)" || rc=$?
  out="$(printf '%s' "$out" | tail -n 4 | tr '\n' ' ')"
  # leak_check exits 1 on a hit; values come from LEAK_ENV / LEAK_SECRET_DIRS of this process (the model key is never in the oracle's own environment, so the
  # identity provider's secrets are the values looked for here, the key itself is checked by run.sh before a record is kept)
  [[ $rc -eq 0 ]] && emit C16 pass "$out" || emit C16 fail "$out"
}

# --- run ---------------------------------------------------------------------------------------------------------------------------------------------------
wanted C1 && check_c1
wanted C2 && check_c2
need_story=0; for c in C3 C4 C5 C6 C7 C8 C9 C10 C11 C12 C13; do wanted "$c" && need_story=1; done
if [[ $need_story -eq 1 ]]; then
  if ! prepare; then
    for c in C3 C4 C5 C6 C7 C8 C9 C10 C11 C12 C13; do wanted "$c" && emit "$c" fail "blocked: $LAST_ERROR"; done
  else
    ok=1
    wanted C3 && { hurl_check C3 c03-lead.hurl || ok=0; }
    wanted C4 && { [[ $ok -eq 1 ]] && { hurl_check C4 c04-workflow.hurl || ok=0; } || emit C4 skip "blocked by C3"; }
    wanted C5 && { [[ $ok -eq 1 ]] && { hurl_check C5 c05-convert.hurl || ok=0; } || emit C5 skip "blocked by an earlier check"; }
    wanted C6 && check_c6
    if wanted C7; then
      if [[ $ok -eq 1 && -z "${PIPELINE_MISSING:-}" ]]; then
        HURL_QUIET=1 hurl_check C7 c07-deal.hurl && { settle_deal; if [[ "$(var ann_can_reopen)" == true ]]; then hurl_check C7 c07b-reopen-allowed.hurl || ok=0; else hurl_check C7 c07b-reopen-refused.hurl || ok=0; fi; } || ok=0
      else emit C7 skip "blocked by C5 or C6"; ok=0; fi
    fi
    wanted C8 && { [[ $ok -eq 1 ]] && hurl_check C8 c08-activities.hurl || emit C8 skip "blocked by C7"; }
    if wanted C9; then
      if [[ -n "${NO_TEMPLATE:-}" ]]; then emit C9 fail "no active e-mail template exists (the story sends the e-mail from a template)"; ok_mail=0
      elif [[ $ok -eq 1 ]]; then HURL_QUIET=1 hurl_check C9 c09-email.hurl && check_c9_catcher; else emit C9 skip "blocked by C7"; fi
    fi
    if wanted C10; then
      if [[ -n "${NO_TEMPLATE:-}" ]]; then emit C10 skip "blocked by C9: no template"
      elif [[ $ok -eq 1 ]]; then HURL_QUIET=1 hurl_check C10 c10-consent.hurl && check_c10_catcher; else emit C10 skip "blocked by C7"; fi
    fi
    wanted C11 && check_c11
    wanted C12 && check_c12
    wanted C13 && { [[ $ok -eq 1 ]] && hurl_check C13 c13-audit.hurl || emit C13 skip "blocked by C7"; }
  fi
fi
wanted C14 && check_c14
wanted C15 && check_c15
wanted C16 && check_c16
fails=0; for r in ${ORACLE_RESULTS[@]+"${ORACLE_RESULTS[@]}"}; do [[ "$r" == *=fail ]] && fails=$((fails+1)); done
exit $((fails > 0))
