#!/usr/bin/env bash
# adapter.sh — Claude coding-agent adapter for Goldfish workers

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/coding_agent_boot.sh"

GOLDFISH_CODING_AGENT_MANAGED=true
GOLDFISH_CODING_AGENT_JSON_STREAM=true
GOLDFISH_CODING_AGENT_SESSION_RESUME=true

goldfish_coding_agent_launch() {
  local -a policy_args=()
  local -a resume_args=()
  local -a model_args=()

  if goldfish_coding_agent_is_dangerous; then
    policy_args+=(--permission-mode bypassPermissions)
  fi

  if goldfish_coding_agent_is_resume; then
    resume_args+=(--resume "$GOLDFISH_BOOT_RESUME_SESSION_ID")
  elif [[ -n "$GOLDFISH_BOOT_MODEL" ]]; then
    model_args+=(--model "$GOLDFISH_BOOT_MODEL")
  fi

  exec claude --print --output-format stream-json \
    ${model_args[@]+"${model_args[@]}"} \
    ${policy_args[@]+"${policy_args[@]}"} \
    ${resume_args[@]+"${resume_args[@]}"} \
    < "$GOLDFISH_BOOT_PROMPT_FILE"
}

goldfish_coding_agent_boot "$@"
