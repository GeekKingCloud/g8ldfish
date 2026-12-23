#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

run_adapter_operation_helper() {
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
      _load_config
      eval "$COMMAND"
    '
}

use_coding_agent_operation_fallback() {
  rm -f "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"
}

@test "tracker operations without operations.sh need --dangerous, even if the policy was inherited" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
touch "$ORCHESTRATOR_PROJECT_ROOT/agent.called"
printf '{"ok":true,"tickets":[]}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
SCRIPT
  export ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
  run_adapter_operation_helper '_adapter_operation_run_operation_raw list_tickets'
  [ "$status" -ne 0 ]
  [[ "$output" == *operations.sh* ]]
  [ ! -e "$PROJECT_ROOT/agent.called" ]
}

@test "_adapter_operation_run_operation_raw accepts valid adapter output even when managed coding agent exits nonzero" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
  exit 1
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_run_operation_raw list_tickets "{}"
    '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf "%s\n" "$output" | jq '.tickets | length')" -eq 0 ]
}

@test "same-second requests cannot inherit a previous adapter response" {
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" <<'SCRIPT'
#!/usr/bin/env bash
if [[ ! -e "$ORCHESTRATOR_PROJECT_ROOT/first-call" ]]; then
  touch "$ORCHESTRATOR_PROJECT_ROOT/first-call"
  printf '{"ok":true,"tickets":[]}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
fi
SCRIPT
  run_adapter_operation_helper '
    date() { if [[ "$1" == +%s ]]; then printf 100; else command date "$@"; fi; }
    _adapter_operation_run_operation_raw list_tickets >/dev/null
    _adapter_operation_run_operation_raw list_tickets
  '
  [ -e "$PROJECT_ROOT/first-call" ]
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not write"* ]]
}

@test "_adapter_operation_run_operation_raw prefers an adapter-owned operation runner when present" {
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf 'runner-called\n' > "$ORCHESTRATOR_PROJECT_ROOT/runner.log"
cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
exit 0
SCRIPT
  chmod +x "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"

  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  printf 'agent-called\n' > "$ORCHESTRATOR_PROJECT_ROOT/agent.log"
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      _adapter_operation_run_operation_raw list_tickets "{}"
    ' <<< 'leaked-stdin'
  [ "$status" -eq 0 ]
  [ "$(cat "$PROJECT_ROOT/runner.log")" = "runner-called" ]
  [ ! -f "$PROJECT_ROOT/agent.log" ]
  [ "$(printf "%s\n" "$output" | jq -r '.ok')" = "true" ]
}

@test "_adapter_operation_run_operation_raw falls back to the coding-agent adapter when no operation runner exists" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  printf 'agent-called\n' > "$ORCHESTRATOR_PROJECT_ROOT/agent.log"
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_run_operation_raw list_tickets "{}"
    '
  [ "$status" -eq 0 ]
  [ "$(cat "$PROJECT_ROOT/agent.log")" = "agent-called" ]
  [ "$(printf "%s\n" "$output" | jq -r '.ok')" = "true" ]
}

@test "_adapter_operation_run_operation_raw does not fall back to the coding-agent adapter after runner failure" {
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf 'runner-called\n' > "$ORCHESTRATOR_PROJECT_ROOT/runner.log"
cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":false,"error":"runner failed deliberately"}
JSON
exit 42
SCRIPT
  chmod +x "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"

  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  printf 'agent-called\n' > "$ORCHESTRATOR_PROJECT_ROOT/agent.log"
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      _adapter_operation_run_operation_raw list_tickets "{}"
    '
  [ "$status" -eq 0 ]
  [ "$(cat "$PROJECT_ROOT/runner.log")" = "runner-called" ]
  [ ! -f "$PROJECT_ROOT/agent.log" ]
  [ "$(printf "%s\n" "$output" | jq -r '.ok')" = "false" ]
  [[ "$output" == *"runner failed deliberately"* ]]
}

@test "_adapter_operation_run_operation_raw bounds adapter-owned operation runners with ADAPTER_TIMEOUT" {
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
sleep 30
SCRIPT
  chmod +x "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ADAPTER_TIMEOUT=1 \
    ORCHESTRATOR_QUIET=true \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      start="$(date +%s)"
      rc=0
      ( _adapter_operation_run_operation_raw list_tickets "{}" ) || rc=$?
      elapsed=$(( $(date +%s) - start ))
      [[ "$elapsed" -lt 15 ]]
      exit "$rc"
    '
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not write"* ]]
}

