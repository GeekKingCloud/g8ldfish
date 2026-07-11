#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
}

teardown() {
  teardown_test_repo
}

write_restart_source() {
  local run_id="$1" ids_json="$2" base_commit branch run_dir tickets_json
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  branch="g8ldfish_${run_id}"
  run_dir="$ORCHESTRATOR_ROOT/runs/$run_id"
  mkdir -p "$run_dir"
  git -C "$PROJECT_ROOT" show-ref --verify --quiet "refs/heads/$branch" \
    || git -C "$PROJECT_ROOT" branch "$branch" "$base_commit"
  tickets_json="$(jq -c --argjson ids "$ids_json" '
    [.tickets[]
     | (.id | tostring) as $id
     | select(($ids | index($id)) != null)
     | {id:$id,title:(.title // ""),status:"Ready",failure_count:0,approval_entry:null}]
  ' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE")"
  jq -n \
    --arg run_id "$run_id" \
    --arg captured_at '2026-07-10T00:00:00Z' \
    --arg base_commit "$base_commit" \
    --argjson ids "$ids_json" \
    --argjson tickets "$tickets_json" \
    '{schema_version:"1",run_id:$run_id,captured_at:$captured_at,base:{ref:"main",commit:$base_commit},ticket_ids:$ids,tickets:$tickets}' \
    > "$run_dir/ticket-cohort.json"
  jq -n \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg cohort "$run_dir/ticket-cohort.json" \
    --arg branch "$branch" \
    --arg integration_dir "$ORCHESTRATOR_ROOT/worktrees/$run_id/integration" \
    --arg base_commit "$base_commit" \
    '{
      run_id:$run_id,
      run_dir:$run_dir,
      ticket_cohort_file:$cohort,
      integration_branch:$branch,
      integration_dir:$integration_dir,
      integration_branch_established:true,
      base:{ref:"main",commit:$base_commit},
      retry:null,
      restart:null,
      recovery:{round:0,parent_run_id:null}
    }' > "$run_dir/run.json"
  jq -n --arg run_id "$run_id" --arg branch "$branch" --argjson ids "$ids_json" \
    '{status:"completed",run_id:$run_id,integration_branch:$branch,processed:$ids,failed:[],blocked:[]}' \
    > "$run_dir/summary.json"
}

@test "restart planning streams large ticket payloads instead of passing them through argv" {
  ORCHESTRATOR_DIR="$ORCHESTRATOR_REPO"
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  current_tickets_json="$(jq -nc '
    [range(1; 24) as $id
      | {
          id:($id | tostring),
          title:("large ticket " + ($id | tostring)),
          description:("x" * 12000),
          status:"Done",
          priority:"P1",
          size:"S",
          disciplines:["Core"]
        }]
  ')"
  cohort_json="$(printf '%s\n' "$current_tickets_json" | jq -c --arg base "$(git -C "$PROJECT_ROOT" rev-parse HEAD)" '
    [.[] | {id, title, status:"Ready", failure_count:0, approval_entry:null}] as $tickets
    | {
        schema_version:"1",
        run_id:"001",
        captured_at:"2026-07-10T00:00:00Z",
        base:{ref:"main",commit:$base},
        ticket_ids:[$tickets[].id],
        tickets:$tickets
      }
  ')"
  selected_ids_json="$(printf '%s\n' "$cohort_json" | jq -c '.ticket_ids')"
  [ "${#current_tickets_json}" -gt 250000 ]

  plan_json="$(_restart_plan_json 001 002 "$cohort_json" "$current_tickets_json" "$selected_ids_json")"
  projected_json="$(_restart_projected_tickets_json "$current_tickets_json" "$plan_json")"

  [ "$(printf '%s\n' "$plan_json" | jq '.tickets | length')" -eq 23 ]
  [ "$(printf '%s\n' "$projected_json" | jq '[.[] | select(.status == "Ready")] | length')" -eq 23 ]
  _restart_adapter_state_matches_plan "$projected_json" "$plan_json"
}

@test "run restart discards source implementation and reruns the complete cohort from its recorded base" {
  local original_base
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first restart ticket","description":"one","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"second restart ticket","description":"two","status":"Ready","priority":"P1","size":"S","disciplines":["Core"],"dependencies":["1"]}
]}
JSON
  original_base="$(git -C "$PROJECT_ROOT" rev-parse main)"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "$ORCHESTRATOR_RUN_ID" == '001' ]]; then
  printf 'source implementation\n' > "source-$ORCHESTRATOR_TICKET_ID.txt"
