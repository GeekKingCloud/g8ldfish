# Timeout Wrap-Up

Stop reevaluation now.

Emit a final `[[orchestrator-progress]]` marker with type `wrap_up`, phase `__PHASE__`, status `stopping`, and a concise summary, blocker, and next_step.

Write or update `__PRIMARY_REPORT_FILE__` with:

- whether the integrated branch meets the shared spec
- the strongest evidence you gathered
- the clearest remaining gap, if any

Then exit cleanly.
