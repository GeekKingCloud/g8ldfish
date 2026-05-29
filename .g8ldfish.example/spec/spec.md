# Product Spec

## Goal

Ship a tiny "Pocket Notes" fixture that demonstrates how g8ldfish workers turn
ready tickets into source changes, verification evidence, run state, changelog
entries, and reusable lessons.

The product outcome is intentionally small: a dependency-free Node.js notes
contract with an offline smoke check and static completed-run artifacts that are
realistic enough for users to inspect.

## Target Users And Workflows

- A new g8ldfish user can inspect the fixture to understand where project
  context, spec, run state, ticket prompts, logs, results, and completion reports
  live.
- A maintainer can run `node src/check.js` or `npm test` without installing
  dependencies or configuring adapters.
- A coding agent can read the project context and spec and understand the
  current-state versus target-state boundary.

## Desired Behavior

- `listNotes()` returns a copy of the seeded notes instead of exposing mutable
  internal state.
- Seeded notes have stable `id`, `title`, and `status` fields.
- The smoke check fails loudly if the notes contract is missing or underspecified.
- Successful verification prints `sample-project-ok`.
- The checked-in run artifacts show two completed tickets and a completed
  reevaluation without implying that static example files are live runtime
  registries.

## Designs And References

- The notes workflow reference describes the intended fixture behavior in plain
  language.
- The verification reference documents why this sample stays dependency-free and
  offline.

## In Scope

- A notes contract exported from `src/notes.js`.
- A smoke check in `src/check.js`.
- Static g8ldfish run artifacts showing how a completed two-ticket run is recorded.
- Worker lessons and research summary content that read like real carry-forward
  context, not empty placeholders.

## Architecture Targets

- Keep the source surface to `package.json`, `src/notes.js`, and `src/check.js`.
- Keep modules CommonJS so the sample works in plain Node.js installations.
- Keep runtime artifacts under `.g8ldfish/internal/orchestrator/runs/001/`.

## Data And Integration Notes

- No database, API, adapter, or network integration is part of this fixture.
- The sample ticket data is static and mirrors the checked-in completed run.
- Status values in the notes list are sample product data, not g8ldfish ticket
  statuses.

## Proof Expectations

- `node src/check.js` exits 0 and prints `sample-project-ok`.
- `npm test` delegates to the same smoke check.
- No dependency installation is required.

## Constraints

- No network access.
- No third-party runtime dependencies.
- Verification must run with plain `node src/check.js`.
- Do not add product behavior that requires a browser, server, database, or
  external service.

## Non-Goals

- Do not turn the sample into an application framework.
- Do not add adapter-specific ticket-system state to the sample project.
- Do not use this fixture to demonstrate planning or ticket generation; g8ldfish
  executes already-defined tickets.

## Open Questions

- None for the checked-in example.
