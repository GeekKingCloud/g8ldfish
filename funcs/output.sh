#!/usr/bin/env bash
# output.sh — shared output helpers for g8ldfish scripts
#
# Sourced automatically by helpers.sh — do not source directly.

# ── Output mode ───────────────────────────────────────────────────────────────
_configure_output_mode() {
  ORCHESTRATOR_QUIET="${ORCHESTRATOR_QUIET:-false}"
  ORCHESTRATOR_JSON="${ORCHESTRATOR_JSON:-false}"
  VERBOSE_OUTPUT="${VERBOSE_OUTPUT:-false}"
  export ORCHESTRATOR_QUIET ORCHESTRATOR_JSON VERBOSE_OUTPUT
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
    LC_ALL=C sed -E $'s/\x1B\\][^\x07\x1B]*(\x07|\x1B\\\\)//g; s/\x1B[P_^X][^\x1B]*(\x1B\\\\)//g; s/\x1B\\[[0-?]*[ -/]*[@-~]//g; s/\x1B\\].*//g; s/\x1B[P_^X].*//g; s/\x1B[@-Z\\\\-_]//g; s/\x1B//g; s/\xC2[\x80-\x9F]//g; s/\xD8\x9C//g; s/\xE2\x80[\x8E\x8F\xAA-\xAE]//g; s/\xE2\x81[\xA6-\xA9]//g' |
    LC_ALL=C tr -d '\000-\010\013\014\015-\037\177\200-\237'
}

_terminal_safe_line() {
  local s
  s="$(_terminal_safe_text "${1:-}")"
  s="${s//$'\n'/ }"
  s="${s//$'\t'/ }"
  printf '%s' "$s"
}

_output_is_truthy() {
  case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
    1|true|yes|on)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

_verbose_output_enabled() {
  _output_is_truthy "${VERBOSE_OUTPUT:-false}"
}

_color_output_enabled() {
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 1
  [[ -z "${NO_COLOR:-}" ]] || return 1
  [[ -t 2 ]] || return 1
  [[ "${TERM:-}" != "dumb" ]] || return 1
}

_color_code() {
  local style="$1"
  _color_output_enabled || return 0
  case "$style" in
    error)   printf '\033[31m' ;;
    warn)    printf '\033[33m' ;;
    success) printf '\033[32m' ;;
    detail)  printf '\033[2m'  ;;
    active)  printf '\033[36m' ;;
    reset)   printf '\033[0m'  ;;
  esac
}

_log_prefix() {
  local style="${1:-active}"
  if _color_output_enabled; then
    printf '%s[g8ldfish]%s' "$(_color_code "$style")" "$(_color_code reset)"
  else
    printf '[g8ldfish]'
  fi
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
  printf '%s %s\n' "$(_log_prefix active)" "$(_terminal_safe_line "$message")" >&2
}