else
  test ! -e source-1.txt
  test ! -e source-2.txt
  printf 'restarted implementation\n' > "restart-$ORCHESTRATOR_TICKET_ID.txt"
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "1,2" ]
  [ "$(jq -r '.base.commit' "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json")" = "$original_base" ]

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart --dangerous --verify low --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "1,2" ]
  [ "$(printf '%s\n' "$output" | jq -r '.restart.restored_ticket_ids | join(",")')" = "1,2" ]
  [ "$(printf '%s\n' "$output" | jq -r '.restart.selected_ticket_ids | join(",")')" = "1,2" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:restart-1.txt)" = "restarted implementation" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:restart-2.txt)" = "restarted implementation" ]
  [ -z "$(git -C "$PROJECT_ROOT" show g8ldfish_002:source-1.txt 2>/dev/null || true)" ]
  [ "$(git -C "$PROJECT_ROOT" merge-base g8ldfish_002 main)" = "$original_base" ]
  [ "$(jq -r '.ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json")" = "1,2" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "restored" ]
}

@test "run restart restores the full cohort while tickets limits only the new execution cohort" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"restore only","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"execute selected","description":"two","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":3,"title":"restore also","description":"three","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":9,"title":"unrelated ready","description":"nine","status":"Ready","priority":"P2","size":"S","disciplines":["Core"]}
]}
JSON
  write_restart_source 001 '["1","2","3"]'
  jq '(.tickets[] | select(.id == "1")) |= (.failure_count = 2 | .approval_entry = {id:"1",reason:"captured approval"})' \
    "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json" > "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"
  printf '{"1":9,"9":4}\n' > "$ORCHESTRATOR_ROOT/failure-counts.json"
  printf '{"tickets":[{"id":"3","reason":"current unrelated approval"}]}\n' > "$ORCHESTRATOR_ROOT/approval-pending.json"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  jq -n --arg run_dir "$ORCHESTRATOR_ROOT/runs/001" '{
    pid:999999,
    run_id:"001",
    run_dir:$run_dir,
    agent_id:"001-1",
    phase:"implement",
    output_file:($run_dir + "/logs/1.attempt-1.log"),
    command:"stale source worker"
  }' > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> "$ORCHESTRATOR_PROJECT_ROOT/restart-workers.log"
printf 'selected\n' > "selected-$ORCHESTRATOR_TICKET_ID.txt"
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --tickets 2 --dangerous --verify low --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ "$(printf '%s\n' "$output" | jq -r '.restart.restored_ticket_ids | join(",")')" = "1,2,3" ]
  [ "$(printf '%s\n' "$output" | jq -r '.restart.selected_ticket_ids | join(",")')" = "2" ]
  [ "$(cat "$PROJECT_ROOT/restart-workers.log")" = "2" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(adapter_ticket_field 3 status)" = "Ready" ]
  [ "$(adapter_ticket_field 9 status)" = "Ready" ]
  [ "$(jq -r '.["1"]' "$ORCHESTRATOR_ROOT/failure-counts.json")" = "2" ]
  [ "$(jq -r '.["9"]' "$ORCHESTRATOR_ROOT/failure-counts.json")" = "4" ]
  [ "$(jq -r '[.tickets[] | select(.id == "1" and .reason == "captured approval")] | length' "$ORCHESTRATOR_ROOT/approval-pending.json")" -eq 1 ]
  [ "$(printf '%s\n' "$output" | jq -r '.approval_needed | join(",")')" = "1" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/002/superseded-process-records/999999.json" ]
  [ "$(jq -r '.superseded_process_record_files | length' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" -eq 1 ]
  [ "$(jq -r '.ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json")" = "2" ]
  [ -z "$(git -C "$PROJECT_ROOT" show g8ldfish_002:selected-9.txt 2>/dev/null || true)" ]
  [ "$(jq -s '[.[] | select(.operation == "set_ticket_size")] | length' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")" -eq 0 ]
  [ -z "$(adapter_ticket_comments_text 1)" ]
  [ -z "$(adapter_ticket_comments_text 3)" ]
}

@test "run restart recovers an interrupted transaction before scheduling new work" {
  local plan_file
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"applied before interruption","description":"one","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"in flight at interruption","description":"two","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/001/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",
    status:"restoring",
    source_run_id:"000",
    target_run_id:"001",
    restored_ticket_ids:["1","2"],
    selected_ticket_ids:["1","2"],
    failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[
      {id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null},
      {id:"2",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}
    ],
    applied_ticket_ids:["1"],
    in_flight_ticket_id:"2",
    rolled_back_ticket_ids:[],
    unresolved_ticket_ids:[]
  }' > "$plan_file"

  run bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json

  [ "$status" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "rolled_back" ]
  [ "$(jq -r '.in_flight_ticket_id' "$plan_file")" = "null" ]
  [ "$(jq -r '.rolled_back_ticket_ids | sort | join(",")' "$plan_file")" = "1,2" ]
  [ "$(jq -r '.unresolved_ticket_ids | length' "$plan_file")" -eq 0 ]
}

