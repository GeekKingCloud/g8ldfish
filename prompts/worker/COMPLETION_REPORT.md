# Completion Report Contract

Write a structured completion report to `__COMPLETION_REPORT_FILE__` with this exact JSON shape:

```json
{
  "verdict": "complete|blocked|incomplete",
  "acceptance": [
    {"criterion": "...", "status": "passed|failed|not_run", "evidence": "..."}
  ],
  "proof": [
    {"requirement": "...", "status": "passed|failed|not_run", "evidence": "..."}
  ],
  "remaining_gaps": ["..."],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete|incomplete",
    "local_verification": "passed|failed|not_run",
    "proof": "passed|blocked|failed|not_run",
    "cleanup": "complete|incomplete|not_run"
  },
  "block_classification": "host_mismatch|proof_harness_failure|proof_inconclusive|product_behavior_failed|external_blocker|permission_required|bootstrap_required|runtime_required|unknown"
}
```

Account explicitly for the ticket's Acceptance Criteria and any `## Verification Contract` in that JSON report.
