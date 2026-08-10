# Pocket Notes Workflow

The fixture represents a tiny notes list that is intentionally smaller than a
real application.

## Expected User-Facing Behavior

- A caller can ask for the current notes through `listNotes()`.
- The returned notes include stable identifiers, titles, and simple statuses.
- The caller cannot mutate the internal seeded list by changing the returned
  array.
- A smoke check proves the seeded notes contract and prints `sample-project-ok`.

## Why It Stays Small

The goal is to show g8ldfish execution artifacts, not to build a notes product.
The workflow should remain readable enough that a maintainer can inspect the
entire fixture in a few minutes.
