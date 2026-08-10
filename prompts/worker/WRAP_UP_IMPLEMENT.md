# Timeout Wrap-Up

Stop implementation now. Do not make further tracked code changes unless they are required to leave the worktree in a coherent, already-completed state.

Emit a final `[[orchestrator-progress]]` marker with type `wrap_up`, phase `__PHASE__`, status `stopping`, and a concise summary, blocker, and next_step.

Write or update:

- reusable lessons in `__PRIMARY_REPORT_FILE__`
- concise completed-change summary in `__SECONDARY_REPORT_FILE__`

Summarize:

- what already works
- what blocked completion
- what the next retry should do first

Then exit cleanly.
