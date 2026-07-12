#!/usr/bin/env bash
# capabilities.sh — worker capability helpers for g8ldfish agents

# Worker runtime, bootstrap, and capability request helpers.

# ── Worker Identity And Ticket Type ───────────────────────────────────────────
_worker_agent_id() {
  local ticket_id="$1" attempt="${2:-1}" suffix="${3:-}"
  if [[ -n "$suffix" ]]; then
    printf '%s-%s-%s' "$RUN_ID" "$ticket_id" "$suffix"
  elif [[ "$attempt" -gt 1 ]]; then
    printf '%s-%s-r%s' "$RUN_ID" "$ticket_id" "$attempt"
  else
    printf '%s-%s' "$RUN_ID" "$ticket_id"
  fi
}

_ticket_is_research() {
  jq -r '
    . as $ticket
    | (
      if ((($ticket.disciplines // []) | type) == "array") then
        (($ticket.disciplines // []) | map(tostring | ascii_downcase) | any(. == "research"))
      else
        false
      end
    )
  ' "$1"
}

# ── Runtime Capability Grants ─────────────────────────────────────────────────
# Capability files are g8ldfish-owned policy data. Workers request capabilities;
# shell validates and records grants before they affect execution.
_current_host_runtime() {
  local uname_s
  uname_s="$(uname -s 2>/dev/null || printf 'Linux')"
  case "$uname_s" in
    Linux) printf 'linux' ;;
    Darwin) printf 'macos' ;;
    CYGWIN*|MINGW*|MSYS*) printf 'windows' ;;
    *) printf 'linux' ;;
  esac
}

_browser_proof_runtime_available() {
  local candidate
  if command -v google-chrome >/dev/null 2>&1 \
    || command -v chrome >/dev/null 2>&1 \
    || command -v chromium >/dev/null 2>&1 \
    || command -v chromium-browser >/dev/null 2>&1 \
    || command -v msedge >/dev/null 2>&1 \
    || command -v microsoft-edge >/dev/null 2>&1 \
    || command -v firefox >/dev/null 2>&1; then
    return 0
  fi

  case "$(_current_host_runtime)" in
    windows)
      for candidate in \
        '/c/Program Files/Google/Chrome/Application/chrome.exe' \
        '/c/Program Files (x86)/Google/Chrome/Application/chrome.exe' \
        '/c/Program Files/Microsoft/Edge/Application/msedge.exe' \
        '/c/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'
      do
        [[ -f "$candidate" ]] && return 0
      done
      ;;
    macos)
      for candidate in \
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' \
        '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge' \
        '/Applications/Firefox.app/Contents/MacOS/firefox'
      do
        [[ -x "$candidate" ]] && return 0
      done
      ;;
  esac

  return 1
}

_normalize_runtime_name() {
  local raw="${1:-}"
  raw="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')"
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  case "$raw" in
    '' ) printf '' ;;
    linux|gnu/linux) printf 'linux' ;;
    darwin|macos|macosx|osx) printf 'macos' ;;
    cygwin*|mingw*|msys*|windows|win32|win64|nt) printf 'windows' ;;
    browser|web) printf 'browser' ;;
    device) printf 'device' ;;
    *) printf '%s' "$raw" ;;
  esac
}

_runtime_capability_grants_file() {
  if [[ -n "${RUN_DIR:-}" ]]; then
    printf '%s/runtime-capabilities.json\n' "$RUN_DIR"
  else
    printf '%s/runtime-capabilities.json\n' "$ORCHESTRATOR_ROOT"
  fi
}

