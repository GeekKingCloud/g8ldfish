#!/usr/bin/env bash
# adapter.sh — template for a project-specific g8ldfish coding-agent adapter
#
# Copy this folder to a new adapter name when a team needs a custom launcher.
# Keep CODING_AGENT_DEFAULT or CODING_AGENT_FOR_<DISCIPLINE> in .g8ldfish/config.env
# equal to the folder name. g8ldfish will set ORCHESTRATOR_PROMPT_FILE to the
# generated prompt file and expects this script to feed that prompt to the chosen
# coding-agent command.

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/coding_agent_boot.sh"

G8LDFISH_CODING_AGENT_MANAGED=false
G8LDFISH_CODING_AGENT_JSON_STREAM=false
G8LDFISH_CODING_AGENT_SESSION_RESUME=false
# Leave these false unless the launcher uses a documented, enforced read-only
# execution mode for reevaluate. A prompt instruction or clean-up routine is
# not containment and must not be attested as one.
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT=false
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT_KIND=none

g8ldfish_coding_agent_launch() {
  local prompt_file="$G8LDFISH_BOOT_PROMPT_FILE"

  cat <<'EOF' >&2
The custom coding-agent adapter is a template.

Edit adapters/coding_agents/custom/adapter.sh, or copy this folder to a new
adapter name and point CODING_AGENT_DEFAULT or CODING_AGENT_FOR_<DISCIPLINE> at
that folder in .g8ldfish/config.env.

The adapter must read ORCHESTRATOR_PROMPT_FILE and invoke exactly one coding
agent process for the current g8ldfish phase.

If your tool supports model selection, translate ORCHESTRATOR_CODING_AGENT_MODEL
into that tool's documented model flag only for fresh sessions. When
ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID is set, resume the existing session
without adding a model flag. Custom adapters must not invent a flag for tools
that do not support one.
EOF

# Example command shape:
# exec your-agent --non-interactive < "$prompt_file"

  exit 2
}

g8ldfish_coding_agent_boot "$@"
