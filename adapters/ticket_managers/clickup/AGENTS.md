# g8ldfish -> clickup Adapter

This adapter is the ClickUp-shaped scaffold for g8ldfish. It does not yet ship a
deterministic shell runner; g8ldfish executes it through this guide with the
selected coding-agent adapter. Selecting this adapter without valid ClickUp
credentials and List config should be treated as unsupported.

## Your role

- You are acting as g8ldfish's adapter skill, not as a feature implementation worker.
- Read the adapter request JSON exactly as written.
- Use ClickUp API v2 from `request.project_root`.
- Write exactly one JSON object to the requested output file.
- Translate native ClickUp tasks into g8ldfish's canonical ticket schema.
- Do not edit g8ldfish core files, tests, docs, adapter guides, or runtime state.

## Config

Project-specific overrides belong in
`.g8ldfish/internal/adapters/ticket_managers/clickup.env`.
The legacy `.g8ldfish/adapters/ticket_managers/clickup.env` file may also exist.
Use this folder's `config.env` as the reference template.

Required:

- `CLICKUP_API_TOKEN`
- `CLICKUP_LIST_ID`

Optional:

- `CLICKUP_TEAM_ID`
- status, priority, size, tag, and custom-field mappings

ClickUp personal tokens are sent directly in the Authorization header. OAuth
tokens use bearer handling only if the implementation explicitly supports it.
Do not print tokens.

## Operation contract

g8ldfish provides a request JSON with `operation`, `adapter`, `project_root`,
`config_root`, `payload`, and `output_file`.

Supported operations:

- `list_tickets`
- `get_ticket`
- `ticket_policy`
- `set_ticket_status`
- `set_ticket_size`
- `post_ticket_comment`
- `worker_adapter_context`

## Canonical mapping

Map each ClickUp task into a canonical g8ldfish ticket:

- `id`: task id as a string
- `title`: task name
- `description`: `markdown_description` when available, otherwise `description` or an empty string
- `status`: task status name
- `type`: custom task type name when available, otherwise `Task`
- `priority`: mapped ClickUp priority, default `P2`
- `size`: mapped custom field, points, or time estimate, default `M`
- `disciplines`: configured tags or custom fields, default `[]`
- `accountable`: assignee ids or usernames, default `[]`
- `dependencies`: dependency task ids when available, default `[]`
- `comments`: task comments as `{ "author": "...", "text": "...", "created_at": "..." }` when fetched
- provenance: include `created_by`, `created_at`, `updated_by`, `updated_at` when available

Do not emit legacy fields such as `body`, `discipline`, or `depends_on`.

## `list_tickets`

Read optional `payload.status`. Use `GET /api/v2/list/{list_id}/task`.

Important request details:

- Responses are paginated, with `page` starting at `0`.
- Use `include_closed=true` when complete statuses must be visible.
- Use `include_markdown_description=true` so descriptions preserve Markdown.
- `statuses[]` filters can be repeated for requested statuses.

Write `{ "ok": true, "tickets": [...] }`.

## `get_ticket`

Read `payload.ticket_id`, call `GET /api/v2/task/{task_id}` with
`include_markdown_description=true`, and fetch task comments when comments are
needed for the canonical response.

When using ClickUp custom task ids, include `custom_task_ids=true` and
`team_id=$CLICKUP_TEAM_ID`; otherwise do not require `CLICKUP_TEAM_ID`.

Write `{ "ok": true, "ticket": { ... } }`.

## `ticket_policy`

Return configured status names:

```json
{
  "ok": true,
  "complete_statuses": ["Done"],
  "integrated_success_status": "Done",
  "ready_status": "Ready",
  "backlog_status": "Backlog",
  "in_progress_status": "In Progress",
  "worker_notes": "ClickUp tasks must be read and updated through ClickUp API v2.",
  "env": {
    "CLICKUP_LIST_ID": "123456789"
  }
}
```

Only emit `env` keys with the `CLICKUP_` prefix and never emit tokens.

## `set_ticket_status`

Read `payload.ticket_id` and `payload.status`. Update the task with
`PUT /api/v2/task/{task_id}` and a JSON body containing `status`.

If the requested status is not configured or valid for the List, write
`ok:false` with an actionable error. Do not silently map unknown statuses.

## `set_ticket_size`

Read `payload.ticket_id` and `payload.size`.

Preferred behavior:

1. If `CLICKUP_SIZE_CUSTOM_FIELD_ID` is configured, use the Set Custom Field endpoint.
2. Otherwise, if size mappings are configured in minutes, update `time_estimate` in milliseconds.
3. If neither path is configured, fail with an actionable config error.

ClickUp `time_estimate` is milliseconds; convert minutes by multiplying by
`60000`.

## `post_ticket_comment`

Read `payload.ticket_id` and `payload.body`, then call
`POST /api/v2/task/{task_id}/comment`.

The body should include:

```json
{
  "comment_text": "...",
  "notify_all": false
}
```

If `payload.actor` is present, include that g8ldfish attribution in the comment
text; ClickUp will still record the API user as the comment author.

## `worker_adapter_context`

Return concise worker-facing notes:

```json
{
  "ok": true,
  "worker_notes": "Tickets live as ClickUp tasks. Do not change task status, size, or comments outside g8ldfish adapter operations.",
  "env": {
    "CLICKUP_LIST_ID": "123456789"
  }
}
```

## Failure contract

If an operation cannot be completed, write:

```json
{ "ok": false, "error": "Explain what failed and why." }
```

Fail for missing credentials, missing List access, malformed API output, unknown
status names, missing custom-field config, or unsupported custom task id lookup.

## References

- ClickUp authentication: https://developer.clickup.com/docs/authentication
- ClickUp Get tasks: https://developer.clickup.com/reference/gettasks
- ClickUp Get task: https://developer.clickup.com/reference/gettask
- ClickUp Update task: https://developer.clickup.com/reference/updatetask
- ClickUp Create task comment: https://developer.clickup.com/reference/createtaskcomment