@test "restart recovery quiesces source and target runs before rollback" {
  local plan_file
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"quiesce before rollback","description":"one","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/002/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",
    status:"restoring",
    source_run_id:"001",
    target_run_id:"002",
    failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[{id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}],
    applied_ticket_ids:["1"],
    in_flight_ticket_id:null,
    process_record_quarantine:[]
  }' > "$plan_file"
  _clean_quiesce_run_processes_json() {
    [ "$1" = '["001","002"]' ] || return 1
    printf 'quiesced\n' > "$PROJECT_ROOT/restart-quiesced"
    printf '[]\n'
  }
  _adapter_operation_get_ticket() {
    [ -f "$PROJECT_ROOT/restart-quiesced" ] || return 1
    jq -c --arg id "$1" '.tickets[] | select((.id | tostring) == $id)' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
  }

  _restart_recover_incomplete_plan_file "$plan_file"

  [ -f "$PROJECT_ROOT/restart-quiesced" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "rolled_back" ]
  [ "$(jq -r '.recovery_process_cleanup | length' "$plan_file")" -eq 0 ]
}

@test "restart rollback preserves an already-visible external status conflict" {
  local plan_json rollback_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"restart status conflict","description":"one","status":"In Progress","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_json='{"tickets":[{"id":"1","before_status":"Done","target_status":"Ready"}]}'
  : > "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"

  rollback_json="$(_restart_rollback_statuses_json "$plan_json" '["1"]')"

  [ "$(printf '%s\n' "$rollback_json" | jq -r '.rolled_back_ticket_ids | length')" -eq 0 ]
  [ "$(printf '%s\n' "$rollback_json" | jq -r '.unresolved_ticket_ids | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(jq -s '[.[] | select(.operation == "set_ticket_status")] | length' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")" -eq 0 ]
}

@test "restart stops before adapter mutation when the in-flight journal write fails" {
  local plan_file
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"journal before mutation","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/002/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",status:"planned",source_run_id:"001",target_run_id:"002",
    restored_ticket_ids:["1"],selected_ticket_ids:["1"],failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[{id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}],
    applied_ticket_ids:[],in_flight_ticket_id:null,process_record_quarantine:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"
  : > "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    RUN_ID=002
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/002"
    restart_write_count=0
    _restart_write_plan() {
      restart_write_count=$((restart_write_count + 1))
      [[ "$restart_write_count" -ne 2 ]] || return 1
      printf "%s\n" "$2" | jq "." > "$1.tmp"
      mv "$1.tmp" "$1"
    }
    _restart_apply_plan "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not durably record in-flight restart mutation"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -s '[.[] | select(.operation == "set_ticket_status")] | length' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")" -eq 0 ]
}

@test "restart stops with durable in-flight evidence when the applied journal write fails" {
  local plan_file
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"applied journal failure","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"must not start","description":"two","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/002/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",status:"planned",source_run_id:"001",target_run_id:"002",
    restored_ticket_ids:["1","2"],selected_ticket_ids:["1","2"],failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[
      {id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null},
      {id:"2",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}
    ],
    applied_ticket_ids:[],in_flight_ticket_id:null,process_record_quarantine:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"
  : > "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    RUN_ID=002
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/002"
    restart_write_count=0
    _restart_write_plan() {
      restart_write_count=$((restart_write_count + 1))
      [[ "$restart_write_count" -ne 3 ]] || return 1
      printf "%s\n" "$2" | jq "." > "$1.tmp"
      mv "$1.tmp" "$1"
    }
    _restart_apply_plan "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not durably record applied restart mutation"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "restoring" ]
  [ "$(jq -r '.in_flight_ticket_id' "$plan_file")" = "1" ]
  [ "$(jq -s '[.[] | select(.operation == "set_ticket_status")] | length' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")" -eq 1 ]
}

