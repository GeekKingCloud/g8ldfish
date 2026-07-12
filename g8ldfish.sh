#!/usr/bin/env bash
# g8ldfish — Parallel coding orchestrator CLI
#
# Usage:
#   g8ldfish <command> [options]  Issue a g8ldfish command
#   g8ldfish                      Show interactive menu
#
# Commands (simple, fish, cyberpunk):
# Setup:
#   install                              — Install g8ldfish locally
#   uninstall  | flush      | purge      — Remove a local g8ldfish install
#   init       | spawn      | boot       — Set up .g8ldfish/ runtime state for a project
#   update     | patch                 — Update a local g8ldfish install
# Usage:
#   scan       | snoop      | probe      — Create or distill worker-facing project context
#   spec       | case       | eval       — Aggregate future-state spec material
#   run        | swim       | execute    — Orchestrate ready tickets with short-lived workers
#   resume     | awaken     | unpause    — Resume an existing run without retry prep
#   retry      | loop       | stim       — Prepare and rerun a failed run or selected tickets
#   clean      | scavenge   | sweep      — Close out eligible run state or retain retry sources
#   check      | peek       | ping       — Report run status, issues, and next steps
#   cancel     | forget     | terminate  — Stop live g8ldfish work recorded for this project
# Help:
#   help       | --help     | -h         — Print the command menu
#   version    | --version  | -v         — Print the g8ldfish version
#
# Global flags:
#   --quiet    | -q                      — Suppress human-readable output
#
# Install:
#   Linux/Git Bash:
#     curl -fsSL https://raw.githubusercontent.com/GeekKingCloud/g8ldfish/main/install.sh | bash
#   Package managers:
#     bun install -g g8ldfish
#     npm install -g g8ldfish
#   macOS:
#     brew install bash jq git
#     curl -fsSL https://raw.githubusercontent.com/GeekKingCloud/g8ldfish/main/install.sh | "$(brew --prefix)/bin/bash"

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Helpers ───────────────────────────────────────────────────────────────────
print_version() {
  local version=''
  IFS= read -r version < "$ORCHESTRATOR_DIR/VERSION"
  printf 'g8ldfish %s\n' "$version"
}

show_help() {
  printf 'Usage: g8ldfish <command> [options]\n\n'
  printf 'Commands:\n'
  printf '  init       | spawn      | boot       — Set up .g8ldfish/ runtime state for a project\n'
  printf '  scan       | snoop      | probe      — Create or distill worker-facing project context\n'
  printf '  spec       | case       | eval       — Aggregate future-state spec material\n'
  printf '  run        | swim       | execute    — Orchestrate ready tickets with short-lived workers\n'
  printf '  resume     | awaken     | unpause    — Resume an existing run without retry prep\n'
  printf '  retry      | loop       | stim       — Prepare and rerun a failed run or selected tickets\n'
  printf '  clean      | scavenge   | sweep      — Close out eligible run state or retain retry sources\n'
  printf '  check      | peek       | ping       — Report run status, issues, and next steps\n'
  printf '  cancel     | forget     | terminate  — Stop live g8ldfish work recorded for this project\n'
  printf '  install                              — Install g8ldfish locally\n'
  printf '  update     | patch                 — Update a local g8ldfish install\n'
  printf '  uninstall  | flush      | purge      — Remove a local g8ldfish install\n'
  printf '  help       | --help     | -h         — Print the command menu\n'
  printf '  version    | --version  | -v         — Print the g8ldfish version\n'
  printf '\nGlobal flags:\n'
  printf '  --quiet    | -q                      — Suppress human-readable output\n'
  printf '\nRun without arguments for an interactive menu.\n'
}

parse_global_flag() {
  case "${1:-}" in
    --quiet|-q)
      ORCHESTRATOR_QUIET=true
      export ORCHESTRATOR_QUIET
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

