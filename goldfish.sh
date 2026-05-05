#!/usr/bin/env bash
# Goldfish — Parallel coding orchestrator CLI
#
# Usage:
#   goldfish <command> [options]                 Issue a Goldfish command
#   goldfish                                     Show interactive menu
#
# Commands:
#   init       — Set up .goldfish runtime state for a project
#   scan       — Create or distill worker-facing project context
#   spec       — Import the future-state spec pointer
#   run        — Orchestrate ready tickets with short-lived workers
#   retry      — Prepare and rerun a failed run or selected tickets
#   clean      — Prepare a fresh run without launching workers
#   check      — Report run status, issues, and next steps
#   cancel     — Stop live Goldfish work recorded for this project
#   install    — Install Goldfish locally
#   update     — Update a local Goldfish install
#   uninstall  — Remove a local Goldfish install
#   help       | --help    | -h                      — Print the command menu
#   version    | --version | -v                      — Print the goldfish version
#
# Global flags:
#   --quiet | -q                                    — Suppress human-readable output

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Helpers ───────────────────────────────────────────────────────────────────
print_version() {
  local version=''
  IFS= read -r version < "$ORCHESTRATOR_DIR/VERSION"
  printf 'goldfish %s\n' "$version"
}

show_help() {
  printf 'Usage: goldfish <command> [options]\n\n'
  printf 'Commands:\n'
  printf '  init       — Set up .goldfish runtime state for a project\n'
  printf '  scan       — Create or distill worker-facing project context\n'
  printf '  spec       — Import the future-state spec pointer\n'
  printf '  run        — Orchestrate ready tickets with short-lived workers\n'
  printf '  retry      — Prepare and rerun a failed run or selected tickets\n'
  printf '  clean      — Prepare a fresh run without launching workers\n'
  printf '  check      — Report run status, issues, and next steps\n'
  printf '  cancel     — Stop live Goldfish work recorded for this project\n'
  printf '  install    — Install Goldfish locally\n'
  printf '  update     — Update a local Goldfish install\n'
  printf '  uninstall  — Remove a local Goldfish install\n'
  printf '  help       | --help    | -h                      — Print the command menu\n'
  printf '  version    | --version | -v                      — Print the goldfish version\n'
  printf '\nGlobal flags:\n'
  printf '  --quiet | -q                                    — Suppress human-readable output\n'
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
    printf 'Run "goldfish help" for available commands.\n' >&2
    exit 1
  fi
  printf '\n'
  printf '+--------------------------------------------------+\n'
  printf '|  Goldfish — Menu                                 |\n'
  printf '+--------------------------------------------------+\n'
  printf '\n'
  printf '  1) init       — Set up .goldfish/ runtime state for a project\n'
  printf '  2) scan       — Create or distill worker-facing project context\n'
  printf '  3) spec       — Import the future-state spec pointer\n'
  printf '  4) run        — Orchestrate ready tickets with short-lived workers\n'
  printf '  5) retry      — Prepare and rerun a failed run or selected tickets\n'
  printf '  6) clean      — Prepare a fresh run without launching workers\n'
  printf '  7) check      — Report run status, issues, and next steps\n'
  printf '  8) cancel     — Stop live Goldfish work for this project\n'
  printf '  9) update     — Update a local Goldfish install\n'
  printf ' 10) uninstall  — Remove a local Goldfish install\n'
  printf ' 11) install    — Install Goldfish locally\n'
  printf ' 12) version    — Print the goldfish version\n'
  printf '\n'
  local choice=""
  _tty_read choice 'Choose a command [1-12]: '
  printf '\n'
  case "$choice" in
    1|init)       CMD="init"       ;;
    2|scan)       CMD="scan"       ;;
    3|spec)       CMD="spec"       ;;
    4|run)        CMD="run"        ;;
    5|retry)      CMD="retry"      ;;
    6|clean)      CMD="clean"      ;;
    7|check)      CMD="check"      ;;
    8|cancel)     CMD="cancel"     ;;
    9|update)     CMD="update"     ;;
    10|uninstall) CMD="uninstall"  ;;
    11|install)   CMD="install"    ;;
    12|version)   CMD="version"    ;;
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

while [[ ${#PASSTHROUGH_ARGS[@]} -gt 0 ]]; do
  if parse_global_flag "${PASSTHROUGH_ARGS[0]}"; then
    PASSTHROUGH_ARGS=("${PASSTHROUGH_ARGS[@]:1}")
  else
    break
  fi
done

# ── Normalise command ─────────────────────────────────────────────────────────
# `review` is intentionally deferred for v1.0.0. Do not expose it until
# source-control provider adapters and PR review-context tests exist.
case "$CMD" in
  init|scan|spec|run|retry|clean|check|cancel|install|update|uninstall) ;;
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
    printf 'Run "goldfish help" for available commands.\n' >&2
    exit 1
    ;;
esac

if [[ ${#PASSTHROUGH_ARGS[@]} -gt 0 ]]; then
  exec "${BASH:-bash}" "$ORCHESTRATOR_DIR/${CMD}.sh" "${PASSTHROUGH_ARGS[@]}"
else
  exec "${BASH:-bash}" "$ORCHESTRATOR_DIR/${CMD}.sh"
fi
