#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  export RUN_ID=410
  export RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
  mkdir -p "$RUN_DIR"
}

teardown() {
  teardown_test_repo
}

run_capability_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    RUN_ID="$RUN_ID" \
    RUN_DIR="$RUN_DIR" \
    COMMAND="$command" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export RUN_ID RUN_DIR
      eval "$COMMAND"
    '
}

@test "_normalize_runtime_name maps common runtime aliases" {
  run_capability_helper "
    printf 'linux=%s\n' \"\$(_normalize_runtime_name 'GNU/Linux')\"
    printf 'mac=%s\n' \"\$(_normalize_runtime_name 'Darwin')\"
    printf 'win=%s\n' \"\$(_normalize_runtime_name 'MSYS_NT-10.0')\"
    printf 'web=%s\n' \"\$(_normalize_runtime_name 'web')\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"linux=linux"* ]]
  [[ "$output" == *"mac=macos"* ]]
  [[ "$output" == *"win=windows"* ]]
  [[ "$output" == *"web=browser"* ]]
}

@test "_available_proof_runtimes_json merges the host runtime with unique grants" {
  cat > "$RUN_DIR/runtime-capabilities.json" <<'JSON'
["browser","browser","device"]
JSON

  run_capability_helper '
    printf "host=%s\n" "$(_current_host_runtime)"
    printf "%s\n" "$(_available_proof_runtimes_json)"
  '
  [ "$status" -eq 0 ]

  local host_runtime runtimes_json
  host_runtime="$(printf "%s\n" "$output" | sed -n '1s/^host=//p')"
  runtimes_json="$(printf "%s\n" "$output" | sed -n '2p')"

  [ "$(printf "%s\n" "$runtimes_json" | jq -r --arg runtime "$host_runtime" 'index($runtime) != null')" = "true" ]
  [ "$(printf "%s\n" "$runtimes_json" | jq -r 'index("browser") != null')" = "true" ]
  [ "$(printf "%s\n" "$runtimes_json" | jq -r 'index("device") != null')" = "true" ]
  [ "$(printf "%s\n" "$runtimes_json" | jq '[.[] | select(. == "browser")] | length')" -eq 1 ]
}

@test "_available_proof_runtimes_json reads object-shaped runtime capability matrices" {
  cat > "$RUN_DIR/runtime-capabilities.json" <<'JSON'
{"schema_version":"1","grants":["browser","device","device"],"capabilities":[]}
JSON

  run_capability_helper '_available_proof_runtimes_json'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r 'index("browser") != null')" = "true" ]
  [ "$(printf "%s\n" "$output" | jq -r 'index("device") != null')" = "true" ]
  [ "$(printf "%s\n" "$output" | jq '[.[] | select(. == "device")] | length')" -eq 1 ]
}

@test "_available_proof_runtimes_json merges root and run-scoped grants" {
  cat > "$ORCHESTRATOR_ROOT/runtime-capabilities.json" <<'JSON'
{"schema_version":"1","grants":["browser"],"capabilities":[]}
JSON
  cat > "$RUN_DIR/runtime-capabilities.json" <<'JSON'
["device"]
JSON

  run_capability_helper '_available_proof_runtimes_json'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r 'index("browser") != null')" = "true" ]
  [ "$(printf "%s\n" "$output" | jq -r 'index("device") != null')" = "true" ]
}

@test "capability preflight blocks missing engine runtimes before execution" {
  run_capability_helper '
    tickets_json="$(jq -nc '"'"'[{id:"1",title:"Build Unreal game",description:"Create an Unreal Engine prototype.",status:"Ready",priority:"P1",size:"M"}]'"'"')"
    pending_json="$(jq -nc '"'"'["1"]'"'"')"
    preflight="$(_run_capability_preflight_json "$tickets_json" "$pending_json")"
    printf "%s\n" "$preflight"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.decision.status')" = "blocked" ]
  [ "$(printf "%s\n" "$output" | jq -r '.capabilities[] | select(.id == "unreal_engine") | .status')" = "missing" ]
  [ -f "$ORCHESTRATOR_ROOT/runtime-capabilities.json" ]
  [ "$(jq -r '.decision.status' "$ORCHESTRATOR_ROOT/runtime-capabilities.json")" = "blocked" ]
}

@test "capability preflight marks missing target proof runtime as pending proof" {
  run_capability_helper '
    missing_runtime="xr-headset"
    tickets_json="$(jq -nc --arg runtime "$missing_runtime" '"'"'[{id:"2",title:"Manual target proof",description:("## Verification Contract\n\n- Completion Mode: target_runtime_required\n- Target Runtime: " + $runtime),status:"Ready",priority:"P1",size:"S"}]'"'"')"
    pending_json="$(jq -nc '"'"'["2"]'"'"')"
    preflight="$(_run_capability_preflight_json "$tickets_json" "$pending_json")"
    printf "%s\n" "$preflight"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.decision.status')" = "ready_with_pending_target_proof" ]
  [ "$(printf "%s\n" "$output" | jq -r '.capabilities[] | select(.id == "target_runtime_xr-headset") | .status')" = "target_runtime_unavailable" ]
}

@test "_ticket_effective_execution_mode honors dangerous ticket grants" {
  cat > "$RUN_DIR/policy-grants.json" <<'JSON'
{"dangerous_tickets":["12"]}
JSON

  run_capability_helper "
    printf 'granted=%s\n' \"\$(_ticket_effective_execution_mode '12')\"
    printf 'default=%s\n' \"\$(_ticket_effective_execution_mode '13')\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"granted=dangerous"* ]]
  [[ "$output" == *"default=approval-aware"* ]]
}

@test "_bootstrap_worker_context_json creates ticket-scoped temp and request directories" {
  cat > "$RUN_DIR/policy-grants.json" <<'JSON'
{"dangerous_tickets":["21"]}
JSON

  run_capability_helper '_bootstrap_worker_context_json "$PROJECT_ROOT" "21" "3"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "ready" ]
  [ "$(printf "%s\n" "$output" | jq -r '.execution_mode')" = "dangerous" ]
  [[ "$(printf "%s\n" "$output" | jq -r '.request_dir')" == */requests/inbox/21.attempt-3 ]]
  [[ "$(printf "%s\n" "$output" | jq -r '.temp_root')" == */runs/410/tmp/21 ]]
  [ -d "$(printf "%s\n" "$output" | jq -r '.temp_root')" ]
  [ -d "$(printf "%s\n" "$output" | jq -r '.request_dir')" ]
}
