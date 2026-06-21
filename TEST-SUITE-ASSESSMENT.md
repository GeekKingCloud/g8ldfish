# g8ldfish Test Suite Assessment

Date: 2026-06-20

## Scope

This assessment covers the release-facing test surface in `tests/unit/`, `.github/workflows/test.yml`, `tests/README.md`, package launcher coverage, adapter-operation contracts, and orchestration/recovery tests.

## Current Release Confidence

The suite is release-useful and mostly aimed at product contracts rather than incidental implementation. The strongest areas are command routing, package metadata, package install smoke, adapter-operation schema boundaries, worker prompt contracts, run scheduling, quality review, retry/clean recovery, and runtime cleanup.

The CI workflow is doing important release work that should not be replaced by local unit tests: it shards the unit suite, guards workflow coverage for every Bats file, performs npm/Bun package install smoke on Linux, macOS, and Windows, and runs native OS smoke checks.

## High-Value Coverage To Keep

- `tests/unit/run.bats` should stay broad. It owns the core execution product: queue scheduling, worker results, verification, integration, target-runtime proof handling, quality gates, and summary behavior.
- `tests/unit/clean.bats`, `tests/unit/retry.bats`, `tests/unit/cancel.bats`, and `tests/unit/check.bats` should stay because recovery paths are where release failures become data loss or stuck-work risks.
- `tests/unit/adapter_operations.bats` and adapter-specific suites should stay because g8ldfish intentionally keeps ticket-system knowledge behind adapter contracts.
- `tests/unit/agent_prompts.bats`, `tests/unit/agent_contracts.bats`, and `tests/unit/agent_tasks.bats` should stay because worker prompt and task schema drift is a high-risk failure mode for an orchestrator.
- CI package and OS smoke jobs should stay. They prove installable package behavior and platform wrapper behavior that unit tests should not fully duplicate.

## Brittle Or Low-Value Areas

No current unit file is obviously disposable. Several tests are heavy because they exercise orchestration through shell and git fixtures, but they correspond to real release risk.

The main brittleness is operational on Windows: broad Bats runs can fail before test startup or exceed useful local timeouts. That should be managed by focused local runs and CI shards, not by deleting coverage.

The `run.bats` split in `.github/workflows/test.yml` is the right direction. If this suite needs future cleanup, split more long `run.bats` themes into separate files or tighter CI filters rather than deleting behavioral coverage.

## Added Release-Focused Regression

- `tests/unit/package.bats` now pins the Node package launcher error message when Bash cannot be launched. This matters for package-manager installs, especially Windows users who may not have Git Bash on `PATH`.

## Release Gate Recommendation

For local release signoff, prefer:

```bash
bats.cmd --print-output-on-failure tests/unit/package.bats
bats.cmd --print-output-on-failure tests/unit/adapter_operations.bats
bats.cmd --print-output-on-failure tests/unit/agent_tasks.bats
bats.cmd --print-output-on-failure --filter "quality review|runtime|summary|timeout|retry|startup|integrates" tests/unit/run.bats
git diff --check
```

Treat full-suite confidence as focused local evidence plus GitHub Actions unit shards, package-smoke, and OS-smoke jobs. Do not block release solely on a local Windows broad-suite harness startup failure; block release on reproducible failing assertions, broken package smoke, broken OS smoke, or missing workflow coverage for a Bats file.
