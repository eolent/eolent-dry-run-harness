# C7 (continued) Ann does not hold Crm.Opportunities.Reopen: leaving a closed stage is refused (PRD O3). The deal stays won.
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
HTTP 403
GET {{base}}/api/v1/crm/opportunities/{{opp_id}}/history
Authorization: Bearer {{ann_token}}
HTTP 200
[Asserts]
jsonpath "$.items" count == 2
