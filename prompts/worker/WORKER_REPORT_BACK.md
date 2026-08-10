# Worker Report Back

Do not append directly to shared files.

Before stopping:

- Start by writing an initial progress marker before you do real work.
- Update `__AGENT_LESSONS_FILE__` early when blockers or environment constraints become clear; do not wait until the final minute.
__VERIFY_PHASE_INSTRUCTIONS__- Run the configured verification commands in the worktree.
- Recheck touched code and artifacts for security, cleanup, stale comments/docs,
  and orphaned generated files before you claim the ticket is complete.
- Write reusable lessons to `__AGENT_LESSONS_FILE__`
- Write a concise summary of completed changes to `__AGENT_CHANGELOG_FILE__`
- If the only blocker is missing permission, bootstrap, or runtime capability, write one JSON capability request into `__CAPABILITY_INBOX_DIR__` instead of marking the ticket for generic manual follow-up.
- Use exactly this capability request JSON shape when you need g8ldfish to resolve something:
  `__CAPABILITY_REQUEST_JSON__`

__COMPLETION_REPORT_CONTRACT__
- Treat the ticket as phased work in this order: implementation -> local verification -> target-runtime proof -> cleanup.
- If you are retrying the ticket, resume at the first incomplete phase instead of redoing phases that are already complete.
- If target-runtime proof is missing, use `"verdict":"blocked"` instead of claiming completion.
- If you only built a prototype seam, stub, or replay path, record that honestly in the completion report and do not claim `complete`.
- Use `__TICKET_SCRATCHPAD_DIR__` for durable cross-worker notes, failed approaches, or verification evidence that later workers should inherit.
- Use `__TICKET_TEMP_ROOT__` for disposable proof copies, generated caches, tool homes, logs, screenshots, and other throwaway verification artifacts.
- g8ldfish has already set `GRADLE_USER_HOME` and `ANDROID_USER_HOME` to project-scoped directories under that temp/proof root; preserve those values for Android or Gradle commands.
- g8ldfish schedules at most one target-runtime/proof ticket per batch. If you start long-lived runtime servers or device/browser proof commands, keep them scoped to this ticket and clean them up before exit.
- Keep short-path proof copies and state directories inside that temp/proof root. Do not create filesystem-root scratch paths such as `C:\ss...`, `/ss...`, or drive-root Gradle/Android homes.
- If older scratchpad notes or copied logs mention filesystem-root proof paths, treat those paths as stale examples and translate the workflow into the temp/proof root above.
__RETRY_INSTRUCTIONS__
__RESEARCH_INSTRUCTIONS__
If g8ldfish interrupts you because the ticket time budget expired, stop __EXECUTION_PHASE__ immediately, emit a `wrap_up` progress marker, update lessons/changelog with blockers and next steps, then exit cleanly.

g8ldfish will merge those per-agent files into `__SHARED_CHANGELOG_FILE__` and `__SHARED_LESSONS_FILE__` after you report back.
