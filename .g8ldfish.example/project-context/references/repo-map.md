# Sample Project Repo Map

## Source Files

- `package.json` defines the fixture package and maps `npm test` to
  `node src/check.js`.
- `src/notes.js` owns the seeded notes contract and exports `listNotes()`.
- `src/check.js` is the smoke check that proves the contract still works.

## g8ldfish Artifacts

- `.g8ldfish/project-context/analysis.md` describes current-state execution
  context.
- `.g8ldfish/spec/spec.md` describes target-state product expectations.
- `.g8ldfish/internal/orchestrator/runs/001/` contains a completed two-ticket run
  with prompts, logs, results, completion reports, and reevaluation artifacts.

## Worker Guidance

Treat this as a deliberately tiny existing prototype. Prefer small source edits
and deterministic proof over introducing frameworks, services, or generated
scaffolding.
