#!/usr/bin/env bash
# adapter.sh — Cursor coding-agent adapter for g8ldfish workers

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/coding_agent_boot.sh"

G8LDFISH_CODING_AGENT_MANAGED=true
G8LDFISH_CODING_AGENT_JSON_STREAM=true
G8LDFISH_CODING_AGENT_SESSION_RESUME=true
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT=false
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT_KIND=none

g8ldfish_coding_agent_launch() {
  local -a args=(--print --output-format stream-json)

  if g8ldfish_coding_agent_is_dangerous; then
    args+=(--force)
  fi

  if g8ldfish_coding_agent_is_resume; then
    args+=(--resume "$G8LDFISH_BOOT_RESUME_SESSION_ID")
    exec cursor-agent "${args[@]}"
  fi

  if [[ -n "$G8LDFISH_BOOT_MODEL" ]]; then
    args+=(--model "$G8LDFISH_BOOT_MODEL")
  fi

  exec cursor-agent "${args[@]}" < "$G8LDFISH_BOOT_PROMPT_FILE"
}

g8ldfish_coding_agent_boot "$@"
