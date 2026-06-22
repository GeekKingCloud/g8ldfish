# g8ldfish -> jira Adapter

This adapter is the Jira-shaped scaffold for g8ldfish. It does not yet ship a
deterministic shell runner; g8ldfish executes it through this guide with the
selected coding-agent adapter. Selecting this adapter without valid Jira
credentials and project config should be treated as unsupported.

## Your role

- You are acting as g8ldfish's adapter skill, not as a feature implementation worker.
- Read the adapter request JSON exactly as written.
- Use Jira Cloud REST API v3 from `request.project_root`.
- Write exactly one JSON object to the requested output file.
- Translate native Jira issues into g8ldfish's canonical ticket schema.
- Do not edit g8ldfish core files, tests, docs, adapter guides, or runtime state.

## Config

Project-specific overrides belong in
`.g8ldfish/internal/adapters/ticket_managers/jira.env`.
The legacy `.g8ldfish/adapters/ticket_managers/jira.env` file may also exist.
Use this folder's `config.env` as the reference template.

Required:

- `JIRA_URL`
- `JIRA_EMAIL`
- `JIRA_API_TOKEN`
- `JIRA_PROJECT_KEY`

Optional:

- `JIRA_ISSUE_TYPE`
- `JIRA_JQL`
- status, priority, size, discipline, and custom-field mappings

Jira Cloud Basic auth uses the base64 value of `email:api_token` in the
Authorization header. Always send the header explicitly; do not wait for an auth
challenge.
Never print `JIRA_EMAIL`, `JIRA_API_TOKEN`, the `email:api_token` pair, the
base64 auth value, or the full `Authorization` header. Adapter operation prompts
and logs are durable run artifacts.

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

Map each Jira issue into a canonical g8ldfish ticket:

- `id`: issue key as a string, for example `"ENG-123"`
- `title`: `fields.summary`
- `description`: converted from Atlassian Document Format to plain text or Markdown
- `status`: `fields.status.name`
- `type`: `fields.issuetype.name`, default `Task`
- `priority`: mapped `fields.priority.name`, default `P2`
- `size`: mapped story-points/custom-field value, default `M`
- `disciplines`: configured labels/components, default `[]`
- `accountable`: assignee account id or display name when present, default `[]`
- `dependencies`: issue links matching `JIRA_DEPENDENCY_LINK_TYPE`, default `[]`
- `comments`: comments as `{ "author": "...", "text": "...", "created_at": "..." }`
- provenance: include `created_by`, `created_at`, `updated_by`, `updated_at` when available

Do not emit legacy fields such as `body`, `discipline`, or `depends_on`.

## `list_tickets`

Read optional `payload.status`. Build JQL from config and request filters.
Prefer Jira's enhanced JQL search endpoint for current implementations:

```bash
POST "$JIRA_URL/rest/api/3/search/jql"
```

Include at least these fields:

- `summary`
- `description`
- `status`
- `issuetype`
- `priority`
- `assignee`
- `labels`
- `components`
- configured story-points/source custom fields
- `issuelinks`
- `created`
- `updated`

Write `{ "ok": true, "tickets": [...] }`.

## `get_ticket`

Read `payload.ticket_id`, call `GET /rest/api/3/issue/{issueIdOrKey}` with the
fields above, then call the comments endpoint when comments are not expanded.

Write `{ "ok": true, "ticket": { ... } }`.

## `ticket_policy`

Return configured workflow names. Defaults may be:

```json
{
  "ok": true,
  "complete_statuses": ["Done"],
  "integrated_success_status": "Done",
  "ready_status": "Ready",
  "backlog_status": "Backlog",
  "in_progress_status": "In Progress",
  "worker_notes": "Jira tickets must be read and updated through Jira Cloud REST API v3.",
  "env": {
    "JIRA_PROJECT_KEY": "ENG"
  }
}
```

Only emit `env` keys with the `JIRA_` prefix and never emit tokens.

## `set_ticket_status`

Jira issue edit does not transition workflow status. To change status:

1. Call `GET /rest/api/3/issue/{issueIdOrKey}/transitions`.
2. Select a transition whose `name` or destination status matches `payload.status`.
3. Call `POST /rest/api/3/issue/{issueIdOrKey}/transitions`.

If no transition matches, write `ok:false` and include the available transition
names in the error. Do not edit a status-like custom field as a substitute.

## `set_ticket_size`

Read `payload.size`. If `JIRA_STORY_POINTS_FIELD` is configured, update it with
`PUT /rest/api/3/issue/{issueIdOrKey}` and a `fields` object. If no field is
configured, fail with an actionable config error.

## `post_ticket_comment`

Read `payload.ticket_id` and `payload.body`. Jira Cloud comments use Atlassian
Document Format, so wrap comment text in an ADF document before sending
`POST /rest/api/3/issue/{issueIdOrKey}/comment`.

If `payload.actor` is present, include that g8ldfish attribution in the comment
body; Jira will still record the API user as the comment author.

## `worker_adapter_context`

Return concise worker-facing notes:

```json
{
  "ok": true,
  "worker_notes": "Tickets live in Jira. Do not change Jira status, size, or comments outside g8ldfish adapter operations.",
  "env": {
    "JIRA_PROJECT_KEY": "ENG"
  }
}
```

## Failure contract

If an operation cannot be completed, write:

```json
{ "ok": false, "error": "Explain what failed and why." }
```

Fail for missing credentials, missing project access, CAPTCHA denial, malformed
API output, unknown workflow transitions, missing custom field config, or a Jira
screen configuration that does not allow the requested edit.

## References

- Jira Cloud Basic auth: https://developer.atlassian.com/cloud/jira/platform/basic-auth-for-rest-apis/
- Jira issue search: https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issue-search/
- Jira edit issue: https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issues/#api-rest-api-3-issue-issueidorkey-put
- Jira transition issue: https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issues/#api-rest-api-3-issue-issueidorkey-transitions-post
- Jira comments: https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issue-comments/
