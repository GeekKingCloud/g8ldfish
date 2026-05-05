## Repository Instructions

Before changing files, running verification, or making workflow decisions:

- Discover and read every project-owned `AGENTS.md` file for the project you are working in.
- Start from `$ORCHESTRATOR_WORKTREE` and `$ORCHESTRATOR_PROJECT_ROOT` when those environment variables are set.
- Include root and nested `AGENTS.md` files; do not skip a root file because a nested file exists.
- Re-check for nested `AGENTS.md` files under directories before you inspect or edit them.
- If an `AGENTS.md` file points to a shared entry point, skill, or other instruction file, read that referenced file before proceeding.
- Treat those repository instructions as binding project context. If any required instruction file cannot be read, stop and report that blocker.
