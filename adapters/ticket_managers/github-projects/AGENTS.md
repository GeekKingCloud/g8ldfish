# g8ldfish -> github-projects Adapter

This adapter is the GitHub Issues and Projects-shaped scaffold for g8ldfish.
It does not yet ship a deterministic shell runner; g8ldfish executes it through
this guide with the selected coding-agent adapter. Selecting this adapter without
valid GitHub credentials and project config should be treated as unsupported.

## Your role

- You are acting as g8ldfish's adapter skill, not as a feature implementation worker.
- Read the adapter request JSON exactly as written.
- Use GitHub's API or `gh` CLI from `request.project_root`.
- Write exactly one JSON object to the requested output file.
- Translate native GitHub issues into g8ldfish's canonical ticket schema.
- Do not edit g8ldfish core files, tests, docs, adapter guides, or runtime state.

## Config

Project-specific overrides belong in
`.g8ldfish/internal/adapters/ticket_managers/github-projects.env`.
The legacy `.g8ldfish/adapters/ticket_managers/github-projects.env` file may
also exist. Use this folder's `config.env` as the reference template.

Required:

- `GITHUB_TOKEN`
- `GITHUB_REPO` as `owner/repo`, or `GITHUB_OWNER` plus `GITHUB_REPO_NAME`

Optional:

- `GITHUB_PROJECT_OWNER`, `GITHUB_PROJECT_NUMBER`, `GITHUB_PROJECT_ID`
- `GITHUB_ADD_TO_PROJECT`
- status label mappings
- priority and size label mappings
- Projects v2 field ids and option ids

Use `GITHUB_TOKEN` as `GH_TOKEN` for `gh`, or send it as a bearer token for
REST/GraphQL API calls. Do not print it.

## Operation contract

g8ldfish provides a request JSON with:

- `operation`
- `adapter`
- `project_root`
- `config_root`
- `payload`
- `output_file`

Supported operations:

- `list_tickets`
- `get_ticket`
- `ticket_policy`
- `set_ticket_status`
- `set_ticket_size`
- `post_ticket_comment`
- `worker_adapter_context`

## Canonical mapping

Map each GitHub issue into a canonical g8ldfish ticket:

- `id`: issue number as a string, for example `"123"`
- `title`: issue title
- `description`: issue body as Markdown, or an empty string
- `status`: status label mapped through config; default to `Ready` for open issues without a known status label
- `type`: `Task` unless a configured label maps to another type
- `priority`: mapped priority label, default `P2`
- `size`: mapped size label, default `M`
- `disciplines`: configured discipline labels, default `[]`
- `accountable`: assignees as login strings, default `[]`
- `dependencies`: issue numbers from GitHub dependencies or body references when known, default `[]`
- `comments`: issue comments as `{ "author": "...", "text": "...", "created_at": "..." }`
- provenance: include `created_by`, `created_at`, `updated_by`, `updated_at` when available

Do not emit legacy fields such as `body`, `discipline`, or `depends_on`.

## `list_tickets`

Read optional `payload.status` and translate it to GitHub filters or labels.
Use open issues by default; include closed issues only when the requested status
or policy requires them.

Recommended direct API shape:

```bash
GH_TOKEN="$GITHUB_TOKEN" gh api "repos/${repo}/issues" \
  --paginate \
  -f state=all \
  -f per_page=100
```

Filter out pull requests by skipping objects that contain `pull_request`.
Fetch comments only when needed for the canonical response or when the operation
is scoped enough to avoid excessive API calls.

Write `{ "ok": true, "tickets": [...] }`.

## `get_ticket`

Read `payload.ticket_id`, fetch the issue, fetch comments, and return the full
canonical ticket object.

```bash
issue_json="$(GH_TOKEN="$GITHUB_TOKEN" gh api "repos/${repo}/issues/${ticket_id}")"
comments_json="$(GH_TOKEN="$GITHUB_TOKEN" gh api "repos/${repo}/issues/${ticket_id}/comments" --paginate)"
```

Write `{ "ok": true, "ticket": { ... } }`.

## `ticket_policy`

Return the configured policy. A typical GitHub label policy is:

```json
{
  "ok": true,
  "complete_statuses": ["Done"],
  "integrated_success_status": "Done",
  "ready_status": "Ready",
  "backlog_status": "Backlog",
  "in_progress_status": "In Progress",
  "worker_notes": "GitHub tickets are issues in the configured repository; update them only through GitHub API or gh.",
  "env": {
    "GITHUB_PROJECTS_REPO": "owner/repo"
  }
}
```

Only emit `env` keys with the `GITHUB_PROJECTS_` prefix. Never emit tokens.

## `set_ticket_status`

Read `payload.ticket_id` and `payload.status`. Replace only status labels that
are configured for this adapter, preserving unrelated labels.

Recommended flow:

1. Fetch current labels for the issue.
2. Remove configured status labels that do not match the target status.
3. Add the configured target status label.
4. If using Projects v2 status fields and configured field ids/option ids, update the project item after the label update.

For issue labels, use REST endpoints against the configured repo, or scope `gh`
explicitly:

```bash
GH_TOKEN="$GITHUB_TOKEN" gh issue edit "$ticket_id" \
  --repo "$repo" \
  --add-label "$target_status_label"
```

For Projects v2 fields, add or locate the project item first, then use GraphQL
`updateProjectV2ItemFieldValue`.

Write `{ "ok": true, "summary": "Set GitHub issue #123 status to Ready." }`.

## `set_ticket_size`

Read `payload.ticket_id` and `payload.size`. Replace only configured size labels,
or update the configured Projects v2 size field when field ids are provided.
Do not change the issue body to hide missing label or field configuration.

Write `{ "ok": true, "summary": "Set GitHub issue #123 size to M." }`.

## `post_ticket_comment`

Read `payload.ticket_id` and `payload.body`, then create an issue comment:

```bash
GH_TOKEN="$GITHUB_TOKEN" gh api "repos/${repo}/issues/${ticket_id}/comments" \
  --method POST \
  --field body="$body"
```

If `payload.actor` is present, include it in the comment text as g8ldfish
attribution; GitHub will still record the token owner as the API actor.

Write `{ "ok": true, "summary": "Commented on GitHub issue #123." }`.

## `worker_adapter_context`

Return concise worker-facing notes:

```json
{
  "ok": true,
  "worker_notes": "Tickets live as GitHub issues. Do not edit issue state outside g8ldfish adapter operations.",
  "env": {
    "GITHUB_PROJECTS_REPO": "owner/repo"
  }
}
```

## Failure contract

If an operation cannot be completed, write:

```json
{ "ok": false, "error": "Explain what failed and why." }
```

Fail for missing credentials, missing repository access, malformed API output,
unsafe ticket ids, unknown configured status/size mappings, or unsupported
manual decisions.

## References

- GitHub REST Issues: https://docs.github.com/en/rest/issues/issues
- GitHub Projects v2 API: https://docs.github.com/en/issues/planning-and-tracking-with-projects/automating-your-project/using-the-api-to-manage-projects
- `gh issue create`: https://cli.github.com/manual/gh_issue_create
- `gh project item-add`: https://cli.github.com/manual/gh_project_item-add
