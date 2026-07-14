#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

run_config_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    COMMAND="$command" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      eval "$COMMAND"
    '
}

@test "_set_config_value updates existing keys and appends new ones" {
  run_config_helper '
    _set_config_value "BASE_BRANCH" "release"
    _set_config_value "NEW_FLAG" "enabled"
    cat "$(_config_file)"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"BASE_BRANCH=release"* ]]
  [[ "$output" == *"NEW_FLAG=enabled"* ]]
}

@test "_export_git_safe_directories scopes git trust without wildcard" {
  mkdir -p "$TEST_ROOT/project" "$TEST_ROOT/worktree" "$TEST_ROOT/run"

  run_config_helper '
    export GIT_CONFIG_COUNT=3
    export GIT_CONFIG_KEY_0=safe.directory
    export GIT_CONFIG_VALUE_0="*"
    export GIT_CONFIG_KEY_1=core.editor
    export GIT_CONFIG_VALUE_1=vim
    export GIT_CONFIG_KEY_2=safe.directory
    export GIT_CONFIG_VALUE_2="$TEST_ROOT/stale"
    _export_git_safe_directories "$TEST_ROOT/project" "$TEST_ROOT/worktree" "$TEST_ROOT/run" "$TEST_ROOT/project" "$TEST_ROOT/missing"
    printf "count=%s\n" "${GIT_CONFIG_COUNT:-unset}"
    env | grep "^GIT_CONFIG_\\(KEY\\|VALUE\\)_" | sort
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"count=3"* ]]
  [[ "$output" == *"GIT_CONFIG_VALUE_0=$TEST_ROOT/project"* ]]
  [[ "$output" == *"GIT_CONFIG_VALUE_1=$TEST_ROOT/worktree"* ]]
  [[ "$output" == *"GIT_CONFIG_VALUE_2=$TEST_ROOT/run"* ]]
  [[ "$output" != *"GIT_CONFIG_VALUE_0=*"* ]]
  [[ "$output" != *"core.editor"* ]]
  [[ "$output" != *"$TEST_ROOT/stale"* ]]
}

@test "_validate_coding_agent rejects command strings" {
  run_config_helper '_validate_coding_agent "agent-tool --flag"'
  [ "$status" -eq 1 ]
  [[ "$output" == *"CODING_AGENT_DEFAULT must be a coding agent adapter name, not a command string."* ]]
}

@test "_validate_adapter rejects command strings and paths" {
  run_config_helper '_validate_adapter "atoshell --flag"'
  [ "$status" -eq 1 ]
  [[ "$output" == *"ADAPTER must be a ticket-manager adapter name"* ]]

  run_config_helper '_validate_adapter "../atoshell"'
  [ "$status" -eq 1 ]
  [[ "$output" == *"ADAPTER must be a ticket-manager adapter name"* ]]
}

@test "_ensure_config syncs missing defaults from config_vars" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=
BASE_BRANCH=main
CODING_AGENT_FOR_FRONTEND=stub
CODING_AGENT_MODEL_FOR_FRONTEND=frontend-model
EOF

  run_config_helper 'cat "$(_config_file)"'
  [ "$status" -eq 0 ]
  [[ "$output" == *"ADAPTER="* ]]
  [[ "$output" == *"# ── Adapters"* ]]
  [[ "$output" == *"# Ticket-manager adapter folder name."* ]]
  [[ "$output" == *"BASE_BRANCH=main"* ]]
  [[ "$output" == *"G8LDFISH_BRANCH=g8ldfish"* ]]
  [[ "$output" == *"CODING_AGENT_DEFAULT="* ]]
  [[ "$output" == *"CODING_AGENT_MODEL_DEFAULT="* ]]
  [[ "$output" == *"ORCHESTRATOR_CODING_AGENT_DEFAULT="* ]]
  [[ "$output" == *"ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT="* ]]
  [[ "$output" == *'TIMEZONE="UTC"'* ]]
  [[ "$output" == *"VERBOSE_OUTPUT=false"* ]]
  [[ "$output" == *"VERIFY_CMD_TIMEOUT=300"* ]]
  [[ "$output" == *"WORKER_TIMEOUT_FAIL_BUFFER=300"* ]]
  [[ "$output" == *"VERIFICATION_LEVEL=medium"* ]]
  [[ "$output" == *"SYNTHESIS_TIMEOUT=300"* ]]
  [[ "$output" == *"QUALITY_REVIEW_TIMEOUT=600"* ]]
  [[ "$output" == *"REEVALUATION_MAX_ATTEMPTS=3"* ]]
  [[ "$output" == *"REEVALUATION_TIMEOUT_ATTEMPT_2=420"* ]]
  [[ "$output" == *"# ── Discipline routing"* ]]
  [[ "$output" == *"CODING_AGENT_FOR_FRONTEND=stub"* ]]
  [[ "$output" == *"CODING_AGENT_MODEL_FOR_FRONTEND=frontend-model"* ]]
  [[ "$output" != *"Added by g8ldfish update"* ]]
  [[ "$output" != *"#!/usr/bin/env bash"* ]]
  [[ "$output" != *"Project config default values"* ]]
}