_runtime_capability_grants_from_file_json() {
  local grants_file="$1"
  if [[ -f "$grants_file" ]]; then
    jq -c '
      if type == "array" then map(strings)
      elif type == "object" then ((.grants // []) | map(strings))
      else [] end
      | map(select(length > 0))
      | unique
    ' "$grants_file" 2>/dev/null || printf '[]\n'
  else
    printf '[]\n'
  fi
}

_granted_runtime_capabilities_json() {
  local run_grants_file root_grants_file run_grants_json root_grants_json

  run_grants_file="$(_runtime_capability_grants_file)"
  root_grants_file="$ORCHESTRATOR_ROOT/runtime-capabilities.json"
  run_grants_json="$(_runtime_capability_grants_from_file_json "$run_grants_file")"
  if [[ "$root_grants_file" == "$run_grants_file" ]]; then
    root_grants_json='[]'
  else
    root_grants_json="$(_runtime_capability_grants_from_file_json "$root_grants_file")"
  fi

  jq -nc --argjson run "$run_grants_json" --argjson root "$root_grants_json" '($root + $run) | unique'
}

_available_proof_runtimes_json() {
  local default_runtime=""
  local base_json='[]'
  local granted_json='[]'

  default_runtime="$(_current_host_runtime)"
  base_json="$(printf '%s\n' "$default_runtime" | jq -Rsc 'split("\n") | map(select(length > 0)) | unique')"
  if _browser_proof_runtime_available; then
    base_json="$(jq -nc --argjson base "$base_json" '$base + ["browser"] | unique')"
  fi
  granted_json="$(_granted_runtime_capabilities_json)"
  jq -cn \
    --argjson base "$base_json" \
    --argjson granted "$granted_json" \
    '($base + $granted) | map(select(type == "string" and length > 0)) | unique'
}

_proof_runtime_available() {
  local target_runtime="$1"
  local normalized_target=""

  normalized_target="$(_normalize_runtime_name "$target_runtime")"
  [[ -n "$normalized_target" ]] || {
    printf 'true\n'
    return 0
  }

  if printf '%s\n' "$(_available_proof_runtimes_json)" | jq -e --arg runtime "$normalized_target" 'index($runtime) != null' > /dev/null; then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

_available_proof_runtimes_text() {
  local runtimes_json=''

  runtimes_json="$(_available_proof_runtimes_json)"
  if [[ "$(printf '%s\n' "$runtimes_json" | jq 'length')" -eq 0 ]]; then
    printf 'none\n'
  else
    printf '%s\n' "$runtimes_json" | jq -r 'join(", ")'
  fi
}

# ── Request Artifact Paths ────────────────────────────────────────────────────
_run_requests_root() {
  printf '%s/requests\n' "$RUN_DIR"
}

_policy_grants_file() {
  if [[ -n "${RUN_DIR:-}" ]]; then
    printf '%s/policy-grants.json\n' "$RUN_DIR"
  else
    printf '%s/policy-grants.json\n' "$ORCHESTRATOR_ROOT"
  fi
}

# ── Effective Execution Policy ────────────────────────────────────────────────
_ticket_effective_execution_mode() {
  local ticket_id="$1"
  local grants_file=""
  local base_mode=""

  base_mode="$(_orchestrator_active_policy_mode)"
  if [[ "$base_mode" == 'dangerous' ]]; then
    printf '%s\n' "$base_mode"
    return 0
  fi

  grants_file="$(_policy_grants_file)"
  if [[ -f "$grants_file" ]] && jq -e --arg ticket_id "$ticket_id" '(.dangerous_tickets // []) | index($ticket_id) != null' "$grants_file" > /dev/null 2>&1; then
    printf 'dangerous\n'
  else
    printf '%s\n' "$base_mode"
  fi
}

_run_request_inbox_dir() {
  printf '%s/inbox\n' "$(_run_requests_root)"
}

_ticket_request_inbox_dir() {
  local ticket_id="$1" attempt="${2:-1}"
  printf '%s/%s.attempt-%s\n' "$(_run_request_inbox_dir)" "$ticket_id" "$attempt"
}

_bootstrap_temp_root() {
  local ticket_id="${1:-shared}"
  if [[ -n "${RUN_DIR:-}" ]]; then
    printf '%s/tmp/%s\n' "$RUN_DIR" "$ticket_id"
  else
    printf '%s/tmp/%s\n' "$(_orchestrator_runs_root)/${RUN_ID:-current}" "$ticket_id"
  fi
}

_orchestrator_active_policy_mode() {
  local raw="${1:-${ORCHESTRATOR_ACTIVE_POLICY_MODE:-approval-aware}}"
  raw="$(_normalize_runtime_name "$raw")"
  case "$raw" in
    dangerous) printf 'dangerous\n' ;;
    approval-aware|approval_aware|approvalaware|orchestrated|full-auto|full_auto|fullauto|'')
      printf 'approval-aware\n'
      ;;
    *)
      printf '%s\n' "$raw"
      ;;
  esac
}

# ── Worker Request Contract ───────────────────────────────────────────────────
_bootstrap_worker_context_json() {
  local worktree="$1" ticket_id="$2" attempt="${3:-1}"
  local temp_root="" request_dir=""

  temp_root="$(_bootstrap_temp_root "$ticket_id")"
  request_dir="$(_ticket_request_inbox_dir "$ticket_id" "$attempt")"
  mkdir -p "$temp_root" "$request_dir"

  jq -n \
    --arg status 'ready' \
    --arg temp_root "$temp_root" \
    --arg request_dir "$request_dir" \
    --arg execution_mode "$(_ticket_effective_execution_mode "$ticket_id")" \
    '{
      status:$status,
      temp_root:$temp_root,
      request_dir:$request_dir,
      execution_mode:$execution_mode
    }'
}

_worker_request_contract_json() {
  jq -nc '
    {
      type: "permission|bootstrap|runtime",
      subtype: "command_escalation|git_safe_directory|temp_root|target_runtime_access|project_runtime",
      valid_combinations: [
        "permission/command_escalation",
        "bootstrap/git_safe_directory",
        "bootstrap/temp_root",
        "bootstrap/project_runtime",
        "runtime/target_runtime_access"
      ],
      summary: "...",
      justification: "...",
      requested_action: "...",
      risk: "low|medium|high"
    }'
}
