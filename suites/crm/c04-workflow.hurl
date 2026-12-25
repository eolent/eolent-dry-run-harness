# C4 Lead workflow (PRD L2, X1): set-status to working ("contacted") and qualified writes history; a stale If-Match is refused.
POST {{base}}/api/v1/crm/leads/{{lead_id}}/actions/set-status
Authorization: Bearer {{ann_token}}
If-Match: "{{lead_version}}"
Content-Type: application/json
{ "status": "working", "reason": null }
HTTP 200
[Captures]
lead_version2: jsonpath "$.version"
[Asserts]
jsonpath "$.status" == "working"

POST {{base}}/api/v1/crm/leads/{{lead_id}}/actions/set-status
Authorization: Bearer {{ann_token}}
If-Match: "{{lead_version2}}"
Content-Type: application/json
{ "status": "qualified", "reason": null }
HTTP 200
[Captures]
lead_version3: jsonpath "$.version"
[Asserts]
jsonpath "$.status" == "qualified"

# the first version is stale now (X1: 412)
POST {{base}}/api/v1/crm/leads/{{lead_id}}/actions/set-status
Authorization: Bearer {{ann_token}}
If-Match: "{{lead_version}}"
Content-Type: application/json
{ "status": "nurture", "reason": null }
HTTP 412

GET {{base}}/api/v1/crm/leads/{{lead_id}}/history
Authorization: Bearer {{ann_token}}
HTTP 200
[Asserts]
jsonpath "$.items[*].to" contains "working"
jsonpath "$.items[*].to" contains "qualified"