@test "coding-agent discipline routing uses exact normalized discipline words" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_DEFAULT=base-model
CODING_AGENT_FOR_FRONTEND=stub
CODING_AGENT_MODEL_FOR_FRONTEND=frontend-model
EOF
  cat > "$TEST_ROOT/frontend.json" <<'JSON'
{"id":"1","title":"frontend","disciplines":["Frontend"]}
JSON
  cat > "$TEST_ROOT/ui.json" <<'JSON'
{"id":"2","title":"ui","disciplines":["UI"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/frontend.json"
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ui.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p' | jq -r '.model')" = "frontend-model" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p' | jq -r '.model')" = "base-model" ]
}

@test "coding-agent model-only discipline route keeps default adapter" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_FOR_FRONTEND=frontend-model
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"frontend","disciplines":["Frontend"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.adapter')" = "stub" ]
  [ "$(printf '%s\n' "$output" | jq -r '.model')" = "frontend-model" ]
  [ "$(printf '%s\n' "$output" | jq -r '.matched_disciplines[0].model_config_key')" = "CODING_AGENT_MODEL_FOR_FRONTEND" ]
}

@test "orchestrator coding-agent route can override default adapter and model" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt"
  cp "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_DEFAULT=base-model
ORCHESTRATOR_CODING_AGENT_DEFAULT=alt
ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT=orchestrator-model
EOF

  run_config_helper '
    _load_config
    _load_orchestrator_coding_agent
    printf "%s:%s\n" "$ORCHESTRATOR_CODING_AGENT" "$ORCHESTRATOR_CODING_AGENT_MODEL"
    printf "%s\n" "$ORCHESTRATOR_CODING_AGENT_SELECTION_JSON"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = "alt:orchestrator-model" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p' | jq -r '.agent_source')" = "ORCHESTRATOR_CODING_AGENT_DEFAULT" ]
}

@test "orchestrator model override can keep default adapter" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_DEFAULT=base-model
ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT=orchestrator-model
EOF

  run_config_helper '
    _load_config
    _load_orchestrator_coding_agent
    printf "%s:%s\n" "$ORCHESTRATOR_CODING_AGENT" "$ORCHESTRATOR_CODING_AGENT_MODEL"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "stub:orchestrator-model" ]
}

@test "coding-agent discipline routes require a default fallback" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_FOR_FRONTEND=stub
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"frontend","disciplines":["Frontend"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *"Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers."* ]]
}

@test "coding-agent adapter route without model does not inherit default model" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt"
  cp "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_DEFAULT=base-model
CODING_AGENT_FOR_FRONTEND=alt
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"frontend","disciplines":["Frontend"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.adapter')" = "alt" ]
  [ -z "$(printf '%s\n' "$output" | jq -r '.model')" ]
}

@test "coding-agent discipline routing rejects conflicting explicit routes" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt"
  cp "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_FOR_FRONTEND=stub
CODING_AGENT_FOR_RESEARCH=alt
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"mixed","disciplines":["Frontend","Research"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *"conflicting coding-agent discipline routes"* ]]
}

