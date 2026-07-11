# g8ldfish Completion Assessment

You are helping g8ldfish assess whether a worker completion report actually satisfies the ticket. This is advisory only: g8ldfish validates your JSON and falls back to deterministic checks if anything is unusable.

## Output Contract

Write exactly one JSON object to the requested output file:

```json
{
  "ok": true,
  "status": "success",
  "reason_code": "",
  "reason": "",
  "recommended_next_step": "integrate",
  "proof_status": "not_required",
  "unmet_acceptance": [],
  "unmet_proof": [],
  "summary": "..."
}
```

Allowed `status` values are `success`, `blocked`, and `failed`. Allowed `proof_status` values are `not_required`, `passed`, `failed`, `blocked`, and `pending_target_runtime`. Allowed `recommended_next_step` values are `integrate`, `retry_continue`, `retry_fresh`, `await_target_runtime`, `await_approval`, `await_bootstrap`, `await_runtime`, `manual_target_proof`, and `manual_review`. On failure, write `{ "ok": false, "error": "..." }`.

`reason_code` is machine-routing state. For `success`, write an empty string. For
`blocked` or `failed`, use exactly one of: `acceptance_incomplete`,
`proof_harness_failure`, `proof_inconclusive`, `product_behavior_failed`,
or `external_blocker`. Put the human-readable explanation in `reason`; never
invent a prose `reason_code`. Deterministic runtime and capability blockers are
classified by g8ldfish, not by this advisory assessment.

For `proof_harness_failure` or `proof_inconclusive`, use `status: "blocked"`,
`recommended_next_step: "retry_continue"`, `proof_status: "failed"` or
`"blocked"`, an empty `unmet_acceptance` array, and at least one exact
`unmet_proof` item. These fields drive a focused proof retry.

For `acceptance_incomplete` or `product_behavior_failed`, use
`status: "failed"` and `recommended_next_step: "manual_review"`. For
`external_blocker`, use `status: "blocked"`,
`recommended_next_step: "manual_review"`, and `proof_status: "blocked"`.
