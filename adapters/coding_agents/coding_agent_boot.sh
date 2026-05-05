#!/usr/bin/env bash
# coding_agent_boot.sh — shared Goldfish coding-agent adapter contract

if [[ -n "${_GOLDFISH_CODING_AGENT_BOOT_SH_LOADED:-}" ]]; then
  return 0
fi
_GOLDFISH_CODING_AGENT_BOOT_SH_LOADED=1

goldfish_coding_agent_capabilities_json() {
  jq -nc \
    --argjson managed "${GOLDFISH_CODING_AGENT_MANAGED:-true}" \
    --argjson json_stream "${GOLDFISH_CODING_AGENT_JSON_STREAM:-true}" \
    --argjson session_resume "${GOLDFISH_CODING_AGENT_SESSION_RESUME:-true}" \
    '{managed:$managed,json_stream:$json_stream,session_resume:$session_resume}'
}

goldfish_coding_agent_is_dangerous() {
  [[ "${ORCHESTRATOR_ACTIVE_POLICY_MODE:-}" == "dangerous" ]]
}

goldfish_coding_agent_is_resume() {
  [[ -n "${ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID:-}" ]]
}

goldfish_coding_agent_boot() {
  if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
    goldfish_coding_agent_capabilities_json
    exit 0
  fi

  GOLDFISH_BOOT_PROMPT_FILE="${ORCHESTRATOR_PROMPT_FILE:?missing prompt file}"
  GOLDFISH_BOOT_RESUME_SESSION_ID="${ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID:-}"
  GOLDFISH_BOOT_MODEL="${ORCHESTRATOR_CODING_AGENT_MODEL:-}"
  export GOLDFISH_BOOT_PROMPT_FILE
  export GOLDFISH_BOOT_RESUME_SESSION_ID
  export GOLDFISH_BOOT_MODEL

  if ! declare -f goldfish_coding_agent_launch >/dev/null; then
    printf 'Error: adapter must define goldfish_coding_agent_launch\n' >&2
    exit 2
  fi

  goldfish_coding_agent_launch "$@"
}
