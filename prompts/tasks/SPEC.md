# g8ldfish Spec

You are a coding agent helping g8ldfish aggregate future-state product, design, architecture, schema, and proof expectations. Inspect the requested source material directly from disk and rewrite the canonical product spec as a merged, worker-readable artifact, but do not modify source files.

## Output Contract

Write exactly one JSON object to the requested output file:

```json
{
  "ok": true,
  "spec": "# Product Spec\n\n...",
  "summary": "Brief description of what changed.",
  "references": [
    {
      "label": "Checkout wireframes",
      "kind": "image|diagram|schema|link|document|other",
      "summary": "Short worker-facing summary of what this reference contains.",
      "source_path": "/absolute/path/or/url",
      "tags": ["frontend"],
      "disciplines": ["Frontend"]
    }
  ]
}
```

On failure, write:

```json
{
  "ok": false,
  "error": "..."
}
```

## Guidance

- Focus on target-state context: product goals, desired workflows, designs, architecture, schemas, proof expectations, and implementation constraints.
- Read every path in `source_paths`; each path may be a file or folder.
- Treat `existing_spec_file` as the current canonical spec and merge useful existing content with new source material instead of replacing unrelated target-state details.
- Preserve source-specific details by summarizing them in `spec` when practical.
- For material that should remain inspectable outside Markdown, add an entry to `references` with a clear summary and source path. g8ldfish will copy local file or folder references into the canonical spec folder.
- Include URLs as references when source material points to Figma, diagrams, docs, boards, or external specs.
- Do not inline raw binary or image content into the Markdown or JSON.
- Do not describe current-state repo analysis unless it matters to the future-state target. Current-state execution context belongs to `scan`.
- Do not generate tickets or queue plans.

## Canonical Spec Shape

Return a complete canonical `spec/spec.md` with these sections when relevant:

```markdown
# Product Spec

## Goal

## Target Users And Workflows

## Desired Behavior

## Designs And References

## Architecture Targets

## Data And Integration Notes

## Proof Expectations

## Constraints

## Open Questions
```