show_menu() {
  if ! _stdin_is_tty; then
    printf 'Error: a command is required in non-interactive mode.\n' >&2
    printf 'Run "g8ldfish help" for available commands.\n' >&2
    exit 1
  fi
  printf '\n'
  printf '+--------------------------------------------------+\n'
  printf '|            g8ldfish — Menu                       |\n'
  printf '+--------------------------------------------------+\n'
  printf '\n'
  printf '  1) init        — Set up .g8ldfish/ runtime state for a project\n'
  printf '  2) scan        — Create or distill worker-facing project context\n'
  printf '  3) spec        — Aggregate future-state spec material\n'
  printf '  4) run         — Orchestrate ready tickets with short-lived workers\n'
  printf '  5) resume      — Resume an existing run without retry prep\n'
  printf '  6) retry       — Prepare and rerun a failed run or selected tickets\n'
  printf '  7) clean       — Close out eligible run state or retain retry sources\n'
  printf '  8) check       — Report run status, issues, and next steps\n'
  printf '  9) cancel      — Stop live g8ldfish work recorded for this project\n'
  printf '  10) update     — Update a local g8ldfish install\n'
  printf '  11) uninstall  — Remove a local g8ldfish install\n'
  printf '  12) install    — Install g8ldfish locally\n'
  printf '  13) version    — Print the g8ldfish version\n'
  printf '\n'
  local choice=""
  _tty_read choice 'Choose a command [1-13]: '
  printf '\n'
  case "$choice" in
    1|init|spawn|boot)                 CMD="init"       ;;
    2|scan|snoop|probe)                CMD="scan"       ;;
    3|spec|case|eval)                  CMD="spec"       ;;
    4|run|swim|execute)                CMD="run"        ;;
    5|resume|awaken|unpause)           CMD="resume"     ;;
    6|retry|loop|stim)                 CMD="retry"      ;;
    7|clean|scavenge|sweep)            CMD="clean"      ;;
    8|check|peek|ping)                 CMD="check"      ;;
    9|cancel|forget|terminate)         CMD="cancel"     ;;
    10|update|patch)                   CMD="update"     ;;
    11|uninstall|flush|purge)          CMD="uninstall"  ;;
    12|install)                        CMD="install"    ;;
    13|version)                        CMD="version"    ;;
    *)
      printf 'Error: unknown choice: %s\n' "$(_terminal_safe_line "$choice")" >&2
      exit 1
      ;;
  esac
}

# ── Global flags (strip before command dispatch) ──────────────────────────────
PARSED_ARGS=("$@")
while [[ ${#PARSED_ARGS[@]} -gt 0 ]]; do
  if parse_global_flag "${PARSED_ARGS[0]}"; then
    PARSED_ARGS=("${PARSED_ARGS[@]:1}")
  else
    break
  fi
done

# ── Extract command and passthrough args ──────────────────────────────────────
CMD="${PARSED_ARGS[0]:-}"
if [[ ${#PARSED_ARGS[@]} -gt 0 ]]; then
  PARSED_ARGS=("${PARSED_ARGS[@]:1}")
else
  PARSED_ARGS=()
fi
if [[ ${#PARSED_ARGS[@]} -gt 0 ]]; then
  PASSTHROUGH_ARGS=("${PARSED_ARGS[@]}")
else
  PASSTHROUGH_ARGS=()
fi

# ── Passthrough global flags ──────────────────────────────────────────────────
while [[ ${#PASSTHROUGH_ARGS[@]} -gt 0 ]]; do
  if parse_global_flag "${PASSTHROUGH_ARGS[0]}"; then
    PASSTHROUGH_ARGS=("${PASSTHROUGH_ARGS[@]:1}")
  else
    break
  fi
done

# ── Normalise command ─────────────────────────────────────────────────────────
case "$CMD" in
  install)                        CMD="install"    ;;
  uninstall|flush|purge)          CMD="uninstall"  ;;
  init|spawn|boot)                CMD="init"       ;;
  update|patch)                   CMD="update"     ;;
  scan|snoop|probe)               CMD="scan"       ;;
  spec|case|eval)                 CMD="spec"       ;;
  run|swim|execute)               CMD="run"        ;;
  resume|awaken|unpause)          CMD="resume"     ;;
  retry|loop|stim)                CMD="retry"      ;;
  clean|scavenge|sweep)           CMD="clean"      ;;
  check|peek|ping)                CMD="check"      ;;
  cancel|forget|terminate)        CMD="cancel"     ;;
  help|--help|-h)
    show_help
    exit 0
    ;;
  version|--version|-v)
    print_version
    exit 0
    ;;
  "") show_menu ;;
  *)
    printf 'Error: unknown command: %s\n' "$(_terminal_safe_line "$CMD")" >&2
    printf 'Run "g8ldfish help" for available commands.\n' >&2
    exit 1
    ;;
esac

if [[ ${#PASSTHROUGH_ARGS[@]} -gt 0 ]]; then
  exec "${BASH:-bash}" "$ORCHESTRATOR_DIR/${CMD}.sh" "${PASSTHROUGH_ARGS[@]}"
else
  exec "${BASH:-bash}" "$ORCHESTRATOR_DIR/${CMD}.sh"
fi
