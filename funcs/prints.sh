#!/usr/bin/env bash
# prints.sh — display helpers for g8ldfish command scripts
#
# Sourced automatically by helpers.sh — do not source directly.

# ── Banners ───────────────────────────────────────────────────────────────────
print_banner() {
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 0
  local title="$1"
  _out ''
  _out '+--------------------------------------------------+'
  _outf '|  %-48s|\n' "$title"
  _out '+--------------------------------------------------+'
  _out ''
}

print_section() {
  local title="$1"
  _out "$title"
  _out "$(printf '%*s' "${#title}" '' | tr ' ' '-')"
}

# ── Key-value summaries ───────────────────────────────────────────────────────
print_field() {
  local label="$1"
  local value="${2:-}"
  local width="${3:-${#label}}"
  _outf '  %-*s  %s\n' "$width" "$label" "$value"
}
