#!/usr/bin/env bash
# g8ldfish — Parallel coding orchestrator CLI

set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

print_version() {
  local version=''
  IFS= read -r version < "$ORCHESTRATOR_DIR/VERSION"
  printf 'g8ldfish %s\n' "$version"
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
  printf '  1) init       — Set up .g8ldfish/ runtime state for a project\n'
  printf '  2) run        — Orchestrate ready tickets with short-lived workers\n'
  printf '  3) resume     — Resume an existing run without retry prep\n'
  printf '  4) retry      — Retry unfinished tickets from a recorded run\n'
  printf '  5) clean      — Close out eligible run state or retain retry sources\n'
  printf '  6) check      — Report run status, issues, and next steps\n'
  printf '  7) cancel     — Stop live g8ldfish work recorded for this project\n'
  printf '  8) update     — Update a local g8ldfish install\n'
  printf '  9) uninstall  — Remove a local g8ldfish install\n'
  printf '  10) install   — Install g8ldfish locally\n'
  printf '  11) version   — Print the g8ldfish version\n'
  printf '\n'
  local choice=""
  _tty_read choice 'Choose a command [1-11]: '
  printf '\n'
  case "$choice" in
    1|init|spawn|boot)                 CMD="init"       ;;
    2|run|swim|execute)                CMD="run"        ;;
    3|resume|awaken|unpause)           CMD="resume"     ;;
    4|retry|loop|stim)                 CMD="retry"      ;;
    5|clean|scavenge|sweep)            CMD="clean"      ;;
    6|check|peek|ping)                 CMD="check"      ;;
    7|cancel|forget|terminate)         CMD="cancel"     ;;
    8|update|patch)                    CMD="update"     ;;
    9|uninstall|flush|purge)           CMD="uninstall"  ;;
    10|install)                        CMD="install"    ;;
    11|version)                        CMD="version"    ;;
    *)
      printf 'Error: unknown choice: %s\n' "$(_terminal_safe_line "$choice")" >&2
      exit 1
      ;;
  esac
}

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

case "$CMD" in
  install)                        CMD="install"    ;;
  uninstall|flush|purge)          CMD="uninstall"  ;;
  init|spawn|boot)                CMD="init"       ;;
  update|patch)                   CMD="update"     ;;
  run|swim|execute)               CMD="run"        ;;
  resume|awaken|unpause)          CMD="resume"     ;;
  retry|loop|stim)                CMD="retry"      ;;
  clean|scavenge|sweep)           CMD="clean"      ;;
  check|peek|ping)                CMD="check"      ;;
  cancel|forget|terminate)        CMD="cancel"     ;;
  help|--help|-h)
    _show_help g8ldfish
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
