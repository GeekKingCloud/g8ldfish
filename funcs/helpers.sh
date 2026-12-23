#!/usr/bin/env bash
# helpers.sh — shared helpers for g8ldfish command scripts
#
# Source this file from any project-aware command script:
#   source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/funcs/helpers.sh"

_dirname() {
  local path="${1:-}"
  case "$path" in
    */*)
      path="${path%/*}"
      [[ -n "$path" ]] || path="/"
      printf '%s\n' "$path"
      ;;
    *)
      printf '.\n'
      ;;
  esac
}

_source_path() {
  local source_path="${1:-${BASH_SOURCE[0]-}}"
  if [[ -z "$source_path" || "$source_path" == "bash" || "$source_path" == "-bash" ]]; then
    source_path="${BASH_ARGV0:-}"
  fi
  if [[ -z "$source_path" || "$source_path" == "bash" || "$source_path" == "-bash" ]]; then
    source_path="${0-}"
  fi
  printf '%s\n' "$source_path"
}

_source_dir() {
  local source_path
  source_path="$(_source_path "${1:-}")"
  cd "$(_dirname "$source_path")" && pwd
}

ORCHESTRATOR_DIR="${ORCHESTRATOR_DIR:-$(_source_dir "${BASH_SOURCE[0]-}")/..}"

_require_modern_bash() {
  local major="${BASH_VERSINFO[0]:-0}"
  local minor="${BASH_VERSINFO[1]:-0}"

  if (( major > 4 || (major == 4 && minor >= 3) )); then
    return 0
  fi

  printf 'Error: g8ldfish requires Bash 4.3 or newer; current shell is Bash %s.\n' "${BASH_VERSION:-unknown}" >&2
  printf 'On macOS, the system /bin/bash is usually 3.2. Install a modern Bash with: brew install bash\n' >&2
  printf 'Then put /opt/homebrew/bin or /usr/local/bin before /bin in PATH and rerun g8ldfish.\n' >&2
  exit 1
}

_require_modern_bash

# ── Shared modules ────────────────────────────────────────────────────────────
# shellcheck source=funcs/output.sh
source "$ORCHESTRATOR_DIR/funcs/output.sh"
# shellcheck source=funcs/prints.sh
source "$ORCHESTRATOR_DIR/funcs/prints.sh"
# shellcheck source=funcs/config.sh
source "$ORCHESTRATOR_DIR/funcs/config.sh"
# shellcheck source=funcs/tickets.sh
source "$ORCHESTRATOR_DIR/funcs/tickets.sh"
# shellcheck source=funcs/adapter_operations.sh
source "$ORCHESTRATOR_DIR/funcs/adapter_operations.sh"
# shellcheck source=funcs/git.sh
source "$ORCHESTRATOR_DIR/funcs/git.sh"
# shellcheck source=funcs/state.sh
source "$ORCHESTRATOR_DIR/funcs/state.sh"
# shellcheck source=funcs/agent.sh
source "$ORCHESTRATOR_DIR/funcs/agent.sh"
# shellcheck source=funcs/source_resolver.sh
source "$ORCHESTRATOR_DIR/funcs/source_resolver.sh"
# shellcheck source=funcs/context_preflight.sh
source "$ORCHESTRATOR_DIR/funcs/context_preflight.sh"
# shellcheck source=funcs/command_lock.sh
source "$ORCHESTRATOR_DIR/funcs/command_lock.sh"
# shellcheck source=funcs/runtime_cleanup.sh
source "$ORCHESTRATOR_DIR/funcs/runtime_cleanup.sh"
# shellcheck source=funcs/recovery.sh
source "$ORCHESTRATOR_DIR/funcs/recovery.sh"
# shellcheck source=funcs/orchestration.sh
source "$ORCHESTRATOR_DIR/funcs/orchestration.sh"
# shellcheck source=funcs/stale_attempt_recovery.sh
source "$ORCHESTRATOR_DIR/funcs/stale_attempt_recovery.sh"
# shellcheck source=funcs/check_reports.sh
source "$ORCHESTRATOR_DIR/funcs/check_reports.sh"
# shellcheck source=funcs/run_cleanup.sh
source "$ORCHESTRATOR_DIR/funcs/run_cleanup.sh"
# shellcheck source=funcs/retry_prep.sh
source "$ORCHESTRATOR_DIR/funcs/retry_prep.sh"
# shellcheck source=funcs/rerun_prep.sh
source "$ORCHESTRATOR_DIR/funcs/rerun_prep.sh"
# ── Interactive helpers ───────────────────────────────────────────────────────
_stdin_is_tty() {
  [[ -t 0 ]]
}

_tty_read() {
  local __var_name="$1"
  local prompt="${2:-}"
  local default="${3-}"
  local read_value=""

  if ! _stdin_is_tty; then
    _error 'Interactive input requires a TTY.'
  fi

  IFS= read -e -r -p "$prompt" read_value </dev/tty
  [[ -z "$read_value" && -n "$default" ]] && read_value="$default"
  printf -v "$__var_name" '%s' "$read_value"
}

_resolve_project_root() {
  local input="${1:-}"
  if [[ -n "$input" ]]; then
    [[ -d "$input" ]] || _error "Project path not found: $input"
    (
      cd "$input"
      pwd
    )
    return
  fi
  if [[ -d .g8ldfish || -d .git ]]; then
    pwd
    return
  fi
  _error 'Could not infer project root. Pass a project path.'
}

# ── Setup ─────────────────────────────────────────────────────────────────────
_setup() {
  unset ORCHESTRATOR_ACTIVE_POLICY_MODE
  _configure_output_mode
  PROJECT_ROOT="$(_resolve_project_root "${1:-}")"
  export PROJECT_ROOT
}

# ── Doc and jq helpers ────────────────────────────────────────────────────────
# Print the header comment block of a script as help text (strips leading '# ').
_show_help() {
  awk 'NR==1{next} /^# ── /{exit} /^#/{sub(/^# ?/,""); print; next} /^[^#]/{exit}' "$1"
}

_jq_text() {
  jq -r "$@" | tr -d '\r'
}
