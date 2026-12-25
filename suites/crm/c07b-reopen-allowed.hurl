# C7 (continued) Ann holds Crm.Opportunities.Reopen (the role list says so): reopening works, clears closedAt, and closing again restores Won.
# the deal's version is read again first: other modules may change a won deal after the stage change (an invoice added to its documents, for example)
GET {{base}}/api/v1/crm/opportunities/{{opp_id}}
Authorization: Bearer {{ann_token}}
HTTP 200
[Captures]
opp_version2: jsonpath "$.version"

POST {{base}}/api/v1/crm/opportunities/{{opp_id}}/actions/set-stage
Authorization: Bearer {{ann_token}}
If-Match: "{{opp_version2}}"
Content-Type: application/json
{ "stageId": "{{stage_proposal_id}}", "lostReason": null }
HTTP 200
[Captures]
opp_version3: jsonpath "$.version"
[Asserts]
jsonpath "$.closedAt" == null
POST {{base}}/api/v1/crm/opportunities/{{opp_id}}/actions/set-stage
Authorization: Bearer {{ann_token}}
If-Match: "{{opp_version3}}"
Content-Type: application/json
{ "stageId": "{{stage_won_id}}", "lostReason": null }
HTTP 200
[Captures]
opp_version2: jsonpath "$.version"
[Asserts]
jsonpath "$.closedAt" isString
