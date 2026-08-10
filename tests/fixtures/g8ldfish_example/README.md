# g8ldfish Example Fixture

These fixtures are the durable test-side inputs paired with the checked-in
`.g8ldfish.example/internal/orchestrator/runs/001` example run.

The full static g8ldfish runtime example lives in `.g8ldfish.example/`, because that is
the user-facing layout we want to document and validate. This folder keeps the
source fixture data that tests compare against that example, without duplicating
the whole run tree under `tests/fixtures/`.

The files are static by design. They let tests validate the shape of a completed
g8ldfish run without launching a real coding agent.

Completed example runs intentionally avoid live registry files under
`.g8ldfish/internal/orchestrator/runtime/` and transient worker temp files under
`.g8ldfish/internal/worker/`. Run-scoped adapter artifacts and archived worker
completion reports live under the checked-in run directory instead. Durable
worker memory and research summaries live under `.g8ldfish.example/internal/worker/`.
