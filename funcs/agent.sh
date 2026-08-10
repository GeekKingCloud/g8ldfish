#!/usr/bin/env bash
# agent.sh — shared worker capability, prompt, launcher, and pipeline helpers

: "${ORCHESTRATOR_DIR:=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# ── Agent modules ─────────────────────────────────────────────────────────────
# shellcheck source=funcs/agent/capabilities.sh
source "$ORCHESTRATOR_DIR/funcs/agent/capabilities.sh"
# shellcheck source=funcs/agent/contracts.sh
source "$ORCHESTRATOR_DIR/funcs/agent/contracts.sh"
# shellcheck source=funcs/agent/prompts.sh
source "$ORCHESTRATOR_DIR/funcs/agent/prompts.sh"
# shellcheck source=funcs/agent/launchers.sh
source "$ORCHESTRATOR_DIR/funcs/agent/launchers.sh"
# shellcheck source=funcs/agent/tasks.sh
source "$ORCHESTRATOR_DIR/funcs/agent/tasks.sh"
# shellcheck source=funcs/agent/pipeline.sh
source "$ORCHESTRATOR_DIR/funcs/agent/pipeline.sh"
