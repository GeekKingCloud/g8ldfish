# Timeout Wrap-Up

Stop recovery assessment now.

Emit a final `[[orchestrator-progress]]` marker with type `wrap_up`, phase `__PHASE__`, status `stopping`, and a concise summary, blocker, and next_step.

Write or update `__PRIMARY_REPORT_FILE__` with:

- the strongest evidence for the unmet goal
- whether automatic recovery is safe
- the most concrete repair action or blocker

Then exit cleanly.