@test "restart recovery fails when its final journal write cannot be persisted" {
  local plan_file
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"recovery journal failure","description":"one","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/002/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",status:"restoring",source_run_id:"001",target_run_id:"002",
    restored_ticket_ids:["1"],selected_ticket_ids:["1"],failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[{id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}],
    applied_ticket_ids:["1"],in_flight_ticket_id:null,process_record_quarantine:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    _clean_quiesce_run_processes_json() { printf "[]\n"; }
    restart_write_count=0
    _restart_write_plan() {
      restart_write_count=$((restart_write_count + 1))
      [[ "$restart_write_count" -ne 2 ]] || return 1
      printf "%s\n" "$2" | jq "." > "$1.tmp"
      mv "$1.tmp" "$1"
    }
    _restart_recover_incomplete_plan_file "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -eq 1 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "restoring" ]
  [ "$(jq -r '.recovery_process_cleanup | length' "$plan_file")" -eq 0 ]
}

@test "restart refuses compensation when a failed adapter runner cannot be quiesced" {
  local plan_file
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"adapter cannot quiesce","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/002/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",status:"planned",source_run_id:"001",target_run_id:"002",
    restored_ticket_ids:["1"],selected_ticket_ids:["1"],failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[{id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}],
    applied_ticket_ids:[],in_flight_ticket_id:null,process_record_quarantine:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    RUN_ID=002
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/002"
    _adapter_operation_set_ticket_status() { return 1; }
    _restart_quiesce_plan_processes_json() {
      printf "[{\"kind\":\"registry\",\"pid\":123,\"action\":\"stop_failed\"}]\n"
      return 1
    }
    _restart_apply_plan "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -eq 1 ]
  [[ "$output" == *"could not stop the adapter process"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "partial_failure" ]
  [ "$(jq -r '.unresolved_ticket_ids | join(",")' "$plan_file")" = "1" ]
  [ "$(jq -r '.failure_process_cleanup[0].action' "$plan_file")" = "stop_failed" ]
}

@test "restart persists cleanup evidence when compensating rollback cannot quiesce its runner" {
  local plan_file
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"rollback runner stuck","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"primary mutation fails","description":"two","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/002/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",status:"planned",source_run_id:"001",target_run_id:"002",
    restored_ticket_ids:["1","2"],selected_ticket_ids:["1","2"],failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[
      {id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null},
      {id:"2",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}
    ],
    applied_ticket_ids:[],in_flight_ticket_id:null,process_record_quarantine:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    RUN_ID=002
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/002"
    printf "0\n" > "$PROJECT_ROOT/restart-mutation-count"
    printf "0\n" > "$PROJECT_ROOT/restart-cleanup-count"
    _adapter_operation_set_ticket_status() {
      mutation_count=$(( $(cat "$PROJECT_ROOT/restart-mutation-count") + 1 ))
      printf "%s\n" "$mutation_count" > "$PROJECT_ROOT/restart-mutation-count"
      if [[ "$mutation_count" -eq 1 ]]; then
        tmp_file="${ORCHESTRATOR_TEST_ADAPTER_STORE_FILE}.tmp"
        jq -c --arg id "$1" --arg status "$2" \
          ".tickets |= map(if (.id | tostring) == \$id then .status = \$status else . end)" \
          "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" > "$tmp_file"
        mv "$tmp_file" "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
        return 0
      fi
      return 1
    }
    _restart_quiesce_plan_processes_json() {
      cleanup_count=$(( $(cat "$PROJECT_ROOT/restart-cleanup-count") + 1 ))
      printf "%s\n" "$cleanup_count" > "$PROJECT_ROOT/restart-cleanup-count"
      if [[ "$cleanup_count" -eq 1 ]]; then
        printf "[]\n"
        return 0
      fi
      printf "[{\"kind\":\"registry\",\"pid\":456,\"action\":\"stop_failed\"}]\n"
      return 1
    }
    _restart_apply_plan "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -eq 1 ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "partial_failure" ]
  [ "$(jq -r '.unresolved_ticket_ids | join(",")' "$plan_file")" = "1" ]
  [ "$(jq -r '.rollback_process_cleanup[0].action' "$plan_file")" = "stop_failed" ]
}

@test "restart recovers restored state when durable run handoff was interrupted" {
  local plan_file source_record quarantine_record
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"handoff interrupted","description":"one","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/001/restart.json"
  source_record="$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  quarantine_record="$ORCHESTRATOR_ROOT/runs/001/superseded-process-records/999999.json"
  mkdir -p "$(dirname "$plan_file")"
  mkdir -p "$(dirname "$quarantine_record")"
  jq -n '{pid:999999,run_id:"000",agent_id:"000-1"}' > "$quarantine_record"
  jq -n --arg source_record "$source_record" --arg quarantine_record "$quarantine_record" '{
    schema_version:"1",
    status:"restored_pending_handoff",
    source_run_id:"000",
    target_run_id:"001",
    restored_ticket_ids:["1"],
    selected_ticket_ids:["1"],
    failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[{id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}],
    applied_ticket_ids:["1"],
    in_flight_ticket_id:null,
    process_record_quarantine:[{source:$source_record,quarantine:$quarantine_record}],
    rolled_back_ticket_ids:[],
    unresolved_ticket_ids:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    _restart_recover_incomplete_plan_file "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "rolled_back" ]
  [ "$(jq -r '.rolled_back_ticket_ids | join(",")' "$plan_file")" = "1" ]
  [ -f "$source_record" ]
  [ "$(jq -r '.process_records_rollback_ok' "$plan_file")" = "true" ]
}

@test "run restart resume preserves selected execution scope before cohort capture" {
  local base_commit run_dir
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"restored but unselected","description":"one","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"selected after handoff","description":"two","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":9,"title":"unrelated ready","description":"nine","status":"Ready","priority":"P2","size":"S","disciplines":["Core"]}
]}
JSON
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  run_dir="$ORCHESTRATOR_ROOT/runs/002"
  mkdir -p "$run_dir"
  jq -n \
    --arg run_dir "$run_dir" \
    --arg base_commit "$base_commit" \
    '{
      run_id:"002",
      run_dir:$run_dir,
      integration_branch:"g8ldfish_002",
      integration_dir:($run_dir + "/../../worktrees/002/integration"),
      integration_branch_established:false,
      base:{ref:"main",commit:$base_commit},
      retry:null,
      restart:{
        source_run_id:"001",
        source_base:{ref:"main",commit:$base_commit},
        restored_ticket_ids:["1","2"],
        selected_ticket_ids:["2"],
        plan_file:($run_dir + "/restart.json")
      },
      recovery:{round:0,parent_run_id:null}
    }' > "$run_dir/run.json"
  jq -n '{status:"restored",source_run_id:"001",target_run_id:"002",restored_ticket_ids:["1","2"],selected_ticket_ids:["2"]}' > "$run_dir/restart.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> "$ORCHESTRATOR_PROJECT_ROOT/resume-workers.log"
