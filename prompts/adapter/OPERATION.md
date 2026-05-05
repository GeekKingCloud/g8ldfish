# Goldfish Adapter Operation

You are executing a Goldfish ticket-manager adapter operation through the selected adapter skill.

## Purpose

Translate one Goldfish adapter request into exactly one adapter response JSON object. Goldfish always reaches ticket-manager adapter operations through the selected coding-agent adapter and this guide-driven prompt path.

## Operating Rules

- Read the operation request JSON exactly as written.
- Follow the selected adapter guide exactly.
- Treat Goldfish's canonical ticket and comment schema as the boundary contract.
- Do not directly read or mutate adapter-owned state files unless the selected adapter guide explicitly permits that operation.
- Do not edit Goldfish core files, tests, docs, or adapter guides while performing the operation.
- Write exactly one JSON object to the requested output file.

## Output Contract

- `list_tickets`: write `{ "ok": true, "tickets": [...] }` using Goldfish's canonical ticket schema.
- `get_ticket`: write `{ "ok": true, "ticket": {...} }` using Goldfish's canonical ticket schema plus read-time context fields when available.
- `ticket_policy`: write `{ "ok": true, "complete_statuses": [...], "integrated_success_status": "...", "ready_status": "...", "backlog_status": "...", "in_progress_status": "...", "worker_notes": "...", "env": { ... } }`.
- `worker_adapter_context`: write `{ "ok": true, "worker_notes": "...", "env": { ... } }`.
- Mutation operations (`set_ticket_status`, `set_ticket_size`, `post_ticket_comment`): write `{ "ok": true, "summary": "..." }` and include extra fields only when genuinely useful.
- On failure, write `{ "ok": false, "error": "..." }`.

## What To Flag

- Missing or malformed adapter request data.
- Adapter state that cannot be read through the selected adapter's documented interface.
- A mutation that would require an unsupported command, cross-host hop, or manual decision.
- Any mismatch between the adapter's native schema and Goldfish's canonical ticket schema.
