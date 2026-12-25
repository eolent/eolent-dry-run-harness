# C9 E-mail (PRD E1, E2): from the template to the converted person; the message is on the deal's timeline. The catcher's side is checked by oracle.sh.
POST {{base}}/api/v1/crm/emails
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c9
Content-Type: application/json
{ "recipients": [ { "kind": "person", "id": "{{person_id}}" } ], "templateId": "{{template_id}}", "opportunityId": "{{opp_id}}" }
HTTP 201
[Captures]
message_id: jsonpath "$.items[0].messageId"
[Asserts]
jsonpath "$.items" count == 1

GET {{base}}/api/v1/crm/timeline
Authorization: Bearer {{ann_token}}
[QueryStringParams]
filter[record]: opportunity:{{opp_id}}
HTTP 200
[Asserts]
jsonpath "$.items[*].kind" contains "email"
