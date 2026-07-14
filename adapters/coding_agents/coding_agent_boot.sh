#!/usr/bin/env bash
# coding_agent_boot.sh — shared g8ldfish coding-agent adapter contract

if [[ -n "${_G8LDFISH_CODING_AGENT_BOOT_SH_LOADED:-}" ]]; then
  return 0
fi
_G8LDFISH_CODING_AGENT_BOOT_SH_LOADED=1

g8ldfish_coding_agent_capabilities_json() {
  jq -nc \
    --argjson managed "${G8LDFISH_CODING_AGENT_MANAGED:-true}" \
    --argjson json_stream "${G8LDFISH_CODING_AGENT_JSON_STREAM:-true}" \
    --argjson session_resume "${G8LDFISH_CODING_AGENT_SESSION_RESUME:-true}" \
    --argjson read_only_containment "${G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT:-false}" \
    --arg containment_kind "${G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT_KIND:-none}" \
    '{
      managed:$managed,
      json_stream:$json_stream,
      session_resume:$session_resume,
      read_only_containment:$read_only_containment,
      read_only_containment_kind:$containment_kind
    }'
}

g8ldfish_coding_agent_is_dangerous() {
  [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" != "reevaluate" ]] || return 1
  [[ "${ORCHESTRATOR_ACTIVE_POLICY_MODE:-}" == "dangerous" \
    || "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" \
    || -n "${ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE:-}" ]]
}

g8ldfish_coding_agent_is_resume() {
  [[ -n "${ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID:-}" ]]
}

g8ldfish_coding_agent_boot() {
  if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
    g8ldfish_coding_agent_capabilities_json
    exit 0
  fi

  G8LDFISH_BOOT_PROMPT_FILE="${ORCHESTRATOR_PROMPT_FILE:?missing prompt file}"
  G8LDFISH_BOOT_RESUME_SESSION_ID="${ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID:-}"
  G8LDFISH_BOOT_MODEL="${ORCHESTRATOR_CODING_AGENT_MODEL:-}"
  export G8LDFISH_BOOT_PROMPT_FILE
  export G8LDFISH_BOOT_RESUME_SESSION_ID
  export G8LDFISH_BOOT_MODEL

  if ! declare -f g8ldfish_coding_agent_launch >/dev/null; then
    printf 'Error: adapter must define g8ldfish_coding_agent_launch\n' >&2
    exit 2
  fi

  g8ldfish_coding_agent_launch "$@"
}
