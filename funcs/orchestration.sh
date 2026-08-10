#!/usr/bin/env bash
# orchestration.sh — orchestration summary, capability, and engine modules for g8ldfish

: "${ORCHESTRATOR_DIR:=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# ── Orchestration modules ─────────────────────────────────────────────────────
# shellcheck source=funcs/orchestration/summary.sh
source "$ORCHESTRATOR_DIR/funcs/orchestration/summary.sh"
# shellcheck source=funcs/orchestration/capabilities.sh
source "$ORCHESTRATOR_DIR/funcs/orchestration/capabilities.sh"
# shellcheck source=funcs/orchestration/capability_preflight.sh
source "$ORCHESTRATOR_DIR/funcs/orchestration/capability_preflight.sh"
# shellcheck source=funcs/orchestration/engine.sh
source "$ORCHESTRATOR_DIR/funcs/orchestration/engine.sh"
