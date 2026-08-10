# Timeout Wrap-Up

Stop synthesis now.

Emit a final `[[orchestrator-progress]]` marker with type `wrap_up`, phase `__PHASE__`, status `stopping`, and a concise summary, blocker, and next_step.

If possible, update the synthesis brief at `__PRIMARY_REPORT_FILE__` with any already-settled decisions. Otherwise summarize the blocker and next step in the progress marker stream, then exit cleanly.
