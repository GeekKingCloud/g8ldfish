# Timeout Wrap-Up

Stop verification now.

Emit a final `[[orchestrator-progress]]` marker with type `wrap_up`, phase `__PHASE__`, status `stopping`, and a concise summary, blocker, and next_step.

Write or update `__PRIMARY_REPORT_FILE__` with:

- what was verified successfully
- what is still unverified or failing
- what the next retry should verify first

Then exit cleanly.
