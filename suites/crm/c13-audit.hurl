# C13 Audit (PRD AU1): the conversion and the deal won are audit entries with the person and the resource.
GET {{base}}/api/v1/audit-logs
Authorization: Bearer {{admin_token}}
[QueryStringParams]
filter[resource.id]: {{lead_id}}
limit: 100
HTTP 200
[Asserts]
jsonpath "$.items[*].operation" contains "crmLeadsConvert"
jsonpath "$.items[?(@.operation=='crmLeadsConvert')].actor.id" contains "{{ann_id}}"
jsonpath "$.items[?(@.operation=='crmLeadsConvert')].resource.type" nth 0 isString

GET {{base}}/api/v1/audit-logs
Authorization: Bearer {{admin_token}}
[QueryStringParams]
filter[resource.id]: {{opp_id}}
limit: 100
HTTP 200
[Asserts]
jsonpath "$.items[*].operation" contains "crmOpportunitiesSetStage"
jsonpath "$.items[?(@.operation=='crmOpportunitiesSetStage')].actor.id" contains "{{ann_id}}"