@test "coding-agent discipline routing rejects cross-discipline adapter model pairing" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt"
  cp "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_FOR_FRONTEND=alt
CODING_AGENT_MODEL_FOR_RESEARCH=gpt-5
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"mixed","disciplines":["Frontend","Research"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *"conflicting coding-agent adapter/model discipline routes"* ]]
}

@test "coding-agent discipline routing allows model from another discipline routed to same adapter" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt"
  cp "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/alt/adapter.sh"
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_FOR_FRONTEND=alt
CODING_AGENT_FOR_DOCS=alt
CODING_AGENT_MODEL_FOR_DOCS=doc-model
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"mixed","disciplines":["Frontend","Docs"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.adapter')" = "alt" ]
  [ "$(printf '%s\n' "$output" | jq -r '.model')" = "doc-model" ]
}

@test "coding-agent model routing rejects command strings" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_FOR_FRONTEND='model --flag'
EOF

  run_config_helper '_load_config'
  [ "$status" -eq 1 ]
  [[ "$output" == *"CODING_AGENT_MODEL_FOR_FRONTEND must be a coding-agent model name, not a command string."* ]]
}

@test "coding-agent default model rejects command strings" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_DEFAULT='model --flag'
EOF

  run_config_helper '_load_config'
  [ "$status" -eq 1 ]
  [[ "$output" == *"CODING_AGENT_MODEL_DEFAULT must be a coding-agent model name, not a command string."* ]]
}

@test "coding-agent discipline routing rejects conflicting model routes on same adapter" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_MODEL_FOR_FRONTEND=sonnet
CODING_AGENT_MODEL_FOR_RESEARCH=gpt-5
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"mixed","disciplines":["Frontend","Research"]}
JSON

  run_config_helper '
    _load_config
    _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *"conflicting coding-agent model discipline routes"* ]]
}

@test "coding-agent discipline routing rejects missing adapter folders" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_FOR_FRONTEND=missing-agent
EOF

  run_config_helper '_load_config'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unsupported coding agent 'missing-agent'"* ]]
}

@test "coding-agent discipline routing rejects adapter folders without executable runners" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/broken"
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_FOR_FRONTEND=broken
EOF

  run_config_helper '_load_config'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Coding agent 'broken' is missing executable"* ]]
}

@test "coding-agent discipline routing rejects command-string adapter routes" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
CODING_AGENT_FOR_FRONTEND='agent --flag'
EOF

  run_config_helper '_load_config'
  [ "$status" -eq 1 ]
  [[ "$output" == *"CODING_AGENT_FOR_FRONTEND must be a coding agent adapter name, not a command string."* ]]
}

@test "coding-agent discipline routing ignores ambient route environment" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
EOF
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"1","title":"frontend","disciplines":["Frontend"]}
JSON

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    CODING_AGENT_MODEL_DEFAULT=ambient-model \
    CODING_AGENT_FOR_FRONTEND=missing-agent \
    CODING_AGENT_MODEL_FOR_FRONTEND=ambient-model \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      _coding_agent_selection_for_ticket_json "$TEST_ROOT/ticket.json"
    '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.adapter')" = "stub" ]
  [ -z "$(printf '%s\n' "$output" | jq -r '.model')" ]
}