_run_log() {
  local message="$1"
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 0
  if [[ -n "${RUN_ID:-}" ]]; then
    if _color_output_enabled; then
      printf '%s[g8ldfish run %s]%s %s\n' "$(_color_code active)" "$RUN_ID" "$(_color_code reset)" "$(_terminal_safe_line "$message")" >&2
    else
      printf '[g8ldfish run %s] %s\n' "$RUN_ID" "$(_terminal_safe_line "$message")" >&2
    fi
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

_run_verbose_log() {
  _verbose_output_enabled || return 0
  _run_log "$1"
}

_run_verbose_logf() {
  local message=""
  _verbose_output_enabled || return 0
  (($# > 0)) || return 0
  printf -v message "$@"
  _run_log "$message"
}

# ── Activity Indicator ───────────────────────────────────────────────────────
# Coding-agent turns can be quiet while the model ingests context. The activity
# indicator gives interactive users a heartbeat without touching JSON stdout.
_ACTIVITY_PID=""
_ACTIVITY_MESSAGE=""
_ACTIVITY_PREVIOUS_INT_TRAP=""
_ACTIVITY_PREVIOUS_TERM_TRAP=""
_ACTIVITY_PREVIOUS_EXIT_TRAP=""
_ACTIVITY_TRAPS_INSTALLED=0

_activity_enabled() {
  [[ "${ORCHESTRATOR_QUIET:-false}" != "true" ]] || return 1
  [[ "${_g8ldfish_activity_disabled:-false}" != "true" ]] || return 1
  [[ -t 2 ]] || return 1
  [[ "${TERM:-}" != "dumb" ]] || return 1
}

_activity_start() {
  local message="$1"
  local frame_width=8
  # The non-ASCII bubble and reversed C are intentional g8ldfish branding for
  # interactive terminals. This path is TTY-only and never touches JSON stdout.
  local frames=(
    "° ° C>< "
    "° C>< ° "
    "C>< ° ° "
    "><Ↄ ° ° "
    "° ><Ↄ ° "
    "° ° ><Ↄ "
  )

  _activity_enabled || return 0
  _activity_stop
  _ACTIVITY_MESSAGE="$(_terminal_safe_line "$message")"
  printf '\033[?25l' >&2
  printf '  \033[s%*s %s ' "$frame_width" "" "$_ACTIVITY_MESSAGE" >&2
  (
    local i=0 frame
    while true; do
      frame="${frames[$i]}"
      if _color_output_enabled; then
        printf '\033[u%s%s%s' "$(_color_code active)" "$frame" "$(_color_code reset)" >&2
      else
        printf '\033[u%s' "$frame" >&2
      fi
      i=$(( (i + 1) % ${#frames[@]} ))
      sleep 0.2
    done
  ) &
  _ACTIVITY_PID="$!"
}

_activity_stop() {
  [[ -n "${_ACTIVITY_PID:-}" ]] || return 0
  kill "$_ACTIVITY_PID" >/dev/null 2>&1 || true
  wait "$_ACTIVITY_PID" >/dev/null 2>&1 || true
  _ACTIVITY_PID=""
  printf '\r\033[K\033[?25h' >&2
}

_activity_install_traps() {
  [[ -n "${_ACTIVITY_PID:-}" ]] || return 0
  _ACTIVITY_PREVIOUS_INT_TRAP="$(trap -p INT || true)"
  _ACTIVITY_PREVIOUS_TERM_TRAP="$(trap -p TERM || true)"
  _ACTIVITY_PREVIOUS_EXIT_TRAP="$(trap -p EXIT || true)"
  _ACTIVITY_TRAPS_INSTALLED=1
  trap '_activity_stop; trap - INT; kill -s INT "$$"' INT
  trap '_activity_stop; trap - TERM; kill -s TERM "$$"' TERM
  trap '_activity_stop' EXIT
}

_activity_restore_traps() {
  _activity_stop
  [[ "${_ACTIVITY_TRAPS_INSTALLED:-0}" -eq 1 ]] || return 0
  if [[ -n "${_ACTIVITY_PREVIOUS_INT_TRAP:-}" ]]; then
    eval "$_ACTIVITY_PREVIOUS_INT_TRAP"
  else
    trap - INT
  fi
  if [[ -n "${_ACTIVITY_PREVIOUS_TERM_TRAP:-}" ]]; then
    eval "$_ACTIVITY_PREVIOUS_TERM_TRAP"
  else
    trap - TERM
  fi
  if [[ -n "${_ACTIVITY_PREVIOUS_EXIT_TRAP:-}" ]]; then
    eval "$_ACTIVITY_PREVIOUS_EXIT_TRAP"
  else
    trap - EXIT
  fi
  _ACTIVITY_PREVIOUS_INT_TRAP=""
  _ACTIVITY_PREVIOUS_TERM_TRAP=""
  _ACTIVITY_PREVIOUS_EXIT_TRAP=""
  _ACTIVITY_TRAPS_INSTALLED=0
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
    if _color_output_enabled; then
      printf '%sError:%s %s\n' "$(_color_code error)" "$(_color_code reset)" "$(_terminal_safe_line "$message")" >&2
    else
      printf 'Error: %s\n' "$(_terminal_safe_line "$message")" >&2
    fi
  fi
  exit 1
}
