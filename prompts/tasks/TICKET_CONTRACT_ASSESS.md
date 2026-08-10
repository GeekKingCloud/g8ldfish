# g8ldfish Ticket Contract Assessment

You are helping g8ldfish infer execution and verification hints for one canonical ticket. This is advisory only: g8ldfish validates your JSON and falls back to deterministic parsing if anything is unusable.

## Output Contract

Write exactly one JSON object to the requested output file:

```json
{
  "ok": true,
  "verification_contract": {
    "required": false,
    "completion_mode": "local_only",
    "target_runtime": "",
    "required_proof": [],
    "disallowed_substitutions": []
  },
  "execution_policy": {
    "ticket_model": "standard",
    "continue_policy": "normal",
    "proof_auto_repair_attempts": 0
  },
  "dependency_gates": [],
  "allows_empty_commit": false,
  "summary": "..."
}
```

Allowed `completion_mode` values are `local_only` and `target_runtime_required`. When `completion_mode` is `target_runtime_required`, `target_runtime` must name the required runtime. Keep arrays as strings only. On failure, write `{ "ok": false, "error": "..." }`.
