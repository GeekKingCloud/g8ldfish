# g8ldfish Check Fix

Task kind: g8ldfish_check_fix

Use the existing g8ldfish check report and run artifacts to attempt the safest concrete fix you believe is solvable.

Rules:

- Do not rebuild the check report.
- Make only changes that directly address the diagnosed issue.
- If the best next step is a g8ldfish command, run it only if it is safe and non-destructive in this project.
- If the fix requires approval, a target runtime, or a human decision, do not fake it; report the blocker.
- End with what changed, what was not changed, and what command should be run next.
