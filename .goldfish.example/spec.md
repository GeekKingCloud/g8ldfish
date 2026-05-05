# Product Spec

## Goal

Provide a minimal, deterministic sample project that Goldfish can use to demonstrate
worker prompt context, ticket execution, and offline verification artifacts.

## In Scope

- A notes contract exported from `src/notes.js`.
- A smoke check in `src/check.js`.
- Static Goldfish run artifacts showing how a completed two-ticket run is recorded.

## Constraints

- No network access.
- No third-party runtime dependencies.
- Verification must run with plain `node src/check.js`.

## Non-Goals

- Do not turn the sample into an application framework.
- Do not add adapter-specific ticket-system state to the sample project.

## Open Questions

- None for the checked-in example.
