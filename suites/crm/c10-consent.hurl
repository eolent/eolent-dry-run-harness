# C10 Consent (PRD C2, C4): the address withdraws and is suppressed; a second one-to-one e-mail written by Ann to the person is NOT blocked (C4: a composer message to one recipient does not need consent and is not blocked by suppression; the composer only warns). The catcher then holds two messages (oracle.sh).
POST {{base}}/api/v1/crm/consent/actions/withdraw
Authorization: Bearer {{admin_token}}
Content-Type: application/json
{ "address": "{{dana_email}}", "purpose": null }
HTTP 200

POST {{base}}/api/v1/crm/suppressions
Authorization: Bearer {{admin_token}}
Idempotency-Key: {{suffix}}-c10
Content-Type: application/json
{ "address": "{{dana_email}}", "reason": "unsubscribed" }
HTTP *
[Asserts]
status < 300

GET {{base}}/api/v1/crm/suppressions
Authorization: Bearer {{admin_token}}
[QueryStringParams]
filter[address]: {{dana_email}}
HTTP 200
[Asserts]
jsonpath "$.items" count >= 1

POST {{base}}/api/v1/crm/emails
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c10-second
Content-Type: application/json
{ "recipients": [ { "kind": "person", "id": "{{person_id}}" } ], "templateId": "{{template_id}}", "opportunityId": "{{opp_id}}" }
HTTP *
[Asserts]
status == 201
