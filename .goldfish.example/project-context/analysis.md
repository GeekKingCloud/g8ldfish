# Project Context

This sample project is a tiny Node.js package used to demonstrate a completed
Goldfish run. It exposes a notes contract and an offline smoke check.

## Architecture & Key Files

- `src/notes.js` exports the sample notes list.
- `src/check.js` imports the notes contract and prints `sample-project-ok` when
  the contract is valid.
- `package.json` defines the project metadata and smoke-check script surface.

## Conventions

- Keep the fixture dependency-free.
- Use CommonJS modules so the sample works on a plain Node.js install.
- Keep verification deterministic and offline.

## Verification

Run `node src/check.js` from the sample project root. The command should print
`sample-project-ok`.