printf 'resumed\n' > "resumed-$ORCHESTRATOR_TICKET_ID.txt"
SCRIPT

  run bash "$ORCHESTRATOR_REPO/resume.sh" 002 --verify low --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ "$(cat "$PROJECT_ROOT/resume-workers.log")" = "2" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(adapter_ticket_field 9 status)" = "Ready" ]
  [ "$(jq -r '.ticket_ids | join(",")' "$run_dir/ticket-cohort.json")" = "2" ]
}

@test "restart TERM trap rolls back the in-flight adapter mutation" {
  local plan_file
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"signal rollback","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/001/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",
    status:"planned",
    source_run_id:"001",
    restored_ticket_ids:["1"],
    selected_ticket_ids:["1"],
    failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[{id:"1",before_status:"Done",target_status:"Ready",target_failure_count:0,target_approval_entry:null}],
    applied_ticket_ids:[],
    in_flight_ticket_id:null,
    rolled_back_ticket_ids:[],
    unresolved_ticket_ids:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
    export RUN_ID RUN_DIR
    _adapter_operation_set_ticket_status() {
      local ticket_id="$1" status="$2" store_file="$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
      jq --arg id "$ticket_id" --arg status "$status" ".tickets |= map(if (.id | tostring) == \$id then .status = \$status else . end)" \
        "$store_file" > "$store_file.tmp"
      command mv "$store_file.tmp" "$store_file"
      if [[ "$status" == "Ready" && ! -f "$ORCHESTRATOR_ROOT/signal-sent" ]]; then
        : > "$ORCHESTRATOR_ROOT/signal-sent"
        kill -TERM "$$"
      fi
      printf "{}\n"
    }
    _restart_apply_plan "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -ne 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "rolled_back" ]
  [ "$(jq -r '.rolled_back_ticket_ids | join(",")' "$plan_file")" = "1" ]
}

