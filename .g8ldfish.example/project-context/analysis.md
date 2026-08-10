# Project Context

## Original Ask

Demonstrate a completed g8ldfish run against a tiny notes project without
requiring network access, external services, or a real ticket manager.

## Scan Findings

### Repo Classification

- **Classification**: existing prototype
- **Evidence**: the sample has a package manifest, a source module, a smoke
  check, and completed g8ldfish run artifacts.
- **Planning Implication**: workers should extend the existing CommonJS notes
  contract and preserve the offline verification path instead of introducing a
  framework or dependency installation step.

### Architecture And Key Files

- `package.json` exposes the only verification command: `npm test`, which runs
  `node src/check.js`.
- `src/notes.js` owns the notes data contract and exports `listNotes()`.
- `src/check.js` is the deterministic smoke check. It imports `listNotes()` and
  fails fast if the seeded notes contract is broken.
- `.g8ldfish/internal/orchestrator/runs/001/` is a static completed-run example.
  It is evidence for the orchestration layout, not live runtime state.

### Repo Conventions

- Keep the fixture dependency-free and CommonJS-based.
- Keep sample data small, explicit, and easy to inspect.
- Do not add adapter-owned ticket-system files to the example project.
- Keep generated runtime proof under the run directory rather than the project
  root.

### Verification Commands

- `npm test`
- `node src/check.js`

### Missing Foundations

- There is no persistent storage layer, UI, API, auth, deployment config, or CI
  workflow in this sample. That is intentional for the fixture.

### Execution Constraints

- The example must run offline.
- Node.js must be the only runtime requirement.
- Workers should not add package dependencies unless the product spec changes.

## Current State Notes

The checked-in run shows two completed tickets: one added the notes contract and
one added the smoke check. Future workers can use this bundle to understand the
shape of g8ldfish state without launching a real run.

## Constraints

- Treat `.g8ldfish/internal/orchestrator/runs/001/` as immutable example
  evidence unless deliberately refreshing the fixture.
- Keep compatibility context in `project_context.md` synchronized with this
  `project-context/analysis.md` file.

## Planning Notes

Use the project-context references for the repo map and verification boundary.
Use the product spec for desired behavior; do not encode future-state product
goals in scan output.
