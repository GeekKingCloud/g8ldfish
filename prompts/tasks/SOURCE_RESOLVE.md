# Source Hint Resolution

Resolve one free-form local source-material hint into concrete filesystem paths for g8ldfish.

This is not a planning task. Do not assess the product idea, rewrite tickets, modify project files, create files, run adapter commands, or inspect unrelated user data. Your only job is to map the hint to existing local files or folders that could be used as source material.

## Inputs

Read the request JSON. It includes:

- `project_root`: the project directory where g8ldfish is running.
- `stage`: `scan` for current-state context or `spec` for future-state/product source material.
- `hint`: the user's free-form text.
- `candidate_paths`: relative paths discovered under the project root.

Inspect the working tree directly when useful. Prefer obvious matches from `candidate_paths`, especially filenames or folders whose words match the hint. Do not resolve natural-language hints to files or folders outside `project_root`; the operator must pass those as explicit paths.

## Output Contract

Write exactly one JSON object to the task output file:

```json
{
  "ok": true,
  "resolved_paths": ["relative/or/absolute/path"],
  "ignored_hints": [],
  "message": "Short explanation of the match."
}
```

Rules:

- `resolved_paths` must contain only existing local files or folders.
- For free-form hint resolution, return only paths under `project_root`. If the intended source is outside the project, leave it unresolved so the operator can pass an explicit path.
- Prefer one strong match over several weak matches.
- Use paths exactly as they exist on disk; relative paths should be relative to `project_root`.
- If the hint is too vague or no matching file/folder exists, return `ok: true`, an empty `resolved_paths` array, the original hint in `ignored_hints`, and a short `message`.
- On failure, return `{"ok": false, "error": "..."}`.