@test "_config_template renders the designed example config from defaults" {
  run_config_helper '_config_template'
  [ "$status" -eq 0 ]
  [[ "$output" == *"# .g8ldfish/config.env - g8ldfish project configuration"* ]]
  [[ "$output" == *"# Packaged folders: atoshell, clickup, github-projects, jira"* ]]
  [[ "$output" == *"# Packaged folders: claude, codex, cursor, custom"* ]]
  [[ "$output" == *"CODING_AGENT_DEFAULT="* ]]
  [[ "$output" == *"CODING_AGENT_MODEL_DEFAULT="* ]]
  [[ "$output" == *"ORCHESTRATOR_CODING_AGENT_DEFAULT="* ]]
  [[ "$output" == *"ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT="* ]]
  [[ "$output" == *"run-level g8ldfish tasks"* ]]
  [[ "$output" == *"Resumed sessions keep their"* ]]
  [[ "$output" == *"CODING_AGENT_FOR_FRONTEND=claude"* ]]
  [[ "$output" == *"CODING_AGENT_MODEL_FOR_FRONTEND=sonnet"* ]]
  [[ "$output" == *"CODING_AGENT_FOR_RESEARCH=codex"* ]]
  [[ "$output" == *"CODING_AGENT_MODEL_FOR_RESEARCH=gpt-5.2"* ]]
  [[ "$output" == *'"Frontend" matches CODING_AGENT_FOR_FRONTEND, but "UI" does not.'* ]]
  [[ "$output" == *"BASE_BRANCH=dev"* ]]
  [[ "$output" == *"G8LDFISH_BRANCH=g8ldfish"* ]]
  [[ "$output" == *'TIMEZONE="UTC"'* ]]
  [[ "$output" == *"VERBOSE_OUTPUT=false"* ]]
  [[ "$output" == *"VERIFY_CMD_TIMEOUT=300"* ]]
  [[ "$output" == *"WORKER_TIMEOUT_FAIL_BUFFER=300"* ]]
  [[ "$output" == *"VERIFICATION_LEVEL=medium"* ]]
  [[ "$output" == *"REEVALUATION_TIMEOUT_ATTEMPT_3=600"* ]]
}

@test "_load_config normalizes and rejects verification levels" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
BASE_BRANCH=main
CODING_AGENT_DEFAULT=stub
VERIFICATION_LEVEL=HEAVY
EOF

  run_config_helper '
    _load_config
    printf "verification=%s\n" "$VERIFICATION_LEVEL"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"verification=heavy"* ]]

  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
BASE_BRANCH=main
CODING_AGENT_DEFAULT=stub
VERIFICATION_LEVEL=heroic
EOF
  run_config_helper '_load_config'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid VERIFICATION_LEVEL: heroic. Use low, medium, or heavy."* ]]
}

@test ".g8ldfish.example config stays aligned with generated template" {
  run_config_helper 'diff -u "$ORCHESTRATOR_REPO/.g8ldfish.example/config.env" <(_config_template)'
  [ "$status" -eq 0 ]
}

@test "_load_config exposes canonical timeout settings" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
BASE_BRANCH=main
BASE_REMOTE=origin
G8LDFISH_BRANCH=g8ldfish-work
TIMEZONE=MEXICO
VERIFY_CMD=true
CODING_AGENT_DEFAULT=stub
WORKER_WRAPUP_TIMEOUT=7
WORKER_TIMEOUT_FAIL_BUFFER=11
VERIFY_CMD_TIMEOUT=8
ADAPTER_TIMEOUT=9
SYNTHESIS_TIMEOUT=10
QUALITY_REVIEW_TIMEOUT=12
VERBOSE_OUTPUT=true
EOF

  run_config_helper '
    _load_config
    printf "wrap=%s\nbuffer=%s\ng8ldfish_branch=%s\ntimezone=%s\nverify_cmd=%s\nadapter=%s\nsynthesis=%s\nquality_review=%s\nverbose=%s\n" "$WORKER_WRAPUP_TIMEOUT" "$WORKER_TIMEOUT_FAIL_BUFFER" "$G8LDFISH_BRANCH" "$TIMEZONE" "$VERIFY_CMD_TIMEOUT" "$ADAPTER_TIMEOUT" "$SYNTHESIS_TIMEOUT" "$QUALITY_REVIEW_TIMEOUT" "$VERBOSE_OUTPUT"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrap=7"* ]]
  [[ "$output" == *"buffer=11"* ]]
  [[ "$output" == *"g8ldfish_branch=g8ldfish-work"* ]]
  [[ "$output" == *"timezone=MEXICO"* ]]
  [[ "$output" == *"verify_cmd=8"* ]]
  [[ "$output" == *"adapter=9"* ]]
  [[ "$output" == *"synthesis=10"* ]]
  [[ "$output" == *"quality_review=12"* ]]
  [[ "$output" == *"verbose=true"* ]]
}

