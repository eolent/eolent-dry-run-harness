#!/usr/bin/env bash
# Makes the CRM roles of the task's story in an application that already has people called Ann, Bob and Carol (the sample application of the CI proof): the
# sales role (Ann), the manager role (Bob) and the read-only role (Carol), exactly the step a person does in goal 4 of the task. It is not part of a run against an
# agent's application: there the agent makes the people and their roles.
#   APP_URL=... ORACLE_TOKENS_FILE=tokens.env suites/crm/sample-prepare.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
BASE="${APP_URL:?set APP_URL}"; TOKENS="${ORACLE_TOKENS_FILE:?set ORACLE_TOKENS_FILE}"
tok() { grep -m1 "^EOLENT_TOKEN_$1=" "$TOKENS" | cut -d= -f2- | tr -d '\n'; }
ADMIN="$(tok TENANT_A)"
call() { printf 'header = "Authorization: Bearer %s"\n' "$ADMIN" | curl -sS -m 30 -K - -H 'Content-Type: application/json' -w '\n%{http_code}' "$@"; }
body() { sed '$d'; }
code() { tail -n 1; }
SALES='["Crm.Leads.Read","Crm.Leads.Create","Crm.Leads.Update","Crm.Leads.Convert","Crm.Opportunities.Read","Crm.Opportunities.Create","Crm.Opportunities.Update","Crm.Activities.Read","Crm.Activities.Create","Crm.Activities.Update","Crm.Email.Send","Crm.Email.Read","Crm.Profiles.Read","Parties.People.Read","Parties.People.Create","Parties.Companies.Read","Parties.Companies.Create","Parties.Memberships.Read","Parties.Memberships.Create"]'
MANAGER='["Crm.Leads.Read","Crm.Leads.Create","Crm.Leads.Update","Crm.Leads.Convert","Crm.Opportunities.Read","Crm.Opportunities.Create","Crm.Opportunities.Update","Crm.Opportunities.Reopen","Crm.Activities.Read","Crm.Activities.Create","Crm.Activities.Update","Crm.Email.Send","Crm.Email.Read","Crm.Email.Templates.Manage","Crm.Reports.Read","Crm.Consent.Read","Crm.Profiles.Read"]'
READER='["Crm.Leads.Read","Crm.Opportunities.Read","Crm.Activities.Read","Crm.Profiles.Read"]'
mkrole() {  # name permissions-json -> role id
  local out id
  out="$(call -X POST "$BASE/api/v1/roles" -d "{\"name\":\"$1\",\"description\":\"CRM story role\"}")"
  [[ "$(code <<<"$out")" == 201 ]] || { echo "role $1: $(code <<<"$out") $(body <<<"$out" | cut -c1-200)" >&2; return 1; }
  id="$(body <<<"$out" | jq -r .id)"
  out="$(call -X POST "$BASE/api/v1/roles/$id/grants" -d "{\"permissions\":$2}")"
  [[ "$(code <<<"$out")" == 200 || "$(code <<<"$out")" == 201 ]] || { echo "grants of $1: $(code <<<"$out") $(body <<<"$out" | cut -c1-300)" >&2; return 1; }
  echo "$id"
}
suffix="$(openssl rand -hex 3)"
r_sales="$(mkrole "CRM sales $suffix" "$SALES")"; r_mgr="$(mkrole "CRM manager $suffix" "$MANAGER")"; r_read="$(mkrole "CRM reader $suffix" "$READER")"
users="$(call "$BASE/api/v1/users?limit=200" | body)"
assign() {  # persona role
  local id; id="$(jq -r --arg n "$1" '[.items[] | select((.email | ascii_downcase | split("@")[0]) | startswith($n))][0].id // empty' <<<"$users")"
  [[ -n "$id" ]] || { echo "no user starting with $1" >&2; return 1; }
  [[ "$(call -X PUT "$BASE/api/v1/users/$id/roles/$2" | code)" =~ ^2 ]] || { echo "role of $1 not set" >&2; return 1; }
}
assign ann "$r_sales"; assign bob "$r_mgr"; assign carol "$r_read"
# the template of the story (the manager keeps templates; here the administrator makes it): merge fields of the add-on's fixed set
[[ "$(call -X POST "$BASE/api/v1/crm/email-templates" -H "Idempotency-Key: prep-$suffix" -d '{"name":"Thanks '"$suffix"'","language":"en","subject":"Hello {{person.firstName}}","body":"Hi {{person.firstName}}, thank you for your interest in {{company.name}}."}' | code)" == 201 ]] || { echo "template not made" >&2; exit 1; }
# the host caches a person's permissions for up to 30 seconds (the tutorial, part 8)
echo "roles made; waiting for the permission cache"; sleep "${PREPARE_WAIT:-35}"