@test "direct adapter timeout does not signal a reused pid" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      record_file="$PROJECT_ROOT/reused-adapter-process.json"
      jq -n --arg pid "$$" --arg identity "proc:old" \
        "{pid:(\$pid | tonumber),process_identity:\$identity}" > "$record_file"
      _launch_background_command() {
        ORCHESTRATOR_LAUNCHED_PID="$$"
        ORCHESTRATOR_LAUNCHED_MODE=single
        ORCHESTRATOR_LAUNCHED_PROCESS_FILE="$record_file"
      }
      _wait_for_background_command() { return 1; }
      _process_identity_status() { printf "mismatched\n"; }
      _signal_background_command() { printf "signalled\n" > "$PROJECT_ROOT/unexpected-adapter-signal"; }
      rc=0
      _adapter_operation_run_registered_runner_command "ignored" "$PROJECT_ROOT/reused-adapter.log" 1 || rc=$?
      jq -nc \
        --argjson rc "$rc" \
        --argjson signalled "$([[ -f "$PROJECT_ROOT/unexpected-adapter-signal" ]] && printf true || printf false)" \
        --argjson record_removed "$([[ ! -f "$record_file" ]] && printf true || printf false)" \
        "{rc:\$rc,signalled:\$signalled,record_removed:\$record_removed}"
    '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.rc')" -eq 124 ]
  [ "$(printf '%s\n' "$output" | jq -r '.signalled')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record_removed')" = "true" ]
}

@test "direct adapter operation runners register run-scoped processes that cleanup can stop" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"interrupted adapter mutation","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$BASHPID" > "$ORCHESTRATOR_PROJECT_ROOT/direct-adapter.pid"
trap 'exit 0' TERM INT
while :; do
  sleep 1
done
SCRIPT
  chmod +x "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config

      RUN_ID=042
      RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
      op_root="$RUN_DIR/runtime/adapter"
      mkdir -p "$op_root"
      request_file="$op_root/direct-request.json"
      output_file="$op_root/direct-output.json"
      prompt_file="$op_root/direct-prompt.md"
      log_file="$op_root/direct.log"
      printf "{}\n" > "$request_file"
      : > "$prompt_file"

      _adapter_operation_run_adapter_runner \
        list_tickets \
        "$request_file" \
        "$output_file" \
        "$prompt_file" \
        "$log_file" \
        adapter-direct-test \
        "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" \
        60 &
      operation_pid=$!

      registry_file=""
      for _attempt in {1..100}; do
        registry_file="$(find "$ORCHESTRATOR_ROOT/runtime/processes" -type f -name "*.json" -print -quit 2>/dev/null || true)"
        [[ -n "$registry_file" && -s "$PROJECT_ROOT/direct-adapter.pid" ]] && break
        sleep 0.1
      done
      [[ -n "$registry_file" && -f "$registry_file" ]]

      record="$(cat "$registry_file")"
      registered_pid="$(printf "%s\n" "$record" | jq -r ".pid")"
      runner_pid="$(cat "$PROJECT_ROOT/direct-adapter.pid")"
      [[ "$registered_pid" == "$runner_pid" ]]

      printf "%s\n" \
        "#!/usr/bin/env bash" \
        "set -euo pipefail" \
        "source \"\$ORCHESTRATOR_TEST_ADAPTER_BODY_FILE\"" \
        "run_test_adapter_operation" \
        > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"
      chmod +x "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"
      _clean_begin_ticket_prep_transaction_json "[\"042\"]" "[\"1\"]" retry >/dev/null
      _adapter_operation_set_ticket_status 1 Ready
      _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
        ".applied_ticket_ids = [\"1\"]
         | .applied_tickets = [{id:\"1\",after:{status:\"Ready\",size:\"S\"}}]
         | .in_flight_ticket_id=null"
      _clean_recover_incomplete_ticket_prep
      wait "$operation_pid" 2>/dev/null || true
      still_live=false
      if kill -0 "$registered_pid" >/dev/null 2>&1; then
        still_live=true
      fi
      restored_status="$(_adapter_operation_get_ticket 1 | jq -r .status)"

      jq -nc \
        --argjson record "$record" \
        --argjson still_live "$still_live" \
        --arg restored_status "$restored_status" \
        --argjson record_removed "$([[ ! -f "$registry_file" ]] && printf true || printf false)" \
        --argjson transaction_removed "$([[ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]] && printf true || printf false)" \
        "{record:\$record,still_live:\$still_live,restored_status:\$restored_status,record_removed:\$record_removed,transaction_removed:\$transaction_removed}"
    '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.record.project_root')" = "$(normalize_logged_path "$PROJECT_ROOT")" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record.run_id')" = "042" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record.run_dir')" = "$(normalize_logged_path "$ORCHESTRATOR_ROOT/runs/042")" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record.agent_id')" = "adapter-direct-test" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record.phase')" = "adapter" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record.output_file')" = "$(normalize_logged_path "$ORCHESTRATOR_ROOT/runs/042/runtime/adapter/direct.log")" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record.command | contains("runs/042/runtime/adapter/direct-output.json")')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.still_live')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.restored_status')" = "Backlog" ]
  [ "$(printf '%s\n' "$output" | jq -r '.record_removed')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.transaction_removed')" = "true" ]
}

