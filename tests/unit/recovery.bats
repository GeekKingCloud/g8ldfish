#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  export RUN_ID=440
  export RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
  export INTEGRATION_DIR="$PROJECT_ROOT"
  mkdir -p "$RUN_DIR"
}

teardown() {
  teardown_test_repo
}

run_recovery_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    RUN_ID="$RUN_ID" \
    RUN_DIR="$RUN_DIR" \
    INTEGRATION_DIR="$INTEGRATION_DIR" \
    COMMAND="$command" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      RUN_BASE_REF=main
      RUN_BASE_COMMIT="$(git -C "$PROJECT_ROOT" rev-parse main)"
      export RUN_ID RUN_DIR INTEGRATION_DIR RUN_BASE_REF RUN_BASE_COMMIT
      eval "$COMMAND"
    '
}

@test "_current_recovery_round and parent run id honor explicit environment overrides" {
  run_recovery_helper '
    export ORCHESTRATOR_RECOVERY_ROUND=3 ORCHESTRATOR_RECOVERY_PARENT_RUN_ID=777
    printf "round=%s\nparent=%s\n" "$(_current_recovery_round)" "$(_current_recovery_parent_run_id)"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"round=3"* ]]
  [[ "$output" == *"parent=777"* ]]
}

@test "_default_run_recovery_json carries round and parent metadata from run.json" {
  cat > "$RUN_DIR/run.json" <<'JSON'
{"recovery":{"round":2,"parent_run_id":"777"}}
JSON

  run_recovery_helper '_default_run_recovery_json "manual_review_required" "Need follow-up"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "manual_review_required" ]
  [ "$(printf "%s\n" "$output" | jq -r '.reason')" = "Need follow-up" ]
  [ "$(printf "%s\n" "$output" | jq -r '.round')" = "2" ]
  [ "$(printf "%s\n" "$output" | jq -r '.parent_run_id')" = "777" ]
}

@test "_write_run_metadata preserves retry lineage during later run updates" {
  cat > "$RUN_DIR/run.json" <<'JSON'
{
  "run_id": "440",
  "integration_branch": "g8ldfish_440",
  "integration_dir": "/old/path",
  "retry": {
    "source_run_id": "439",
    "source_integration_branch": "g8ldfish_439",
    "source_commit": "0123456789012345678901234567890123456789",
    "baseline_kind": "integration_branch"
  },
  "recovery": {"round": 0, "parent_run_id": null}
}

JSON

  run_recovery_helper '
    export INTEGRATION_BRANCH=g8ldfish_440
    _write_run_ticket_cohort "[]" "[]"
    _write_run_metadata
    jq -c ".retry" "$RUN_DIR/run.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.source_run_id')" = "439" ]
  [ "$(printf '%s\n' "$output" | jq -r '.source_integration_branch')" = "g8ldfish_439" ]
  [ "$(printf '%s\n' "$output" | jq -r '.source_commit')" = "0123456789012345678901234567890123456789" ]
}

@test "_write_run_ticket_cohort atomically installs a valid immutable artifact" {
  run_recovery_helper '
    export RUN_BASE_REF=main
    export RUN_BASE_COMMIT="$(git -C "$PROJECT_ROOT" rev-parse main)"
    tickets="[{\"id\":\"1\",\"title\":\"one\",\"status\":\"Ready\"}]"
    _write_run_ticket_cohort "$tickets" "[\"1\"]"
    cohort_file="$(_run_ticket_cohort_file_for_id "$RUN_ID")"
    _run_ticket_cohort_file_is_valid "$cohort_file" "$RUN_ID"
    test -z "$(find "$RUN_DIR" -maxdepth 1 -type f -name "ticket-cohort.json.tmp.*" -print -quit)"
    jq -c "{run_id,ticket_ids,tickets}" "$cohort_file"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "440" ]
  [ "$(printf '%s\n' "$output" | jq -r '.ticket_ids | join(",")')" = "1" ]
  [ "$(printf '%s\n' "$output" | jq -r '.tickets[0].status')" = "Ready" ]
  [ "$(printf '%s\n' "$output" | jq -r '.tickets[0].failure_count')" = "0" ]
}

@test "_write_run_ticket_cohort permits an ordinary no-work run" {
  run_recovery_helper '
    _write_run_ticket_cohort "[]" "[]"
    cohort_file="$(_run_ticket_cohort_file_for_id "$RUN_ID")"
    _run_ticket_cohort_file_is_valid "$cohort_file" "$RUN_ID"
    jq -c ".ticket_ids" "$cohort_file"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "[]" ]
}

@test "_goal_status_from_reevaluation_json maps reevaluation states to run goal states" {
  run_recovery_helper '
    printf "a=%s\n" "$(_goal_status_from_reevaluation_json "{\"status\":\"accomplished\"}")"
    printf "p=%s\n" "$(_goal_status_from_reevaluation_json "{\"status\":\"partially_accomplished\"}")"
    printf "u=%s\n" "$(_goal_status_from_reevaluation_json "{\"status\":\"unconfirmed\"}")"
    printf "n=%s\n" "$(_goal_status_from_reevaluation_json "{\"status\":\"failed\"}")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"a=accomplished"* ]]
  [[ "$output" == *"p=partially_accomplished"* ]]
  [[ "$output" == *"u=unconfirmed"* ]]
  [[ "$output" == *"n=unconfirmed"* ]]
}

@test "_post_reevaluation_recovery_json returns not_needed when the goal is accomplished" {
  run_recovery_helper '
    _post_reevaluation_recovery_json "{\"goal_accomplished\":true,\"status\":\"accomplished\"}" "[]" "[]" "[]"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "not_needed" ]
  [ ! -f "$RUN_DIR/recovery-assessment.json" ]
}

@test "_post_reevaluation_recovery_json writes recovery artifacts for failed reevaluation" {
  run_recovery_helper '
    _post_reevaluation_recovery_json "{\"goal_accomplished\":false,\"status\":\"failed\",\"summary\":\"Verify failed\"}" "[]" "[]" "[]"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "manual_review_required" ]
  [ "$(printf "%s\n" "$output" | jq -r '.reason')" = "Verify failed" ]
  [ -f "$RUN_DIR/recovery-assessment.json" ]
  [ -f "$RUN_DIR/recovery-plan.md" ]
  grep -q '^# Recovery Plan' "$RUN_DIR/recovery-plan.md"
  grep -q '^## Repairs' "$RUN_DIR/recovery-plan.md"
  grep -q 'Recommended fix:' "$RUN_DIR/recovery-plan.md"
  grep -q '^## Agent Fix Prompt' "$RUN_DIR/recovery-plan.md"
}