@test "run restart validates selected dependencies against the restored queue before mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"reset dependency","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"selected dependent","description":"two","status":"Done","priority":"P1","size":"S","disciplines":["Core"],"dependencies":["1"]}
]}
JSON
  write_restart_source 001 '["1","2"]'

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --tickets 2 --dangerous --verify low --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Selected tickets have unmet dependencies"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_002)" ]
}

@test "run restart rejects missing snapshots and target branch collisions before mutation" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"guard restart","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"no authoritative ticket cohort snapshot"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]

  rm -rf "$ORCHESTRATOR_ROOT/runs/001"
  write_restart_source 001 '[]'
  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"empty ticket cohort snapshot"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]

  rm -rf "$ORCHESTRATOR_ROOT/runs/001"
  write_restart_source 001 '["1"]'
  git -C "$PROJECT_ROOT" branch g8ldfish_002 main
  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Restart target branch 'g8ldfish_002' already exists"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "run restart rolls back a mutation whose adapter response fails after applying it" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first ambiguous rollback","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"second ambiguous rollback","description":"two","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_restart_source 001 '["1","2"]'
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_AFTER_OPERATION='set_ticket_status'
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_AFTER_OCCURRENCES='2'

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Restart failed while restoring ticket #2"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "rolled_back" ]
  [ "$(jq -r '.rolled_back_ticket_ids | sort | join(",")' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "1,2" ]
  [ "$(jq -r '.unresolved_ticket_ids | length' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" -eq 0 ]
}

@test "run restart rejects an unavailable captured base before mutation" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"missing base","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}]}
JSON
  write_restart_source 001 '["1"]'
  jq '.base.commit = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' \
    "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json" > "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"original base commit"*"is unavailable"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_002)" ]
}

@test "run restart rolls back earlier status restoration when a later adapter mutation fails" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"rollback first","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"fail second","description":"two","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_restart_source 001 '["1","2"]'
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_OPERATION='set_ticket_status'
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_OCCURRENCES='2'

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Restart failed while restoring ticket #2"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "rolled_back" ]
  [ "$(jq -r '.applied_ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "1" ]
  [ "$(jq -r '.rolled_back_ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "1" ]
  [ "$(jq -r '.unresolved_ticket_ids | length' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" -eq 0 ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_002)" ]

  unset ORCHESTRATOR_TEST_ADAPTER_FAIL_OPERATION ORCHESTRATOR_TEST_ADAPTER_FAIL_OCCURRENCES
  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    _run_restart_static_preflight 001 ""
    printf "%s\n" "$RESTART_PREFLIGHT_TARGET_RUN_ID"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "003" ]
}

@test "run restart records unresolved status restoration when compensating rollback also fails" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"unresolved first","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"fail mutation and rollback","description":"two","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_restart_source 001 '["1","2"]'
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_OPERATION='set_ticket_status'
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_OCCURRENCES='2,3'

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "partial_failure" ]
  [ "$(jq -r '.unresolved_ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/002/restart.json")" = "1" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_002)" ]
}

@test "run restart rejects an older source when a newer authoritative cohort overlaps" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"overlapping source","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"disjoint source","description":"two","status":"Ready","priority":"P2","size":"S","disciplines":["Core"]}
]}
JSON
  write_restart_source 001 '["1"]'
  write_restart_source 002 '["1"]'

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"newer overlapping run cohort(s): 002"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Ready" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/003" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_003)" ]
}