@test "_adapter_operation_run_operation_raw scopes git safe directories to project run and repo" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  test "$GIT_CONFIG_KEY_0" = "safe.directory"
  test "$GIT_CONFIG_VALUE_0" != "*"
  env | grep '^GIT_CONFIG_VALUE_' | sort > "$ORCHESTRATOR_PROJECT_ROOT/adapter-git-values.txt"
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      RUN_ID=001
      RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
      mkdir -p "$RUN_DIR"
      _adapter_operation_run_operation_raw list_tickets "{}"
    '
  [ "$status" -eq 0 ]
  grep -Fq "GIT_CONFIG_VALUE_0=$PROJECT_ROOT" "$PROJECT_ROOT/adapter-git-values.txt"
  grep -Fq "$ORCHESTRATOR_ROOT/runs/001" "$PROJECT_ROOT/adapter-git-values.txt"
  grep -Fq "$ORCHESTRATOR_REPO" "$PROJECT_ROOT/adapter-git-values.txt"
  ! grep -Eq '^GIT_CONFIG_VALUE_[0-9]+=\*$' "$PROJECT_ROOT/adapter-git-values.txt"
}

@test "_load_config does not expose ticket-manager operation runner files" {
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" <<'SCRIPT'
#!/usr/bin/env bash
:
SCRIPT
  chmod +x "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_DIR="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_ADAPTER_ROOT="$ORCHESTRATOR_ADAPTER_ROOT" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      printf "%s\n" "${SELECTED_ADAPTER_RUNNER_FILE-unset}"
    '
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

@test "_load_config discovers selected coding agent runner file" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_DIR="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_ADAPTER_ROOT="$ORCHESTRATOR_ADAPTER_ROOT" \
    ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT="$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      expected="$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh"
      printf "%s\n" "$SELECTED_CODING_AGENT_RUNNER_FILE"
      [[ "$SELECTED_CODING_AGENT_RUNNER_FILE" == "$expected" ]]
      [[ -x "$SELECTED_CODING_AGENT_RUNNER_FILE" ]]
    '
  [ "$status" -eq 0 ]
  [ "$output" = "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" ]
}

@test "_adapter_operation_run_operation_raw executes coding-agent fallback adapter operations" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_run_operation_raw list_tickets "{}"
    '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.ok')" = "true" ]
}

@test "_adapter_operation_load_all_tickets caches repeated reads within one command" {
  write_backlog <<'JSON'
{"tickets":[]}
JSON

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      _adapter_operation_load_all_tickets >/dev/null
      _adapter_operation_load_all_tickets >/dev/null
      jq -s "[.[] | select(.operation == \"list_tickets\")] | length" "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"
    '
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "adapter status mutations update the all-ticket cache without refetching" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":"1","title":"one","description":"one","status":"Backlog","type":"Task","priority":"P1","size":"S","disciplines":[],"accountable":[],"dependencies":[],"comments":[]}
]}
JSON

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      _adapter_operation_load_all_tickets >/dev/null
      _adapter_operation_set_ticket_status "1" "Ready"
      _adapter_operation_load_all_tickets | jq -r ".[0].status"
      jq -s "[.[] | select(.operation == \"list_tickets\")] | length" "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"
    '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | sed -n '1p')" = "Ready" ]
  [ "$(printf "%s\n" "$output" | sed -n '2p')" = "1" ]
}

