# Offline Verification Boundary

The sample project is useful only if it can be verified in a fresh checkout with
plain Node.js.

## Allowed

- `node src/check.js`
- `npm test`
- Reading static run artifacts under `.g8ldfish/internal/orchestrator/runs/001/`

## Out Of Scope

- Installing dependencies
- Starting a server
- Opening a browser
- Connecting to a ticket manager
- Writing live runtime process registries into the checked-in example

If a future ticket needs any of those, it is no longer testing this fixture's
current contract.
