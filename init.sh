#!/usr/bin/env bash
# init.sh — Set up .g8ldfish runtime state for a project
#
# Usage:
#   g8ldfish init [options]
#
# Aliases: spawn, boot

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h) _show_help "${BASH_SOURCE[0]}"; exit 0 ;;
    -*)
      printf 'Error: unknown option "%s".\n' "$(_terminal_safe_line "$1")" >&2
      exit 1
      ;;
    *)
      printf 'Error: unexpected argument "%s".\n' "$(_terminal_safe_line "$1")" >&2
      exit 1
      ;;
  esac
done

# ── Init ──────────────────────────────────────────────────────────────────────
_setup "$PWD"
_ensure_config
_acquire_project_command_lock init
_load_config

print_banner 'g8ldfish init'
print_field 'Project root' "$PROJECT_ROOT" 12
print_field 'Config root' "$CONFIG_ROOT" 12
printf '\n'
_out '  Next: configure .g8ldfish/config.env. To start work, supply your sources: g8ldfish run --scan CURRENT_SOURCE --spec TARGET_SOURCE.'
