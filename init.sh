#!/usr/bin/env bash
# init.sh — Set up .goldfish runtime state for a project
#
# Usage:
#   goldfish init

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Init ──────────────────────────────────────────────────────────────────────
_setup "$PWD"
_ensure_config
_acquire_project_command_lock init
_load_config

print_banner 'Goldfish init'
print_field 'Project root' "$PROJECT_ROOT"
print_field 'Config root' "$CONFIG_ROOT"
printf '\n'
_out '  Next: edit .goldfish/project_context.md and .goldfish/spec.md.'
