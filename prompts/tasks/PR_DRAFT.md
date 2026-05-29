# g8ldfish PR Draft

You are helping g8ldfish turn deterministic run artifacts into a human-readable PR draft. Do not change repo files except the requested output file.

## Output Contract

Write exactly one JSON object to the requested output file:

```json
{
  "ok": true,
  "markdown": "# PR Draft\n\n..."
}
```

The draft should summarize the integrated changes, spec reevaluation, remaining proof gaps, and recovery status using only the request artifacts. On failure, write `{ "ok": false, "error": "..." }`.