@test "list_tickets rejects nested ticket arrays instead of repairing adapter output" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[[{"id":"1","title":"one","description":"one","status":"Ready","type":"Task","priority":"P1","size":"S","disciplines":[],"accountable":[],"dependencies":[],"comments":[]}]]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_list_tickets "{}"
    '
  [ "$status" -eq 1 ]
  [[ "$output" == *"tickets must be one flat array of ticket objects"* ]]
}

@test "list_tickets rejects nested non-canonical tickets before normalization" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[[{"id":"1","title":"one","body":"wrong schema","status":"Ready","priority":"P1","size":"S","depends_on":[],"comments":[{"body":"wrong"}]}]]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_QUIET=true \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_list_tickets "{}"
    '
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not produce the canonical ticket schema"* ]]
}

@test "ticket_policy invalid JSON fails before status helpers return empty strings" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  operation="$(jq -r '.operation' "$ORCHESTRATOR_ADAPTER_REQUEST_FILE")"
  case "$operation" in
    ticket_policy)
      printf 'not-json\n' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    *)
      printf '{"ok":false,"error":"unexpected operation"}\n' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
  esac
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_JSON=false \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_in_progress_status
    '
  [ "$status" -eq 1 ]
  [[ "$output" == *"Adapter operation 'ticket_policy' returned invalid JSON."* ]]
  [[ "$output" != *"In Progress"* ]]
}

@test "successful adapter operation logs are verbose-only" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_run_operation_raw list_tickets "{}"
    '
  [ "$status" -eq 0 ]
  [[ "$output" != *"Adapter operation: list_tickets successful."* ]]

  tmp_config="${CONFIG_FILE}.tmp"
  awk '
    BEGIN { replaced = 0 }
    /^VERBOSE_OUTPUT=/ {
      print "VERBOSE_OUTPUT=true"
      replaced = 1
      next
    }
    { print }
    END {
      if (!replaced) {
        print "VERBOSE_OUTPUT=true"
      }
    }
  ' "$CONFIG_FILE" > "$tmp_config"
  mv "$tmp_config" "$CONFIG_FILE"

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_run_operation_raw list_tickets "{}"
    '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Adapter operation: list_tickets successful."* ]]
}

@test "_adapter operation failure counters round-trip through increment and clear" {
  run_adapter_operation_helper '
    _adapter_operation_set_ticket_failures "12" 2 > /dev/null
    first="$(_adapter_operation_increment_ticket_failures "12")"
    printf "first=%s\n" "$first"
    printf "count=%s\n" "$(_adapter_operation_get_ticket_failures "12")"
    _adapter_operation_clear_ticket_failures "12"
    printf "after=%s\n" "$(_adapter_operation_get_ticket_failures "12")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"first=3"* ]]
  [[ "$output" == *"count=3"* ]]
  [[ "$output" == *"after=0"* ]]
}

@test "_adapter_operation_write_ticket_file preserves existing cache when adapter read fails" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  operation="$(jq -r '.operation' "$ORCHESTRATOR_ADAPTER_REQUEST_FILE")"
  case "$operation" in
    get_ticket)
      exit 42
      ;;
    *)
      cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[]}
JSON
      ;;
  esac