@test "run restart detects archived overlap and fails closed on malformed newer cohorts" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"archived overlap","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}]}
JSON
  write_restart_source 001 '["1"]'
  write_restart_source 002 '["1"]'
  mkdir -p "$ORCHESTRATOR_ROOT/failed-runs/002-20260710-010000"
  mv "$ORCHESTRATOR_ROOT/runs/002" "$ORCHESTRATOR_ROOT/failed-runs/002-20260710-010000/run"

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"newer overlapping run cohort(s): 002"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/003" ]

  mv "$ORCHESTRATOR_ROOT/failed-runs/002-20260710-010000/run" "$ORCHESTRATOR_ROOT/runs/002"
  rm -rf "$ORCHESTRATOR_ROOT/failed-runs/002-20260710-010000"
  printf '{malformed\n' > "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json"
  rm -f "$ORCHESTRATOR_ROOT/runs/002/run.json" "$ORCHESTRATOR_ROOT/runs/002/summary.json" "$ORCHESTRATOR_ROOT/runs/002/state.json"
  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"newer overlapping run cohort(s): 002"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]

  write_restart_source 002 '["1"]'
  jq '.run_id = "001"' "$ORCHESTRATOR_ROOT/runs/002/run.json" > "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/run.json"
  jq '.run_id = "001"' "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json" > "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json"
  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"newer overlapping run cohort(s): 002"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]

  rm -f "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json" "$ORCHESTRATOR_ROOT/runs/002/run.json"
  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"newer overlapping run cohort(s): 002"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "restart local-state restoration reports an early atomic write failure" {
  local plan_json
  plan_json='{
    "failure_counts_before":{},
    "approval_pending_before":{"tickets":[]},
    "restored_ticket_ids":["1"],
    "tickets":[{"id":"1","target_failure_count":2,"target_approval_entry":null}]
  }'
  export RESTART_TEST_PLAN_JSON="$plan_json"
  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    restart_test_mv_calls=0
    mv() {
      restart_test_mv_calls=$((restart_test_mv_calls + 1))
      if [[ "$restart_test_mv_calls" -eq 1 ]]; then
        return 1
      fi
      command mv "$@"
    }
    _restart_restore_local_state "$RESTART_TEST_PLAN_JSON"
  '
  [ "$status" -ne 0 ]
}

@test "restart transaction records partial failure when local-state rollback cannot be restored" {
  local plan_file archived_plan
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"local rollback evidence","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]}]}
JSON
  plan_file="$ORCHESTRATOR_ROOT/runs/001/restart.json"
  mkdir -p "$(dirname "$plan_file")"
  jq -n '{
    schema_version:"1",
    status:"planned",
    restored_ticket_ids:["1"],
    selected_ticket_ids:["1"],
    failure_counts_before:{},
    approval_pending_before:{tickets:[]},
    tickets:[{
      id:"1",
      before_status:"Done",
      target_status:"Ready",
      target_failure_count:0,
      target_approval_entry:null
    }],
    applied_ticket_ids:[],
    rolled_back_ticket_ids:[],
    unresolved_ticket_ids:[]
  }' > "$plan_file"
  export RESTART_TEST_PLAN_FILE="$plan_file"

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    _restart_restore_local_state() { return 1; }
    _restart_restore_local_state_before() { return 1; }
    _restart_apply_plan "$RESTART_TEST_PLAN_FILE"
  '

  [ "$status" -eq 1 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.status' "$plan_file")" = "partial_failure" ]
  [ "$(jq -r '.local_state_rollback_ok' "$plan_file")" = "false" ]
  [ "$(jq -r '.rolled_back_ticket_ids | join(",")' "$plan_file")" = "1" ]

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _load_config
    _restart_recover_incomplete_transactions
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *"unresolved restart transaction blocks new work"* ]]

  run bash "$ORCHESTRATOR_REPO/clean.sh" --dangerous --quiet --json
  [ "$status" -eq 0 ]
  archived_plan="$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run/restart.json' -type f -print -quit)"
  [ -n "$archived_plan" ]
  [ "$(jq -r '.status' "$archived_plan")" = "abandoned_by_clean" ]
  [ "$(jq -r '.previous_status' "$archived_plan")" = "partial_failure" ]

  run bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json
  [ "$status" -eq 0 ]
}

@test "run restart requires dangerous confirmation and validates source ticket selection" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"restart guard","description":"one","status":"Done","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":9,"title":"outside cohort","description":"nine","status":"Ready","priority":"P2","size":"S","disciplines":["Core"]}
]}
JSON
  write_restart_source 001 '["1"]'

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"run --restart requires --dangerous"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --tickets 9 --dangerous --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Outside cohort: 9"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 9 status)" = "Ready" ]
}

@test "run help exposes the restart contract" {
  run bash "$ORCHESTRATOR_REPO/run.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--restart [run]"* ]]
  [[ "$output" == *"default: latest"* ]]
  [[ "$output" == *"Restore the complete source cohort"* ]]
}