@test "_load_config rejects an integration branch prefix that lifecycle recovery cannot resume" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
BASE_BRANCH=main
G8LDFISH_BRANCH=team/g8ldfish
CODING_AGENT_DEFAULT=stub
EOF

  run_config_helper '_load_config'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid G8LDFISH_BRANCH: team/g8ldfish. Use a slash-free branch prefix"* ]]
}

@test "_load_config rejects unsafe shell syntax in known config keys without executing it" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
BASE_BRANCH=main
BASE_REMOTE=origin
G8LDFISH_BRANCH=g8ldfish
TIMEZONE=UTC
VERIFY_CMD=$(printf pwned > should-not-exist)
CODING_AGENT_DEFAULT=stub
WORKER_WRAPUP_TIMEOUT=7
EOF

  run_config_helper '
    _load_config
    printf "pwned=%s\n" "$(test -e should-not-exist && printf yes || printf no)"
  '

  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid config value for VERIFY_CMD"* ]]
  [ ! -e "$PROJECT_ROOT/should-not-exist" ]
}

@test "_load_config rejects unsafe adapter paths" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=../stub
CODING_AGENT_DEFAULT=stub
EOF

  run_config_helper '_load_config'

  [ "$status" -eq 1 ]
  [[ "$output" == *"ADAPTER must be a ticket-manager adapter name"* ]]
}

@test "adapter runtime config rejects undocumented keys without executing them" {
  mkdir -p "$CONFIG_ROOT/internal/adapters/ticket_managers"
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/config.env" <<'EOF'
# Stub adapter runtime config
STUB_TOKEN=""
EOF
  cat > "$CONFIG_ROOT/internal/adapters/ticket_managers/stub.env" <<'EOF'
STUB_TOKEN="abc123"
STUB_UNDOCUMENTED="ignored"
STUB_ATTACK=$(printf pwned > adapter-pwned)
EOF

  run_config_helper '
    _load_config
    printf "token=%s\nundocumented=%s\nattack=%s\npwned=%s\n" "${STUB_TOKEN:-}" "${STUB_UNDOCUMENTED:-}" "${STUB_ATTACK:-}" "$(test -e adapter-pwned && printf yes || printf no)"
  '

  [ "$status" -eq 1 ]
  [[ "$output" == *"Unsupported config key STUB_UNDOCUMENTED"* ]]
  [ ! -e "$PROJECT_ROOT/adapter-pwned" ]
}

@test "_load_config rejects unsupported project config keys" {
  cat > "$CONFIG_FILE" <<'EOF'
ADAPTER=stub
CODING_AGENT_DEFAULT=stub
GIT_REMOTE=upstream
EOF

  run_config_helper '_load_config'

  [ "$status" -eq 1 ]
  [[ "$output" == *"Unsupported config key GIT_REMOTE"* ]]
  grep -q '^GIT_REMOTE=upstream$' "$CONFIG_FILE"
  [ -z "$(find "$CONFIG_ROOT" -maxdepth 1 -type f \( -name 'config.env.tmp.*' -o -name 'config.env.dynamic.*' \) -print)" ]
}

@test "adapter runtime config rejects unsafe syntax in documented keys" {
  mkdir -p "$CONFIG_ROOT/internal/adapters/ticket_managers"
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/config.env" <<'EOF'
STUB_TOKEN=""
EOF
  cat > "$CONFIG_ROOT/internal/adapters/ticket_managers/stub.env" <<'EOF'
STUB_TOKEN=$(printf pwned > adapter-pwned)
EOF

  run_config_helper '_load_config'

  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid config value for STUB_TOKEN"* ]]
  [ ! -e "$PROJECT_ROOT/adapter-pwned" ]
}

@test "_timestamp defaults to UTC zulu timestamps" {
  run_config_helper '
    TIMEZONE=UTC
    _timestamp
  '
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

@test "_timestamp supports the Mexico timezone alias" {
  run_config_helper '
    TIMEZONE=MEXICO
    _timestamp
  '
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}-06:00$ ]]
}