fi
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      RUN_ID=001
      RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
      export RUN_ID RUN_DIR
      mkdir -p "$RUN_DIR/tickets"
      printf "{\"id\":\"12\",\"title\":\"old cache\"}\n" > "$RUN_DIR/tickets/12.json"
      _adapter_operation_write_ticket_file "12" "$RUN_DIR/tickets/12.json"
    '
  [ "$status" -eq 1 ]
  [[ "$output" == *"No partial ticket cache was saved"* ]]
  [ -s "$ORCHESTRATOR_ROOT/runs/001/tickets/12.json" ]
  [ "$(jq -r '.title' "$ORCHESTRATOR_ROOT/runs/001/tickets/12.json")" = "old cache" ]
  run find "$ORCHESTRATOR_ROOT/runs/001/tickets" -name '*.tmp.*' -print
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "_adapter_operation_write_operation_request_file records the adapter operation contract" {
  mkdir -p "$TEST_ROOT/path tool"
  PATH="$TEST_ROOT/path tool:$PATH"
  run_adapter_operation_helper '
    request_file="$TEST_ROOT/request.json"
    output_file="$TEST_ROOT/output.json"
    _adapter_operation_write_operation_request_file "list_tickets" "{\"scope\":\"ready\"}" "$output_file" "$request_file"
    cat "$request_file"
  '
  [ "$status" -eq 0 ]
  local expected_project_root
  expected_project_root="$(normalize_logged_path "$PROJECT_ROOT")"
  [ "$(printf "%s\n" "$output" | jq -r '.operation')" = "list_tickets" ]
  [ "$(printf "%s\n" "$output" | jq -r '.adapter')" = "stub" ]
  [ "$(normalize_logged_path "$(printf "%s\n" "$output" | jq -r '.project_root')")" = "$expected_project_root" ]
  [ "$(printf "%s\n" "$output" | jq -r '.payload.scope')" = "ready" ]
  [ "$(printf "%s\n" "$output" | jq -r '.environment.path_entries | type')" = "array" ]
  printf '%s\n' "$output" | jq -e --arg entry "$(normalize_logged_path "$TEST_ROOT/path tool")" '.environment.path_entries | index($entry) != null' > /dev/null
}

@test "_adapter_operation_write_operation_prompt_file renders the adapter operation prompt contract" {
  run_adapter_operation_helper '
    request_file="$TEST_ROOT/request.json"
    output_file="$TEST_ROOT/output.json"
    prompt_file="$TEST_ROOT/prompt.md"
    _adapter_operation_write_operation_request_file "list_tickets" "{}" "$output_file" "$request_file"
    _adapter_operation_write_operation_prompt_file "$request_file" "$output_file" "$prompt_file"
    cat "$prompt_file"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"# g8ldfish Adapter Operation"* ]]
  [[ "$output" == *"## Operation Request JSON"* ]]
  [[ "$output" == *"This is a bounded adapter command task, not an implementation or diagnosis task."* ]]
  [[ "$output" == *"Execute only the minimum documented adapter command or commands needed for the requested operation."* ]]
  [[ "$output" == *"Do not create helper scripts, wrapper programs, project files, or reusable tooling unless the adapter command cannot otherwise be launched."* ]]
  [[ "$output" == *"choose exactly one executable path or command name before invoking it."* ]]
  [[ "$output" == *"Never invoke a whitespace-, comma-, or newline-joined list of candidate executable paths as a command."* ]]
  [[ "$output" == *"If a simple quoting, launch, or JSON parsing issue occurs, make at most one narrow correction."* ]]
  [[ "$output" == *"Do not directly read or mutate adapter-owned state files unless the selected adapter guide explicitly permits that operation."* ]]
  [[ "$output" == *"Treat g8ldfish's canonical ticket and comment schema as the boundary contract."* ]]
  [[ "$output" == *'`worker_adapter_context`: write `{ "ok": true, "worker_notes": "...", "env": { ... } }`.'* ]]
}

@test "_adapter_operation_write_operation_prompt_file redacts project adapter override values" {
  mkdir -p "$CONFIG_ROOT/internal/adapters/ticket_managers"
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/config.env" <<'EOF'
# Stub adapter runtime config
STUB_TOKEN=""
STUB_TEAM_ID=""
EOF
  cat > "$CONFIG_ROOT/internal/adapters/ticket_managers/stub.env" <<'EOF'
# Local service credentials
STUB_TOKEN="secret-token"
STUB_TEAM_ID=team-123
EOF

  run_adapter_operation_helper '
    _load_config
    request_file="$TEST_ROOT/request.json"
    output_file="$TEST_ROOT/output.json"
    prompt_file="$TEST_ROOT/prompt.md"
    _adapter_operation_write_operation_request_file "list_tickets" "{}" "$output_file" "$request_file"
    _adapter_operation_write_operation_prompt_file "$request_file" "$output_file" "$prompt_file"
    cat "$prompt_file"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"## Project Adapter Override Keys"* ]]
  [[ "$output" == *"STUB_TOKEN=<redacted>"* ]]
  [[ "$output" == *"STUB_TEAM_ID=<redacted>"* ]]
  [[ "$output" != *"secret-token"* ]]
  [[ "$output" != *"team-123"* ]]
}

