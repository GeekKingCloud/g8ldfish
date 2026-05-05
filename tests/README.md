# Goldfish Tests

The test suite uses temporary git repos, canonical ticket-schema fixtures, and stub coding-agent commands. It does not require real coding-agent or external service access.

## Layout

- `tests/unit/` covers Goldfish core commands, orchestration, retry, review, cancellation, config, prompt assembly, and shared runtime behavior.
- `tests/unit/adapters/ticket_managers/<adapter>/` contains ticket-manager adapter contract tests and adapter-specific fixtures.
- `tests/unit/adapters/coding_agents/<adapter>/` contains coding-agent adapter launcher tests and adapter-specific fixtures.
- Shared adapter fixtures, such as the common coding-agent prompt fixture, may live one level above concrete adapter folders when every adapter test uses the same file.
- `tests/fixtures/` contains durable example data, including the sample project and `.goldfish.example` run fixtures.

## Common Commands

On Unix-like shells:

```bash
bats tests/unit
bats tests/unit/adapters/ticket_managers/<adapter>
bats tests/unit/adapters/coding_agents/<adapter>
```

On macOS, install modern Bash before running the suite:

```bash
brew install bash bats-core jq git
```

On Windows, prefer `bats.cmd` from the repo root so the harness uses the local Git Bash/MSYS install:

```bat
bats.cmd --print-output-on-failure tests/unit
```

## Focused Suites

For config/template changes:

```bash
bats tests/unit/config.bats tests/unit/init.bats tests/unit/update.bats
```

For prompt changes, start narrow:

```bash
bats tests/unit/prompts.bats
bats tests/unit/agent_prompts.bats
bats tests/unit/adapter_operations.bats
```

If `adapter_operations.bats` is slow or times out, isolate the exact prompt or adapter-operation case with `--filter`.

For example layout changes:

```bash
bats tests/unit/example_layout.bats
```

For adapter boundary changes:

```bash
bats tests/unit/adapter_boundaries.bats
bats tests/unit/adapters/ticket_managers/<adapter>
bats tests/unit/adapters/coding_agents/<adapter>
```

## Fixture Rules

- Keep adapter-specific tests and fixtures under their adapter kind and adapter name.
- Keep core tests adapter-neutral unless the behavior being tested is explicitly adapter-owned.
- Keep `.goldfish.example` and `tests/fixtures/goldfish_example` aligned when changing the checked-in example run.
- CLI help and human-output expectations should stay aligned with shipped command scripts rather than temporary debug formatting.
- Progress-log tests should verify that orchestration remains visible for humans while `--quiet` suppresses logs and `--json` keeps machine-readable stdout parseable.

## Windows Notes

If Git Bash, `bats.cmd`, or a shell-backed launcher fails before a test starts with `Win32 error 5`, `CreateFileMapping`, or `couldn't create signal pipe`, treat that as a harness or process-isolation issue first. Confirm with the smallest raw Git Bash smoke check before changing product code.
