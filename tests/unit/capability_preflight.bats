#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_temp_test_root
}

teardown() {
  teardown_temp_test_root
}

@test "available proof runtimes include browser when a browser command is on PATH" {
  setup_mock_command_path
  write_mock_command chrome <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_ROOT="$TEST_ROOT/orchestrator" \
    RUN_DIR="$TEST_ROOT/orchestrator/runs/001" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    "$(test_bash)" -c '
      set -euo pipefail
      mkdir -p "$RUN_DIR"
      source "$ORCHESTRATOR_REPO/funcs/agent/capabilities.sh"
      _available_proof_runtimes_json
    '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'index("browser") != null')" = "true" ]
}

@test "capability preflight marks browser target runtime available when browser proof is possible" {
  setup_mock_command_path
  write_mock_command chrome <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
  tickets_file="$TEST_ROOT/tickets.json"
  cat > "$tickets_file" <<'JSON'
[
  {
    "id": "1",
    "title": "Browser proof",
    "description": "## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: browser\n- Required Proof:\n  - Prove the app in a real browser.",
    "status": "Ready",
    "disciplines": ["Frontend"]
  }
]
JSON
  pending_json='["1"]'

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_ROOT="$TEST_ROOT/orchestrator" \
    RUN_DIR="$TEST_ROOT/orchestrator/runs/001" \
    TICKETS_FILE="$tickets_file" \
    PENDING_JSON="$pending_json" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    "$(test_bash)" -c '
      set -euo pipefail
      mkdir -p "$RUN_DIR"
      source "$ORCHESTRATOR_REPO/funcs/agent/capabilities.sh"
      source "$ORCHESTRATOR_REPO/funcs/orchestration/capability_preflight.sh"
      tickets_json="$(cat "$TICKETS_FILE")"
      requirements="$(_capability_preflight_inferred_requirements_json "$tickets_json" "$PENDING_JSON" "")"
      _capability_preflight_probe_requirements_json "$requirements"
    '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[] | select(.id == "target_runtime_browser") | .status')" = "available" ]
}

@test "capability preflight handles large selected ticket queues without argv overflow" {
  tickets_file="$TEST_ROOT/tickets.json"
  {
    printf '['
    for ((i = 1; i <= 220; i++)); do
      [[ "$i" -eq 1 ]] || printf ','
      printf '{"id":"%s","title":"Large ticket %s","description":"' "$i" "$i"
      printf 'npm tooling and browser proof. %.0s' {1..200}
      printf '","status":"Ready","disciplines":["Frontend"]}'
    done
    printf ']\n'
  } > "$tickets_file"
  pending_json="$(jq -c '[.[].id | tostring]' "$tickets_file")"

  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" TICKETS_FILE="$tickets_file" PENDING_JSON="$pending_json" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/orchestration/capability_preflight.sh"
    tickets_json="$(cat "$TICKETS_FILE")"
    selected="$(_capability_preflight_selected_tickets_json "$tickets_json" "$PENDING_JSON")"
    requirements="$(_capability_preflight_inferred_requirements_json "$tickets_json" "$PENDING_JSON" "")"
    selected_file="$(mktemp)"
    requirements_file="$(mktemp)"
    printf "%s\n" "$selected" > "$selected_file"
    printf "%s\n" "$requirements" > "$requirements_file"
    jq -nc --slurpfile selected "$selected_file" --slurpfile requirements "$requirements_file" \
      "{selected_count:(\$selected[0] | length), requirement_ids:(\$requirements[0] | map(.id) | unique)}"
    rm -f "$selected_file" "$requirements_file"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.selected_count')" = "220" ]
  [ "$(printf '%s\n' "$output" | jq -r '.requirement_ids | index("node_js") != null')" = "true" ]
}

@test "global capability blockers keep the complete selected cohort blocked after ticket aggregation" {
  tickets_file="$TEST_ROOT/tickets.json"
  cat > "$tickets_file" <<'JSON'
[
  {"id":"1","title":"Unreal implementation","description":"Build the Unreal scene.","status":"Ready","disciplines":["Game"]},
  {"id":"2","title":"Write release notes","description":"Document the selected release.","status":"Ready","disciplines":["Docs"]}
]
JSON

  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" TICKETS_FILE="$tickets_file" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/orchestration/capability_preflight.sh"
    requirements="$(_capability_preflight_inferred_requirements_json "$(cat "$TICKETS_FILE")" "[\"1\",\"2\"]" "The product spec requires Unreal Engine.")"
    preflight="$(printf "%s\n" "$requirements" | jq -c ". as \$capabilities | {pending_ticket_ids:[\"1\",\"2\"],capabilities:(\$capabilities | map(. + {status:\"missing\"}))}")"
    jq -nc \
      --argjson requirements "$requirements" \
      --argjson blocked "$(_capability_preflight_blocked_ticket_ids_json "$preflight")" \
      "{global_scope:(\$requirements[] | select(.id == \"unreal_engine\") | .global_scope),blocked:\$blocked}"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.global_scope')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.blocked | join(",")')" = "1,2" ]
}
