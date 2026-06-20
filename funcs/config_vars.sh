# g8ldfish default project config values. This is sourced as inert assignment data
# by config helpers and intentionally has no shebang or executable logic.
#
# Keep this file declarative: no command substitution, host-specific launchers,
# or hidden override behavior belongs in tracked config defaults.

# ── Project Defaults ──────────────────────────────────────────────────────────
ADAPTER=
CODING_AGENT_DEFAULT=
CODING_AGENT_MODEL_DEFAULT=
ORCHESTRATOR_CODING_AGENT_DEFAULT=
ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT=
BASE_BRANCH=dev
BASE_REMOTE=origin
G8LDFISH_BRANCH=g8ldfish
TIMEZONE="UTC"
VERIFY_CMD="true"
WORKER_TIMEOUT_XS=300
WORKER_TIMEOUT_S=600
WORKER_TIMEOUT_M=1200
WORKER_TIMEOUT_L=1800
WORKER_TIMEOUT_XL=2700
WORKER_TIMEOUT_FAIL_BUFFER=300
WORKER_WRAPUP_TIMEOUT=120
MAX_FAILURES=3
QUALITY_PROFILE=balanced
ENABLE_INDEPENDENT_VERIFY=0
VERIFY_CMD_TIMEOUT=300
ADAPTER_TIMEOUT=300
SYNTHESIS_TIMEOUT=300
