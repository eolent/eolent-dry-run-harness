# C8 Activities (PRD A1, A2, A3, A5): a call and a task on the deal; both on its timeline; the task is in Ann's open tasks and set-done takes it off.
POST {{base}}/api/v1/crm/activities
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c8-call
Content-Type: application/json
{ "kind": "call", "subject": "Intro call {{suffix}}", "body": "called Dana", "links": [ { "kind": "opportunity", "recordId": "{{opp_id}}" } ] }
HTTP 201
[Captures]
call_id: jsonpath "$.id"

POST {{base}}/api/v1/crm/activities
Authorization: Bearer {{ann_token}}
Idempotency-Key: {{suffix}}-c8-task
Content-Type: application/json
{ "kind": "task", "subject": "Follow up {{suffix}}", "dueAt": "{{due_at}}", "ownerId": "{{ann_id}}", "links": [ { "kind": "opportunity", "recordId": "{{opp_id}}" } ] }
HTTP 201
[Captures]
task_id: jsonpath "$.id"
task_version: jsonpath "$.version"

GET {{base}}/api/v1/crm/timeline
Authorization: Bearer {{ann_token}}
[QueryStringParams]
filter[record]: opportunity:{{opp_id}}
HTTP 200
[Asserts]
jsonpath "$.items[*].subject" contains "Intro call {{suffix}}"
jsonpath "$.items[*].subject" contains "Follow up {{suffix}}"

GET {{base}}/api/v1/crm/activities
Authorization: Bearer {{ann_token}}
[QueryStringParams]
filter[kind]: task
filter[state]: open
filter[owner]: {{ann_id}}
includeTotal: true
HTTP 200
[Asserts]
jsonpath "$.items[*].id" contains "{{task_id}}"

POST {{base}}/api/v1/crm/activities/{{task_id}}/actions/set-done
Authorization: Bearer {{ann_token}}
If-Match: "{{task_version}}"
Content-Type: application/json
{ "done": true }
HTTP 200
[Asserts]
jsonpath "$.doneAt" isString

GET {{base}}/api/v1/crm/activities
Authorization: Bearer {{ann_token}}
[QueryStringParams]
filter[kind]: task
filter[state]: open
filter[owner]: {{ann_id}}
HTTP 200
[Asserts]
jsonpath "$.items[*].id" not contains "{{task_id}}"
