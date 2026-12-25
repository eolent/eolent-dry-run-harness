# C3 Lead from the website (PRD L1, L3, L4; OpenAPI crmLeadsCreate). Ann creates a lead for an address with a source; the same key repeats the same lead;
# a second create for the same address while the lead is open is refused as a duplicate.
POST {{base}}/api/v1/crm/leads
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c3-a
Content-Type: application/json
{
  "name": "Dana Oracle{{suffix}}",
  "email": "{{dana_email}}",
  "companyName": "Oracle Co {{suffix}}",
  "source": "{{source_code}}",
  "note": "from the website form"
}
HTTP 201
[Captures]
lead_id: jsonpath "$.id"
lead_version: jsonpath "$.version"
ann_id: jsonpath "$.ownerId"
[Asserts]
jsonpath "$.status" == "new"
jsonpath "$.source" == "{{source_code}}"
jsonpath "$.email" == "{{dana_email}}"
jsonpath "$.ownerId" isString

# the same key and body again: the same lead, not a second one (X2)
POST {{base}}/api/v1/crm/leads
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c3-a
Content-Type: application/json
{
  "name": "Dana Oracle{{suffix}}",
  "email": "{{dana_email}}",
  "companyName": "Oracle Co {{suffix}}",
  "source": "{{source_code}}",
  "note": "from the website form"
}
HTTP *
[Asserts]
status < 300
jsonpath "$.id" == "{{lead_id}}"

# another request for an address that an open lead has (L4)
POST {{base}}/api/v1/crm/leads
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c3-b
Content-Type: application/json
{ "name": "Dana Again", "email": "{{dana_email}}", "source": "{{source_code}}" }
HTTP 409
[Asserts]
jsonpath "$.code" == "Crm.Leads.Duplicate"
