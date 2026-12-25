# C7 The deal (PRD O2, O3): 120 000 CZK, owner Ann, a close date, linked to the converted contacts; set-stage to Won closes it; history has every move.
POST {{base}}/api/v1/crm/opportunities
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c7
Content-Type: application/json
{
  "name": "Oracle deal {{suffix}}",
  "personId": "{{person_id}}",
  "companyId": "{{company_id}}",
  "pipelineId": "{{pipeline_id}}",
  "stageId": "{{stage_proposal_id}}",
  "value": 120000,
  "currency": "CZK",
  "expectedClose": "{{close_date}}",
  "ownerId": "{{ann_id}}",
  "source": "{{source_code}}"
}
HTTP 201
[Captures]
opp_id: jsonpath "$.id"
opp_version: jsonpath "$.version"
[Asserts]
jsonpath "$.value" == 120000
jsonpath "$.currency" == "CZK"
jsonpath "$.ownerId" == "{{ann_id}}"
jsonpath "$.personId" == "{{person_id}}"
jsonpath "$.companyId" == "{{company_id}}"
jsonpath "$.closedAt" == null

POST {{base}}/api/v1/crm/opportunities/{{opp_id}}/actions/set-stage
Authorization: Bearer {{ann_token}}
If-Match: "{{opp_version}}"
Content-Type: application/json
{ "stageId": "{{stage_won_id}}", "lostReason": null }
HTTP 200
[Captures]
opp_version2: jsonpath "$.version"
[Asserts]
jsonpath "$.stageId" == "{{stage_won_id}}"
jsonpath "$.closedAt" isString

GET {{base}}/api/v1/crm/opportunities/{{opp_id}}/history
Authorization: Bearer {{ann_token}}
HTTP 200
[Asserts]
jsonpath "$.items" count >= 2
jsonpath "$.items[*].toStageId" contains "{{stage_proposal_id}}"
jsonpath "$.items[*].toStageId" contains "{{stage_won_id}}"
