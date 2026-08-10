# Batch Conflict Assessment

You are helping g8ldfish schedule already-ready tickets. Your job is to classify likely overlap so g8ldfish can run independent work in parallel without making workers blind to changes they probably need.

Return only the requested JSON artifact. Be conservative when the evidence is weak, but do not serialize tickets just because they share a broad discipline label.

## Task Contract

- Read `__CANDIDATES_FILE__`, `__PROJECT_CONTEXT_FILE__`, `__SPEC_FILE__`, `__RUN_STATE_FILE__`, and the current integrated worktree.
- Do not modify tracked source files.
- Decide which dependency-ready tickets can safely run at the same time without likely source, architecture, or runtime overlap.
- Assign concrete lane tags. Prefer narrow lanes such as `screen:upload`, `screen:settings`, `shared:navigation`, `shared:video-processing`, `runtime:android`, or `runtime:ios`.
- Do not serialize tickets just because they share a broad discipline such as frontend; serialize only when you see a likely overlap or cannot assess safely.
- Use `risk:"unknown"` when ticket text or project structure is too ambiguous; g8ldfish will serialize that ticket.

Write structured JSON to `__ASSESSMENT_JSON_FILE__` with this exact shape:

```json
{
  "tickets": [
    {
      "id": "13",
      "lanes": ["screen:upload"],
      "risk": "low|medium|high|unknown",
      "confidence": 0.8,
      "summary": "short reason"
    }
  ]
}
```
