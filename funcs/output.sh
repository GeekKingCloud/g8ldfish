#!/usr/bin/env bash
# output.sh — shared output helpers for Goldfish scripts
#
# Sourced automatically by helpers.sh — do not source directly.

# ── Output mode ───────────────────────────────────────────────────────────────
_configure_output_mode() {
  ORCHESTRATOR_QUIET="${ORCHESTRATOR_QUIET:-false}"
  ORCHESTRATOR_JSON="${ORCHESTRATOR_JSON:-false}"
  export ORCHESTRATOR_QUIET ORCHESTRATOR_JSON
}

_output_fd() {
  if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
    printf '2\n'
  else
    printf '1\n'
  fi
}

_terminal_safe_text() {
  {
    if (($# > 0)); then
      printf '%s' "$1"
    else
      cat
    fi
  } |
    LC_ALL=C sed -E $'s/\x1B\\][^\x07\x1B]*(\x07|\x1B\\\\)//g; s/\x1B[P_^X][^\x1B]*(\x1B\\\\)//g; s/\x1B\\[[0-?]*[ -/]*[@-~]//g; s/\x1B\\].*//g; s/\x1B[P_^X].*//g; s/\x1B[@-Z\\\\-_]//g; s/\x1B//g' |
    LC_ALL=C tr -d '\000-\010\013\014\015-\037\177'
}

_terminal_safe_line() {
  local s
  s="$(_terminal_safe_text "${1:-}")"
  s="${s//$'\n'/ }"
  s="${s//$'\t'/ }"
  printf '%s' "$s"
}

_out() {
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 0
  local fd
  fd="$(_output_fd)"
  printf '%s\n' "$*" >&"$fd"
}

_outf() {
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 0
  local fd
  fd="$(_output_fd)"
  printf "$@" >&"$fd"
}

_log() {
  local message="$1"
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 0
  printf '[goldfish] %s\n' "$(_terminal_safe_line "$message")" >&2
}

_run_log() {
  local message="$1"
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 0
  if [[ -n "${RUN_ID:-}" ]]; then
    printf '[goldfish run %s] %s\n' "$RUN_ID" "$message" >&2
  else
    _log "$message"
  fi
}

_run_logf() {
  local message=""
  (($# > 0)) || return 0
  printf -v message "$@"
  _run_log "$message"
}

# ── Errors ────────────────────────────────────────────────────────────────────
_json_error() {
  jq -n --arg error "$1" '{ok: false, error: $error}'
}

_error() {
  local message="$1"
  if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
    _json_error "$message"
  else
    printf 'Error: %s\n' "$(_terminal_safe_line "$message")" >&2
  fi
  exit 1
}
