# Goldfish Check Fix

Task kind: goldfish_check_fix

Use the existing Goldfish check report and run artifacts to attempt the safest concrete fix you believe is solvable.

Rules:

- Do not rebuild the check report.
- Make only changes that directly address the diagnosed issue.
- If the best next step is a Goldfish command, run it only if it is safe and non-destructive in this project.
- If the fix requires approval, a target runtime, or a human decision, do not fake it; report the blocker.
- End with what changed, what was not changed, and what command should be run next.
