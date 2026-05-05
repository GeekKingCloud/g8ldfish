# Goldfish Example Fixture

These fixtures are the durable test-side inputs paired with the checked-in
`.goldfish.example/internal/orchestrator/runs/001` example run.

The full static Goldfish runtime example lives in `.goldfish.example/`, because that is
the user-facing layout we want to document and validate. This folder keeps the
source fixture data that tests compare against that example, without duplicating
the whole run tree under `tests/fixtures/`.

The files are static by design. They let tests validate the shape of a completed
Goldfish run without launching a real coding agent.

Completed example runs intentionally avoid live registry files under
`.goldfish/internal/orchestrator/runtime/` and transient worker temp files under
`.goldfish/internal/worker/`. Run-scoped adapter artifacts and archived worker
completion reports live under the checked-in run directory instead. Durable
worker memory and research summaries live under `.goldfish.example/internal/worker/`.