@test "_adapter_operation_require_success_response explains missing adapter cli setup" {
  run_adapter_operation_helper '
    error="Exception calling \"Start\" with \"0\" argument(s): \"An error occurred trying to start process '\''atoshell'\'' with working directory '\''/project'\''. The system cannot find the file specified.\""
    response="$(jq -nc --arg error "$error" "{ok:false,error:\$error}")"
    _adapter_operation_require_success_response "$response" "get_ticket"
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not start a required ticket-manager CLI command"* ]]
  [[ "$output" == *"Ensure the adapter CLI is installed and available on PATH"* ]]
  [[ "$output" == *"Original error:"* ]]
}

@test "_adapter operation mutation payload keeps concrete actor and omits generic agent sentinel" {
  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    payload="$(jq -nc '"'"'{ticket_id:"12",body:"note"}'"'"')"
    printf "numeric=%s\n" "$(_adapter_operation_mutation_payload_with_actor "$payload" "2" | jq -r ".actor // empty")"
    printf "named=%s\n" "$(_adapter_operation_mutation_payload_with_actor "$payload" "agent-3" | jq -r ".actor // empty")"
    printf "generic=%s\n" "$(_adapter_operation_mutation_payload_with_actor "$payload" "[agent]" | jq -r "has(\"actor\")")"
    printf "invalid=%s\n" "$(_adapter_operation_mutation_payload_with_actor "$payload" "001-3" | jq -r "has(\"actor\")")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"numeric=2"* ]]
  [[ "$output" == *"named=agent-3"* ]]
  [[ "$output" == *"generic=false"* ]]
  [[ "$output" == *"invalid=false"* ]]
}

@test "_adapter operation worker agent ids normalize to adapter actor numbers when possible" {
  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    printf "first=%s\n" "$(_adapter_operation_mutation_actor_from_worker_agent_id "001-3")"
    printf "retry=%s\n" "$(_adapter_operation_mutation_actor_from_worker_agent_id "001-3-r2")"
    printf "named=%s\n" "$(_adapter_operation_mutation_actor_from_worker_agent_id "agent-4")"
    printf "generic=%s\n" "$(_adapter_operation_mutation_actor_from_worker_agent_id "[agent]")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"first=3"* ]]
  [[ "$output" == *"retry=3"* ]]
  [[ "$output" == *"named=agent-4"* ]]
  [[ "$output" == *"generic="* ]]
}

@test "_adapter_operation_post_ticket_comment writes concrete actor to adapter request" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  jq -e '.operation == "post_ticket_comment" and .payload.actor == "2"' "$ORCHESTRATOR_ADAPTER_REQUEST_FILE" > /dev/null
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"summary":"ok"}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_post_ticket_comment "12" "note" "2"
    '
  [ "$status" -eq 0 ]
}

@test "_adapter_operation_post_ticket_comment omits generic agent sentinel from adapter request" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  jq -e '.operation == "post_ticket_comment" and (.payload | has("actor") | not)' "$ORCHESTRATOR_ADAPTER_REQUEST_FILE" > /dev/null
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"summary":"ok"}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_post_ticket_comment "12" "note" "[agent]"
    '
  [ "$status" -eq 0 ]
}

@test "_adapter operation mutation failures report generic adapter mutation failure" {
  use_coding_agent_operation_fallback
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":false,"error":"low-level adapter details should not leak"}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
      _adapter_operation_post_ticket_comment "12" "note"
    '
  [ "$status" -ne 0 ]
  [[ "$output" == *"Adapter operation 'post_ticket_comment' failed for adapter 'stub'; the adapter could not complete the mutation."* ]]
  [[ "$output" != *"low-level adapter details"* ]]
}

