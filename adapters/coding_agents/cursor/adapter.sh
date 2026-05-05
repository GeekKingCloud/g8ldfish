#!/usr/bin/env bash
# adapter.sh — Cursor coding-agent adapter for Goldfish workers

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/coding_agent_boot.sh"

GOLDFISH_CODING_AGENT_MANAGED=true
GOLDFISH_CODING_AGENT_JSON_STREAM=true
GOLDFISH_CODING_AGENT_SESSION_RESUME=true

goldfish_coding_agent_launch() {
  local -a args=(--print --output-format stream-json)

  if goldfish_coding_agent_is_dangerous; then
    args+=(--force)
  fi

  if goldfish_coding_agent_is_resume; then
    args+=(--resume "$GOLDFISH_BOOT_RESUME_SESSION_ID")
    exec cursor-agent "${args[@]}"
  fi

  if [[ -n "$GOLDFISH_BOOT_MODEL" ]]; then
    args+=(--model "$GOLDFISH_BOOT_MODEL")
  fi

  exec cursor-agent "${args[@]}" < "$GOLDFISH_BOOT_PROMPT_FILE"
}

goldfish_coding_agent_boot "$@"
