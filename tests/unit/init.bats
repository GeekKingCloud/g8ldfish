#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  export TEST_ROOT="$(mktemp -d)"
  export PROJECT_ROOT="$TEST_ROOT/project"
  export G8LDFISH_ROOT="$PROJECT_ROOT/.g8ldfish"
  export CONFIG_ROOT="$G8LDFISH_ROOT"
  export CONFIG_FILE="$G8LDFISH_ROOT/config.env"
  export ORCHESTRATOR_ROOT="$G8LDFISH_ROOT/internal/orchestrator"
  export WORKER_ROOT="$G8LDFISH_ROOT/internal/worker"
  mkdir -p "$PROJECT_ROOT"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

@test "init creates g8ldfish runtime state" {
  cd "$PROJECT_ROOT"

  run bash "$ORCHESTRATOR_REPO/init.sh"
  [ "$status" -eq 0 ]
  [ -f "$CONFIG_FILE" ]
  [[ "$output" == *"g8ldfish run --scan"*"--spec"* ]]
  [[ "$output" != *'edit .g8ldfish/project_context.md'* ]]
  [ -f "$CONFIG_ROOT/project_context.md" ]
  [ -f "$CONFIG_ROOT/project-context/references.json" ]
  [ -f "$CONFIG_ROOT/spec/spec.md" ]
  [ -f "$CONFIG_ROOT/spec/references.json" ]
  [ -f "$CONFIG_ROOT/changelog.md" ]
  [ ! -f "$CONFIG_ROOT/RESEARCH.md" ]
  [ ! -f "$CONFIG_ROOT/lessons_learned.md" ]
  [ -f "$WORKER_ROOT/research/summary.md" ]
  [ -f "$WORKER_ROOT/lessons_learned.md" ]
  [ -d "$ORCHESTRATOR_ROOT/runtime/processes" ]
  [ -d "$WORKER_ROOT/temp" ]
  [ ! -d "$CONFIG_ROOT/adapters" ]
  [ ! -f "$CONFIG_ROOT/backlog.json" ]
  grep -q '^ADAPTER=$' "$CONFIG_FILE"
  grep -q '^BASE_BRANCH=dev$' "$CONFIG_FILE"
  grep -q '^BASE_REMOTE=origin$' "$CONFIG_FILE"
  grep -q '^G8LDFISH_BRANCH=g8ldfish$' "$CONFIG_FILE"
  grep -q '^TIMEZONE="UTC"$' "$CONFIG_FILE"
  grep -q '^VERBOSE_OUTPUT=false$' "$CONFIG_FILE"
  grep -q '^CODING_AGENT_DEFAULT=$' "$CONFIG_FILE"
  grep -q '^CODING_AGENT_MODEL_DEFAULT=$' "$CONFIG_FILE"
  grep -q '^WORKER_TIMEOUT_XS=300$' "$CONFIG_FILE"
  grep -q '^WORKER_TIMEOUT_S=600$' "$CONFIG_FILE"
  grep -q '^WORKER_TIMEOUT_M=1200$' "$CONFIG_FILE"
  grep -q '^WORKER_TIMEOUT_L=1800$' "$CONFIG_FILE"
  grep -q '^WORKER_TIMEOUT_XL=2700$' "$CONFIG_FILE"
  grep -q '^QUALITY_REVIEW_TIMEOUT=600$' "$CONFIG_FILE"
  grep -q '^REEVALUATION_MAX_ATTEMPTS=3$' "$CONFIG_FILE"
  grep -q '^REEVALUATION_TIMEOUT_ATTEMPT_2=420$' "$CONFIG_FILE"
}

@test "init --help prints usage without creating project state" {
  cd "$PROJECT_ROOT"

  run bash "$ORCHESTRATOR_REPO/init.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"g8ldfish init"* ]]
  [[ "$output" == *"Aliases: spawn, boot"* ]]
  [[ ! -f "$CONFIG_FILE" ]]
}

@test "init rejects unknown options and arguments" {
  cd "$PROJECT_ROOT"

  run bash "$ORCHESTRATOR_REPO/init.sh" --json
  [ "$status" -eq 1 ]
  [[ "$output" == *'Error: unknown option "--json".'* ]]
  [[ ! -f "$CONFIG_FILE" ]]

  run bash "$ORCHESTRATOR_REPO/init.sh" ignored
  [ "$status" -eq 1 ]
  [[ "$output" == *'Error: unexpected argument "ignored".'* ]]
  [[ ! -f "$CONFIG_FILE" ]]
}