@test "_adapter_operation_worker_context_env_lines keeps only valid safe adapter environment variable keys" {
  run_test_bash '
    set -euo pipefail
    ADAPTER=stub
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    payload=$(cat <<'"'"'JSON'"'"'
{"env":{"STUB_GOOD_KEY":"yes","GOOD_KEY":"no","bad-key":"no","2NOPE":"no","STUB_ALSO_OK":"1","ORCHESTRATOR_PROMPT_FILE":"bad","PATH":"bad","BASH_ENV":"bad","GIT_CONFIG_COUNT":"bad","STUB_MULTILINE":"first\nsecond"}}
JSON
)
    _adapter_operation_worker_context_env_lines "$payload"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"STUB_GOOD_KEY=yes"* ]]
  [[ "$output" == *"STUB_ALSO_OK=1"* ]]
  [[ "$output" != *"GOOD_KEY=no"* ]]
  [[ "$output" != *"bad-key"* ]]
  [[ "$output" != *"2NOPE"* ]]
  [[ "$output" != *"ORCHESTRATOR_PROMPT_FILE"* ]]
  [[ "$output" != *"PATH="* ]]
  [[ "$output" != *"BASH_ENV"* ]]
  [[ "$output" != *"GIT_CONFIG_COUNT"* ]]
  [[ "$output" != *"STUB_MULTILINE"* ]]
}

@test "_adapter_operation_worker_context_env_lines rejects legacy goldfish environment keys" {
  run_test_bash '
    set -euo pipefail
    ADAPTER=goldfish
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    payload=$(cat <<'"'"'JSON'"'"'
{"env":{"GOLDFISH_LEGACY":"bad"}}
JSON
)
    _adapter_operation_worker_context_env_lines "$payload"
  '
  [ "$status" -eq 0 ]
  [[ "$output" != *"GOLDFISH_LEGACY"* ]]
}

@test "_adapter_operation_tickets_have_runtime_safe_ids rejects path-unsafe ids" {
  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    safe='"'"'[{"id":"ABC-123_ok.4"}]'"'"'
    unsafe='"'"'[{"id":"../bad"}]'"'"'
    if _adapter_operation_tickets_have_runtime_safe_ids "$safe"; then
      printf "safe=yes\n"
    fi
    if _adapter_operation_tickets_have_runtime_safe_ids "$unsafe"; then
      printf "unsafe=yes\n"
    else
      printf "unsafe=no\n"
    fi
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"safe=yes"* ]]
  [[ "$output" == *"unsafe=no"* ]]
}

@test "_adapter_operation_response_tickets_are_canonical rejects legacy ticket fields" {
  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    payload='"'"'{"tickets":[{"id":"1","title":"Legacy","description":"x","status":"Ready","type":"Task","priority":"P1","size":"S","disciplines":[],"accountable":[],"dependencies":[],"comments":[{"body":"legacy"}]}]}'"'"'
    if _adapter_operation_response_tickets_are_canonical "$payload"; then
      echo true
    else
      echo false
    fi
  '
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}

@test "_adapter_operation_response_tickets_are_canonical rejects comments without authors" {
  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    payload='"'"'{"tickets":[{"id":"1","title":"Missing comment author","description":"x","status":"Ready","type":"Task","priority":"P1","size":"S","disciplines":[],"accountable":[],"dependencies":[],"comments":[{"text":"missing author","created_at":"2026-07-09T00:00:00Z"}]}]}'"'"'
    if _adapter_operation_response_tickets_are_canonical "$payload"; then
      echo true
    else
      echo false
    fi
  '
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}

@test "_adapter_operation_response_tickets_are_canonical rejects comments without timestamps" {
  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    payload='"'"'{"tickets":[{"id":"1","title":"Missing comment timestamp","description":"x","status":"Ready","type":"Task","priority":"P1","size":"S","disciplines":[],"accountable":[],"dependencies":[],"comments":[{"author":"agent-1","text":"missing timestamp"}]}]}'"'"'
    if _adapter_operation_response_tickets_are_canonical "$payload"; then
      echo true
    else
      echo false
    fi
  '
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}

@test "_adapter_operation_response_tickets_are_canonical accepts canonical comments" {
  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/adapter_operations.sh"
    payload='"'"'{"tickets":[{"id":"1","title":"Canonical comment","description":"x","status":"Ready","type":"Task","priority":"P1","size":"S","disciplines":[],"accountable":[],"dependencies":[],"comments":[{"author":"agent-1","text":"complete comment","created_at":"2026-07-09T00:00:00Z"}]}]}'"'"'
    if _adapter_operation_response_tickets_are_canonical "$payload"; then
      echo true
    else
      echo false
    fi
  '
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}
