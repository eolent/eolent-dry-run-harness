# C5 Conversion (PRD L5, X3): convert makes a Parties person and company; the lead is final and refuses a change.
POST {{base}}/api/v1/crm/leads/{{lead_id}}/actions/convert
Authorization: Bearer {{ann_token}}
If-Match: "{{lead_version3}}"
Idempotency-Key: {{suffix}}-c5
Content-Type: application/json
{
  "person": { "firstName": "Dana", "lastName": "Oracle{{suffix}}" },
  "company": { "name": "Oracle Co {{suffix}}" },
  "membership": true
}
HTTP 200
[Captures]
person_id: jsonpath "$.convertedPersonId"
company_id: jsonpath "$.convertedCompanyId"
lead_version4: jsonpath "$.version"
[Asserts]
jsonpath "$.status" == "converted"
jsonpath "$.convertedPersonId" isString
jsonpath "$.convertedCompanyId" isString

# a converted lead is final (Crm.Leads.Final)
POST {{base}}/api/v1/crm/leads/{{lead_id}}/actions/set-status
Authorization: Bearer {{ann_token}}
If-Match: "{{lead_version4}}"
Content-Type: application/json
{ "status": "working", "reason": null }
HTTP 409
[Asserts]
jsonpath "$.code" == "Crm.Leads.Final"

# Parties holds both
GET {{base}}/api/v1/people/{{person_id}}
Authorization: Bearer {{admin_token}}
HTTP 200
GET {{base}}/api/v1/companies/{{company_id}}
Authorization: Bearer {{admin_token}}
HTTP 200
