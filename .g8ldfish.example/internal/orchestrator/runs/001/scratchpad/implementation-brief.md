# Implementation Brief

## Settled Decisions

- Keep the sample project small and inspectable.
- Use a deterministic Node smoke command for verification.

## Queue Rationale

- Ticket 1 creates the contract.
- Ticket 2 proves the contract with a command.

## Explicit Non-Goals

- Do not introduce package installation or network access.

## Verification Expectations

- `node src/check.js` prints `sample-project-ok`.

