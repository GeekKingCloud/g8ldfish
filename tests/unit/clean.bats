#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

write_timeout_run() {
  local run_id="$1" ticket_id="$2"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/$run_id/results" "$ORCHESTRATOR_ROOT/runs/$run_id/tickets"
  jq -n \
    --arg run_id "$run_id" \
    --arg ticket_id "$ticket_id" \
    '{status:"partial_failure",run_id:$run_id,failed:[$ticket_id],blocked:[]}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/summary.json"
  jq -n \
    --arg id "$ticket_id" \
    '{id:$id,title:"timed out work",status:"failed",reason:"agent_timed_out",recommended_next_step:"retry_continue"}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/results/${ticket_id}.json"
  jq -n \
    --arg id "$ticket_id" \
    '{id:$id,title:"timed out work"}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/tickets/${ticket_id}.json"
}

write_clean_cohort() {
  local run_id="$1" ticket_ids_json="$2" base_commit ticket_id tickets_json='[]'
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/$run_id/tickets"
  while IFS= read -r ticket_id; do
    ticket_id="${ticket_id//$'\r'/}"
    [[ -n "$ticket_id" ]] || continue
    tickets_json="$(jq -nc --argjson existing "$tickets_json" --arg id "$ticket_id" '$existing + [{id:$id,title:("ticket " + $id),status:"Backlog",failure_count:0,approval_entry:null}]')"
    jq -n --arg id "$ticket_id" '{id:$id,title:("ticket " + $id)}' > "$ORCHESTRATOR_ROOT/runs/$run_id/tickets/$ticket_id.json"
  done < <(printf '%s\n' "$ticket_ids_json" | jq -r '.[]')
  jq -n \
    --arg run_id "$run_id" \
    --arg captured_at '2026-07-11T00:00:00Z' \
    --arg base_commit "$base_commit" \
    --argjson ticket_ids "$ticket_ids_json" \
    --argjson tickets "$tickets_json" \
    '{schema_version:"1",run_id:$run_id,captured_at:$captured_at,base:{ref:"main",commit:$base_commit},ticket_ids:$ticket_ids,tickets:$tickets}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/ticket-cohort.json"
  jq -n \
    --arg run_id "$run_id" \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/$run_id" \
    --arg branch "g8ldfish_${run_id}" \
    --arg integration_dir "$ORCHESTRATOR_ROOT/worktrees/$run_id/integration" \
    --arg base_commit "$base_commit" \
    --argjson ticket_ids "$ticket_ids_json" \
    '{run_id:$run_id,run_dir:$run_dir,integration_branch:$branch,integration_dir:$integration_dir,integration_branch_established:true,ticket_cohort_file:($run_dir + "/ticket-cohort.json"),base:{ref:"main",commit:$base_commit},retry:null,rerun:null,execution:{schema_version:"1",ticket_ids:$ticket_ids,max_parallel:1,verification_level:"low",policy_mode:"approval-aware",backlog:false},recovery:{round:0,parent_run_id:null}}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/run.json"
}

@test "clean requires dangerous outside an interactive terminal" {
  run bash "$ORCHESTRATOR_REPO/clean.sh" --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"clean requires --dangerous in non-interactive mode."* ]]
}

@test "clean keep requires a selector value" {
  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep --dangerous --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"clean --keep requires latest or a run id."* ]]
}

@test "clean rejects removed ticket preparation flags" {
  for flag in --backlog --scale; do
    run bash "$ORCHESTRATOR_REPO/clean.sh" "$flag"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Unknown option for clean: $flag"* ]]
  done
}

@test "clean resolves repeated comma and space separated keep selectors from one snapshot" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001" "$ORCHESTRATOR_ROOT/runs/002" "$ORCHESTRATOR_ROOT/runs/003"

  run _clean_resolve_kept_run_ids_json '["1","002","2","latest"]' '["001","002","003"]'

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "001,002,003" ]
}

@test "clean eligibility excludes finalized runs unless completed is requested" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  snapshot='[{"id":"001","finalization_state":"finalized"},{"id":"002","finalization_state":"unfinished"},{"id":"003","finalization_state":"unknown"}]'

  [ "$(_clean_eligible_run_ids_json "$snapshot" false | jq -r 'join(",")')" = "002,003" ]
  [ "$(_clean_eligible_run_ids_json "$snapshot" true | jq -r 'join(",")')" = "001,002,003" ]
}

@test "clean latest resolves against all active runs and explicitly keeping finalized is harmless" {
  write_backlog <<'JSON'
{"tickets":[]}
JSON
  write_clean_cohort 001 '[]'
  write_clean_cohort 002 '[]'
  jq -n '{status:"blocked",backlog_complete:false,run_id:"001",processed:[],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n '{status:"completed",backlog_complete:true,run_id:"002",processed:[],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"

  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep latest --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_ids | join(",")')" = "001" ]
  [ "$(printf '%s\n' "$output" | jq -r '.protected_run_ids | join(",")')" = "002" ]
  [ "$(printf '%s\n' "$output" | jq -r '.explicit_kept_run_ids | join(",")')" = "002" ]
  [ "$(printf '%s\n' "$output" | jq -r '.kept_run_ids | join(",")')" = "002" ]
  [ "$(printf '%s\n' "$output" | jq -r '.declined_run_ids | join(",")')" = "" ]
  [ "$(printf '%s\n' "$output" | jq -r '.automatically_excluded_run_ids | join(",")')" = "" ]
  [ "$(printf '%s\n' "$output" | jq -e 'has("kept_run_id")')" = "false" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "interactive clean prompts once per eligible unkept run and declines protect runs" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  prompt_log="$TEST_ROOT/clean-prompts.log"
  _clean_prompt_yes_no() {
    printf '%s\n' "$1" >> "$prompt_log"
    [[ "$1" == *"002"* ]]
  }

  selection_json="$(_clean_interactive_run_selection_json '["001","002","003"]' '["003"]')"

  [ "$(printf '%s\n' "$selection_json" | jq -r '.clean_run_ids | join(",")')" = "002" ]
  [ "$(printf '%s\n' "$selection_json" | jq -r '.declined_run_ids | join(",")')" = "001" ]
  [ "$(wc -l < "$prompt_log" | tr -d ' ')" -eq 2 ]
}

@test "clean rejects an unknown kept run before cleanup mutation" {
  local record_file
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"unchanged","description":"one","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  write_clean_cohort 001 '["1"]'
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  jq -n '{pid:999999,run_id:"001",agent_id:"001-1",phase:"implement",process_status:"running",process_identity:"proc:gone"}' > "$record_file"

  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep 999 --dangerous --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"Run 999 is not active and cannot be kept."* ]]
  [ -f "$record_file" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/failed-runs" ]
}

@test "clean validates every keep selector before process ticket or run mutation" {
  local record_file
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"unchanged","description":"one","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  write_clean_cohort 001 '["1"]'
  write_clean_cohort 002 '["1"]'
  jq -n '{status:"partial_failure",run_id:"001",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n '{status:"partial_failure",run_id:"002",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  jq -n '{pid:999999,run_id:"001",agent_id:"001-1",phase:"implement",process_status:"running",process_identity:"proc:gone"}' > "$record_file"

  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep 1,002 --keep 999 --dangerous --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"Run 999 is not active and cannot be kept."* ]]
  [ -f "$record_file" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/failed-runs" ]
}

@test "clean ignores malformed ticket cohorts because cleanup is history-only" {
  local record_file
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"unchanged","description":"one","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  write_clean_cohort 001 '["1"]'
  printf '{}\n' > "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  jq -n '{pid:999999,run_id:"001",agent_id:"001-1",phase:"implement",process_status:"running",process_identity:"proc:gone"}' > "$record_file"

  run bash "$ORCHESTRATOR_REPO/clean.sh" --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ ! -f "$record_file" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ -d "$ORCHESTRATOR_ROOT/failed-runs" ]
}

@test "clean reports repeated kept runs without parsing their ticket cohorts" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"protected one","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"protected two","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":3,"title":"cleaned three","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_clean_cohort 001 '["1"]'
  write_clean_cohort 002 '["2"]'
  printf '{}\n' > "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"
  printf '{}\n' > "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json"
  write_clean_cohort 003 '["1","2","3"]'
  jq -n '{status:"partial_failure",run_id:"001",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n '{status:"partial_failure",run_id:"002",failed:["2"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
  jq -n '{status:"partial_failure",run_id:"003",failed:["1","2","3"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/003/summary.json"
  mkdir -p "$ORCHESTRATOR_ROOT/failed-runs/unrelated/run"
  jq -n '{status:"partial_failure",source_run_id:"004",target_run_id:"005",restored_ticket_ids:["9"]}' > "$ORCHESTRATOR_ROOT/failed-runs/unrelated/run/rerun.json"
  git -C "$PROJECT_ROOT" branch g8ldfish_001 main
  git -C "$PROJECT_ROOT" branch g8ldfish_002 main

  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep 1,002 --keep 2 --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.kept_run_ids | join(",")')" = "001,002" ]
  [ "$(printf '%s\n' "$output" | jq -r 'has("kept_ticket_ids")')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_ids | join(",")')" = "003" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 3 status)" = "Backlog" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/003" ]
}

@test "clean keep rejects a partial rerun that overlaps protected state" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"protected","description":"one","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  write_clean_cohort 001 '["1"]'
  write_clean_cohort 002 '["1"]'
  jq -n '{status:"partial_failure",run_id:"002",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
  jq -n '{status:"partial_failure",source_run_id:"001",target_run_id:"003",restored_ticket_ids:["1"],applied_ticket_ids:["1"]}' > "$ORCHESTRATOR_ROOT/runs/001/rerun.json"
  git -C "$PROJECT_ROOT" branch g8ldfish_002 main

  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep 002 --dangerous --quiet --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"overlaps protected clean state"* ]]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/rerun.json")" = "partial_failure" ]
}

@test "clean keep tolerates malformed retained cohorts when transaction evidence is unrelated" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"selected","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"retained","description":"two","status":"Done","priority":"P1","size":"S"}
]}
JSON
  write_clean_cohort 001 '["1"]'
  write_clean_cohort 002 '["2"]'
  printf '{}\n' > "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json"
  jq -n '{status:"partial_failure",run_id:"001",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n '{status:"completed",backlog_complete:true,run_id:"002",processed:["2"],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
  jq -n '{status:"partial_failure",source_run_id:"001",target_run_id:"003",restored_ticket_ids:["1"],applied_ticket_ids:["1"]}' > "$ORCHESTRATOR_ROOT/runs/001/rerun.json"

  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep 002 --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ "$(cat "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json")" = "{}" ]
  archived_plan="$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run/rerun.json' -type f -print -quit)"
  [ "$(jq -r '.status' "$archived_plan")" = "abandoned_by_clean" ]
}

@test "clean keep refuses unregistered retained-run processes" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  _runtime_cleanup_unregistered_processes_json() {
    jq -n '[{kind:"unregistered_runtime",pid:424242,run_id:"002",match_reason:"runs_path:node_runtime",action:"matched"}]'
  }

  run _clean_assert_no_unregistered_kept_processes 002

  [ "$status" -eq 1 ]
  [[ "$output" == *"unregistered or unscoped live g8ldfish runtime processes"* ]]
}

@test "clean keep latest preserves complete retry state while archiving older history" {
  local kept_record kept_worktree base_commit tree kept_commit
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"kept overlap","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"old timeout","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_clean_cohort 001 '["1","2"]'
  write_clean_cohort 002 '["1"]'
  jq -n '{status:"partial_failure",run_id:"001",failed:["1","2"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n '{status:"partial_failure",run_id:"002",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results" "$ORCHESTRATOR_ROOT/runs/002/tmp/keep" "$ORCHESTRATOR_ROOT/runtime/processes"
  jq -n '{id:"1",status:"failed",reason:"agent_timed_out"}' > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  jq -n '{id:"2",status:"failed",reason:"agent_timed_out"}' > "$ORCHESTRATOR_ROOT/runs/001/results/2.json"
  printf 'keep\n' > "$ORCHESTRATOR_ROOT/runs/002/tmp/keep/data.txt"
  printf '{"1":3,"2":2}\n' > "$ORCHESTRATOR_ROOT/failure-counts.json"
  printf '{"tickets":[{"id":"1","run_id":"002","reason":"keep"},{"id":"2","run_id":"001","reason":"clean"}]}\n' > "$ORCHESTRATOR_ROOT/approval-pending.json"
  kept_record="$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  jq -n '{pid:999999,run_id:"002",agent_id:"002-1",phase:"implement",process_status:"running",process_identity:"proc:gone"}' > "$kept_record"
  git -C "$PROJECT_ROOT" branch g8ldfish_001 main
  git -C "$PROJECT_ROOT" branch g8ldfish_002 main
  git -C "$PROJECT_ROOT" worktree add "$ORCHESTRATOR_ROOT/worktrees/001/integration" g8ldfish_001 > /dev/null
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  tree="$(git -C "$PROJECT_ROOT" rev-parse 'main^{tree}')"
  kept_commit="$(printf 'retained integration work\n' | git -C "$PROJECT_ROOT" commit-tree "$tree" -p "$base_commit")"
  git -C "$PROJECT_ROOT" update-ref refs/heads/g8ldfish_002 "$kept_commit"
  kept_worktree="$ORCHESTRATOR_ROOT/worktrees/002/1-kept"
  git -C "$PROJECT_ROOT" worktree add -b worker/1-kept "$kept_worktree" main > /dev/null
  run bash "$ORCHESTRATOR_REPO/clean.sh" --keep latest --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.kept_run_ids | join(",")')" = "002" ]
  [ "$(printf '%s\n' "$output" | jq -r 'has("kept_ticket_ids")')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_ids | join(",")')" = "001" ]
  [ "$(printf '%s\n' "$output" | jq -r 'has("tickets")')" = "false" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 1 size)" = "S" ]
  [ "$(jq -r '.["1"]' "$ORCHESTRATOR_ROOT/failure-counts.json")" -eq 3 ]
  [ "$(jq -r '[.tickets[] | select((.id | tostring) == "1")] | length' "$ORCHESTRATOR_ROOT/approval-pending.json")" -eq 1 ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 size)" = "S" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/002/tmp/keep/data.txt" ]
  [ -d "$kept_worktree" ]
  [ -f "$kept_record" ]
  git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/worker/1-kept
  git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/g8ldfish_002
  ! git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/g8ldfish_001
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ -n "$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run/summary.json' -print -quit)" ]
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  [ "$(_clean_resolve_kept_run_id 2)" = "002" ]
  retry_lineage_json="$(_retry_source_lineage_before_prep_json 002)"
  _retry_validate_lineage_head 002 "$(printf '%s\n' "$retry_lineage_json" | jq -r '.source_commit_before_prep')"
  [ "$(printf '%s\n' "$retry_lineage_json" | jq -r '.source_run_id')" = "002" ]
  [ "$(_clean_unfinished_ticket_cohort_ids_json 002 | jq -r 'join(",")')" = "1" ]

  run bash "$ORCHESTRATOR_REPO/retry.sh" 002 --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "003" ]
  [ "$(jq -r '.retry.source_run_id' "$ORCHESTRATOR_ROOT/runs/003/run.json")" = "002" ]
  [ "$(jq -r '.retry.source_commit' "$ORCHESTRATOR_ROOT/runs/003/run.json")" = "$kept_commit" ]
}

@test "clean rejects conflicting integration metadata before archival or branch deletion" {
  write_backlog <<'JSON'
{"tickets":[]}
JSON
  write_clean_cohort 001 '[]'
  jq -n '{status:"blocked",run_id:"001",integration_branch:"other_001",failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  git -C "$PROJECT_ROOT" branch g8ldfish_001 main
  git -C "$PROJECT_ROOT" branch other_001 main

  run bash "$ORCHESTRATOR_REPO/clean.sh" --dangerous --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"conflicting integration branches"* ]]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ ! -d "$ORCHESTRATOR_ROOT/failed-runs" ]
  git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/g8ldfish_001
  git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/other_001
}

@test "clean defaults to unfinished and unknown runs" {
  write_backlog <<'JSON'
{"tickets":[]}
JSON
  write_clean_cohort 001 '[]'
  write_clean_cohort 002 '[]'
  write_clean_cohort 003 '[]'
  jq -n '{status:"completed",backlog_complete:true,run_id:"001",processed:[],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n '{status:"blocked",backlog_complete:false,run_id:"002",processed:[],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
  jq -n '{status:"future_status",run_id:"003",processed:[],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/003/summary.json"

  run bash "$ORCHESTRATOR_REPO/clean.sh" --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_ids | join(",")')" = "002,003" ]
  [ "$(printf '%s\n' "$output" | jq -r '.kept_run_ids | join(",")')" = "" ]
  [ "$(printf '%s\n' "$output" | jq -r '.protected_run_ids | join(",")')" = "001" ]
  [ "$(printf '%s\n' "$output" | jq -r '.automatically_excluded_run_ids | join(",")')" = "001" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/003" ]
}

@test "clean completed preserves finalized integration branches while deleting abandoned ones" {
  write_backlog <<'JSON'
{"tickets":[]}
JSON
  write_clean_cohort 001 '[]'
  write_clean_cohort 002 '[]'
  jq -n '{status:"completed",backlog_complete:true,run_id:"001",processed:[],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n '{status:"blocked",backlog_complete:false,run_id:"002",processed:[],failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  jq -n --arg base_commit "$base_commit" '{run_id:"002",integration_branch:"oldfish_002",integration_branch_established:true,base:{ref:"main",commit:$base_commit}}' > "$ORCHESTRATOR_ROOT/runs/002/run.json"
  git -C "$PROJECT_ROOT" branch g8ldfish_001 main
  git -C "$PROJECT_ROOT" branch oldfish_002 main
  git -C "$PROJECT_ROOT" worktree add "$ORCHESTRATOR_ROOT/worktrees/002/integration" oldfish_002 > /dev/null

  run bash "$ORCHESTRATOR_REPO/clean.sh" --completed --dangerous --quiet --json

  [ "$status" -eq 0 ]
  git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/g8ldfish_001
  ! git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/oldfish_002
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ "$(printf '%s\n' "$output" | jq -r '.actions.deleted_branches | join(",")')" = "oldfish_002" ]
}

@test "clean archives run artifacts without preparing tickets" {
  local archived_run_dir
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"timed out work","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"plain backlog","description":"two","status":"Backlog","priority":"P1","size":"M"}
]}
JSON
  write_timeout_run 001 1
  printf '{"1":4,"2":2}\n' > "$ORCHESTRATOR_ROOT/failure-counts.json"
  printf '{"tickets":[{"id":"1","run_id":"001","reason":"approval"}]}\n' > "$ORCHESTRATOR_ROOT/approval-pending.json"
  failure_before="$(jq -S -c . "$ORCHESTRATOR_ROOT/failure-counts.json")"
  approval_before="$(jq -S -c . "$ORCHESTRATOR_ROOT/approval-pending.json")"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tmp/cache" "$ORCHESTRATOR_ROOT/worktrees/001"
  printf 'cache\n' > "$ORCHESTRATOR_ROOT/runs/001/tmp/cache/data.txt"
  git -C "$PROJECT_ROOT" worktree add -b worker/1-timed-out-work "$ORCHESTRATOR_ROOT/worktrees/001/1-timed-out-work" main > /dev/null

  run bash "$ORCHESTRATOR_REPO/clean.sh" --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r 'has("tickets")')" = "false" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 1 size)" = "S" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 size)" = "M" ]
  [ "$(jq -S -c . "$ORCHESTRATOR_ROOT/failure-counts.json")" = "$failure_before" ]
  [ "$(jq -S -c . "$ORCHESTRATOR_ROOT/approval-pending.json")" = "$approval_before" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001" ]
  [ -d "$ORCHESTRATOR_ROOT/failed-runs" ]
  archived_run_dir="$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run' -type d | head -n 1)"
  [ -n "$archived_run_dir" ]
  [ -f "$archived_run_dir/tmp.omitted.txt" ]
  [ ! -e "$archived_run_dir/tmp" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/runs" -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null)" ]
}

@test "clean leaves ticket state unchanged when archive publication fails" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"timed out work","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"plain backlog","description":"two","status":"Backlog","priority":"P1","size":"M"}
]}
JSON
  write_timeout_run 001 1

  _clean_stage_run_evidence_json() {
    jq -n '[{
      ok:false,
      run_id:"001",
      archive_dir:"/archive",
      artifacts:[{
        ok:false,
        artifact:"run",
        source:"/source",
        error:"locked"
      }]
    }]'
  }

  run _clean_prepare_all_runs_json all false

  [ "$status" -eq 1 ]
  [[ "$output" == *"Clean could not fully archive selected run artifacts."* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
}

@test "archive copy fallback omits run tmp artifacts" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$ORCHESTRATOR_ROOT/runs/source-run"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/source-run/run"
  mkdir -p "$source_path/logs" "$source_path/tmp/heavy-cache"
  mkdir -p "$(dirname "$dest_path")"
  printf 'summary\n' > "$source_path/summary.json"
  printf 'log\n' > "$source_path/logs/1.log"
  printf 'cache\n' > "$source_path/tmp/heavy-cache/cache.bin"
  export CLEAN_TEST_REAL_MV
  CLEAN_TEST_REAL_MV="$(command -v mv)"
  setup_mock_command_path
  export CLEAN_TEST_SOURCE="$source_path"
  write_mock_command mv <<'SCRIPT'
#!/usr/bin/env bash
case "${1:-}" in
  "$CLEAN_TEST_SOURCE")
    printf 'mv: cannot move %s: Permission denied\n' "$1" >&2
    exit 1
    ;;
esac
exec "$CLEAN_TEST_REAL_MV" "$@"
SCRIPT
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '0\n'
SCRIPT

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"
  PATH="$TEST_ORIGINAL_PATH"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "copied_removed" ]
  [ -f "$dest_path/summary.json" ]
  [ -f "$dest_path/logs/1.log" ]
  [ -f "$dest_path/tmp.omitted.txt" ]
  [ ! -e "$dest_path/tmp" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/failed-runs/source-run" -maxdepth 1 -name 'run.tmp.omitted.*' -type d -print -quit)" ]
  [ ! -e "$source_path" ]
}

@test "clean refreshes staged evidence after recovery before destructive finalization" {
  local staged_json refreshed_json archive_file
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_clean_cohort 001 '[]'
  printf '{"phase":"before"}\n' > "$ORCHESTRATOR_ROOT/runs/001/state.json"

  staged_json="$(_clean_stage_run_evidence_json '["001"]')"
  archive_file="$(printf '%s\n' "$staged_json" | jq -r '.[0].archive_dir')/run/state.json"
  [ "$(jq -r '.phase' "$archive_file")" = "before" ]

  printf '{"phase":"recovered"}\n' > "$ORCHESTRATOR_ROOT/runs/001/state.json"
  refreshed_json="$(_clean_refresh_staged_run_evidence_json "$staged_json")"

  [ "$(printf '%s\n' "$refreshed_json" | jq -r '.[0].ok')" = "true" ]
  [ "$(printf '%s\n' "$refreshed_json" | jq -r '.[0].artifacts[0].action')" = "refreshed_copy" ]
  [ "$(jq -r '.phase' "$archive_file")" = "recovered" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "archive copy fallback succeeds when locked run tmp must be retained" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$ORCHESTRATOR_ROOT/runs/source-run"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/source-run/run"
  mkdir -p "$source_path/logs" "$source_path/results" "$source_path/tmp/locked-cache"
  mkdir -p "$(dirname "$dest_path")"
  printf 'summary\n' > "$source_path/summary.json"
  printf 'log\n' > "$source_path/logs/1.log"
  printf '{"ok":true}\n' > "$source_path/results/1.json"
  printf 'cache\n' > "$source_path/tmp/locked-cache/cache.bin"
  export CLEAN_TEST_REAL_MV CLEAN_TEST_REAL_RM
  CLEAN_TEST_REAL_MV="$(command -v mv)"
  CLEAN_TEST_REAL_RM="$(command -v rm)"
  setup_mock_command_path
  export CLEAN_TEST_SOURCE="$source_path"
  export CLEAN_TEST_TMP="$source_path/tmp"
  write_mock_command mv <<'SCRIPT'
#!/usr/bin/env bash
case "${1:-}" in
  "$CLEAN_TEST_SOURCE"|"$CLEAN_TEST_TMP")
    printf 'mv: cannot move %s: Permission denied\n' "$1" >&2
    exit 1
    ;;
esac
exec "$CLEAN_TEST_REAL_MV" "$@"
SCRIPT
  write_mock_command rm <<'SCRIPT'
#!/usr/bin/env bash
last_arg="${@: -1}"
case "$last_arg" in
  "$CLEAN_TEST_TMP")
    printf 'rm: cannot remove %s: Permission denied\n' "$last_arg" >&2
    exit 1
    ;;
esac
exec "$CLEAN_TEST_REAL_RM" "$@"
SCRIPT
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '0\n'
SCRIPT

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"
  PATH="$TEST_ORIGINAL_PATH"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "copied_retained_tmp" ]
  [ "$(normalize_logged_path "$(printf '%s\n' "$archive_json" | jq -r '.retained_tmp_path')")" = "$(normalize_logged_path "$source_path/tmp")" ]
  [ -f "$dest_path/summary.json" ]
  [ -f "$dest_path/logs/1.log" ]
  [ -f "$dest_path/results/1.json" ]
  [ -f "$dest_path/tmp.omitted.txt" ]
  [ ! -e "$dest_path/tmp" ]
  [ -d "$source_path/tmp" ]
  [ ! -e "$source_path/summary.json" ]
  [ ! -e "$source_path/logs" ]
  [ ! -e "$source_path/results" ]
}

@test "archive helper refuses sources outside g8ldfish runtime archive boundaries" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$TEST_ROOT/not-g8ldfish-runtime"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/001/run"
  mkdir -p "$source_path"
  printf 'keep\n' > "$source_path/file.txt"

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "unsafe_archive_path" ]
  [ -f "$source_path/file.txt" ]
  [ ! -e "$dest_path" ]
}

@test "clean includes unregistered runtime process cleanup before archive" {
  local prep_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  _runtime_cleanup_unregistered_processes_json() {
    jq -n '[{
      kind:"unregistered_runtime",
      pid:12345,
      parent_pid:null,
      run_id:"001",
      match_reason:"runs_path:node_runtime",
      command:"node .g8ldfish/internal/orchestrator/runs/001/tmp/server.js",
      action:"terminated"
    }]'
  }
  _clean_stage_run_evidence_json() {
    jq -n '[{ok:true,run_id:"001",archive_dir:"/archive",artifacts:[],cleaned_worktrees:[]}]'
  }
  _clean_refresh_staged_run_evidence_json() {
    printf '%s\n' "$1"
  }
  _clean_finalize_staged_run_artifacts_json() {
    jq -n '[{ok:true,run_id:"001",archive_dir:"/archive",artifacts:[],cleaned_worktrees:[],integration_branch_deleted:false}]'
  }

  prep_json="$(_clean_prepare_all_runs_json failed false)"

  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes_count')" = "1" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.unregistered_processes_count')" = "1" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes[0].kind')" = "unregistered_runtime" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes[0].match_reason')" = "runs_path:node_runtime" ]
}

@test "clean never signals a reused pid from an agent-exited handoff" {
  local record_file stopped_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/$$.json"
  jq -n --arg pid "$$" '{
    pid:($pid | tonumber),
    run_id:"001",
    agent_id:"001-1",
    phase:"implement",
    process_status:"agent_exited"
  }' > "$record_file"
  _signal_pid_tree() {
    printf 'signalled\n' > "$TEST_ROOT/unexpected-signal"
  }

  stopped_json="$(_clean_stop_registered_process_file_json "$record_file")"

  [ "$(printf '%s\n' "$stopped_json" | jq -r '.action')" = "stale_record_removed" ]
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.live')" = "false" ]
  [ ! -f "$TEST_ROOT/unexpected-signal" ]
  [ ! -f "$record_file" ]
}

@test "clean fails before ticket mutation when a runtime process cannot stop" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"blocked cleanup","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  _runtime_cleanup_unregistered_processes_json() {
    jq -n '[{
      kind:"unregistered_runtime",
      pid:12345,
      parent_pid:null,
      run_id:"001",
      match_reason:"runs_path:node_runtime",
      command:"node .g8ldfish/internal/orchestrator/runs/001/tmp/server.js",
      action:"stop_failed"
    }]'
  }
  _clean_stage_run_evidence_json() {
    printf 'called\n' > "$TEST_ROOT/unexpected-archive"
    jq -n '[]'
  }

  run _clean_prepare_all_runs_json failed false

  [ "$status" -ne 0 ]
  [[ "$output" == *"ticket state was not changed"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -f "$TEST_ROOT/unexpected-archive" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
}

@test "clean does not run stale-attempt mutation when process quiescence fails" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"stale recovery guard","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  _runtime_cleanup_unregistered_processes_json() {
    jq -n '[{kind:"unregistered_runtime",pid:12345,run_id:"001",action:"stop_failed"}]'
  }
  _stale_attempt_recover_runs_json() {
    printf 'called\n' > "$TEST_ROOT/unexpected-stale-recovery"
    _adapter_operation_set_ticket_status 1 Ready
    jq -n '[]'
  }

  run _clean_prepare_all_runs_json failed false

  [ "$status" -ne 0 ]
  [ ! -f "$TEST_ROOT/unexpected-stale-recovery" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "clean preserves stale process identity when recovery returns a semantic error" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  record_file="$TEST_ROOT/stale-process.json"
  printf '{}\n' > "$record_file"
  _clean_ticket_plan_json() { printf '{"ticket_ids":[],"scale_ids":[]}\n'; }
  _runtime_cleanup_unregistered_processes_json() { printf '[]\n'; }
  _clean_stop_run_processes_json() {
    if [[ "${2:-false}" != 'true' ]]; then
      rm -f "$record_file"
    fi
    printf '[]\n'
  }
  _stale_attempt_recover_runs_json() {
    printf '[{"status":"error","run_id":"001","ticket_id":"1","reason":"recovery_failed"}]\n'
  }

  run _clean_prepare_runs_json '["001"]' '[]' failed false true clean false true false '[]' false

  [ "$status" -ne 0 ]
  [ -f "$record_file" ]
  [[ "$output" == *'"status":"error"'* ]]
}

@test "clean validates an invalid scale request before stopping runtime processes" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"oversized timeout","description":"one","status":"Backlog","priority":"P1","size":"XL"}
]}
JSON
  write_timeout_run 001 1
  _runtime_cleanup_unregistered_processes_json() {
    printf 'called\n' > "$TEST_ROOT/unexpected-runtime-stop"
    jq -n '[]'
  }

  run _clean_prepare_all_runs_json failed true

  [ "$status" -ne 0 ]
  [[ "$output" == *"Cannot scale timeout-failed tickets beyond XL: 1"* ]]
  [ ! -f "$TEST_ROOT/unexpected-runtime-stop" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "clean preserves a registered process record when termination cannot be verified" {
  local record_file stopped_json process_identity
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  sleep 30 &
  CLEAN_TEST_PID="$!"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/$CLEAN_TEST_PID.json"
  process_identity="$(_process_identity_token "$CLEAN_TEST_PID")"
  jq -n --arg pid "$CLEAN_TEST_PID" --arg process_identity "$process_identity" '{
    pid:($pid | tonumber),
    run_id:"001",
    agent_id:"001-1",
    phase:"implement",
    process_status:"running",
    process_identity:$process_identity
  }' > "$record_file"
  _signal_pid_tree() { return 0; }
  _wait_for_background_command() { return 1; }

  stopped_json="$(_clean_stop_registered_process_file_json "$record_file")"

  process_was_live='false'
  kill -0 "$CLEAN_TEST_PID" && process_was_live='true'
  kill "$CLEAN_TEST_PID" 2>/dev/null || true
  wait "$CLEAN_TEST_PID" 2>/dev/null || true
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.action')" = "stop_failed" ]
  [ -f "$record_file" ]
  [ "$process_was_live" = "true" ]
}

@test "clean refuses to signal a live PID whose registry identity does not match" {
  local record_file stopped_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  sleep 30 &
  CLEAN_TEST_PID="$!"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/$CLEAN_TEST_PID.json"
  jq -n --arg pid "$CLEAN_TEST_PID" '{
    pid:($pid | tonumber),
    run_id:"001",
    agent_id:"001-1",
    phase:"implement",
    process_status:"running",
    process_identity:"proc:not-this-process"
  }' > "$record_file"
  _signal_pid_tree() {
    printf 'signalled\n' > "$TEST_ROOT/unexpected-signal"
  }

  stopped_json="$(_clean_stop_registered_process_file_json "$record_file")"

  process_was_live='false'
  kill -0 "$CLEAN_TEST_PID" && process_was_live='true'
  kill "$CLEAN_TEST_PID" 2>/dev/null || true
  wait "$CLEAN_TEST_PID" 2>/dev/null || true
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.action')" = "reused_record_removed" ]
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.identity_error')" = "process_identity_mismatch" ]
  [ ! -f "$TEST_ROOT/unexpected-signal" ]
  [ ! -f "$record_file" ]
  [ "$process_was_live" = "true" ]
}

@test "clean fails closed when a live registered process identity cannot be read" {
  local record_file stopped_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  sleep 30 &
  CLEAN_TEST_PID="$!"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/$CLEAN_TEST_PID.json"
  jq -n --arg pid "$CLEAN_TEST_PID" '{
    pid:($pid | tonumber),run_id:"001",agent_id:"001-1",phase:"implement",
    process_status:"running",process_identity:"proc:expected"
  }' > "$record_file"
  _process_identity_status() { printf 'unverified\n'; }
  _signal_pid_tree() { printf 'signalled\n' > "$TEST_ROOT/unexpected-signal"; }

  stopped_json="$(_clean_stop_registered_process_file_json "$record_file")"

  kill "$CLEAN_TEST_PID" 2>/dev/null || true
  wait "$CLEAN_TEST_PID" 2>/dev/null || true
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.action')" = "stop_failed" ]
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.identity_error')" = "unverified" ]
  [ ! -f "$TEST_ROOT/unexpected-signal" ]
  [ -f "$record_file" ]
}

@test "clean revalidates registered process identity before KILL escalation" {
  local record_file stopped_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  sleep 30 &
  CLEAN_TEST_PID="$!"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/$CLEAN_TEST_PID.json"
  jq -n --arg pid "$CLEAN_TEST_PID" '{
    pid:($pid | tonumber),run_id:"001",agent_id:"001-1",phase:"implement",
    process_status:"running",process_identity:"proc:expected"
  }' > "$record_file"
  _process_identity_status() {
    if [[ ! -f "$TEST_ROOT/identity-checked" ]]; then
      : > "$TEST_ROOT/identity-checked"
      printf 'matched\n'
    else
      printf 'mismatched\n'
    fi
  }
  _signal_pid_tree() { printf '%s\n' "$2" >> "$TEST_ROOT/signals"; }
  _wait_for_background_command() { return 1; }

  stopped_json="$(_clean_stop_registered_process_file_json "$record_file")"

  kill "$CLEAN_TEST_PID" 2>/dev/null || true
  wait "$CLEAN_TEST_PID" 2>/dev/null || true
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.action')" = "terminated" ]
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.identity_error')" = "post_term_pid_reuse" ]
  [ "$(cat "$TEST_ROOT/signals")" = "TERM" ]
}

@test "shared clean prep can preserve an explicit retry ticket scope" {
  local prep_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"selected retry","description":"one","status":"In Progress","priority":"P1","size":"S"},
  {"id":2,"title":"other failed work","description":"two","status":"In Progress","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:["1","2"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  prep_json="$(_clean_prepare_retry_runs_json '["001"]' '["1"]' leave false retry)"

  [ "$(printf '%s\n' "$prep_json" | jq -r '.tickets | map(.id) | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "In Progress" ]
}

@test "retry ticket preparation rolls back every selected ticket and local hold" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first rollback","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"second rollback","description":"two","status":"Backlog","priority":"P1","size":"M"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:["1","2"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  printf '{"1":2,"2":3}\n' > "$ORCHESTRATOR_ROOT/failure-counts.json"
  cat > "$ORCHESTRATOR_ROOT/approval-pending.json" <<'JSON'
{"tickets":[
  {"id":"1","run_id":"001","reason":"approval one"},
  {"id":"2","run_id":"001","reason":"approval two"}
]}
JSON
  failure_before="$(jq -S -c '.' "$ORCHESTRATOR_ROOT/failure-counts.json")"
  approval_before="$(jq -S -c '.' "$ORCHESTRATOR_ROOT/approval-pending.json")"
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_OPERATION=set_ticket_status
  export ORCHESTRATOR_TEST_ADAPTER_FAIL_OCCURRENCES=2

  run _clean_prepare_retry_runs_json '["001"]' '["1","2"]' selected false retry

  [ "$status" -ne 0 ]
  [[ "$output" == *"All ticket state was rolled back"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 1 size)" = "S" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 size)" = "M" ]
  [ "$(jq -S -c '.' "$ORCHESTRATOR_ROOT/failure-counts.json")" = "$failure_before" ]
  [ "$(jq -S -c '.' "$ORCHESTRATOR_ROOT/approval-pending.json")" = "$approval_before" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
  [ "$(jq -s '[.[] | select(.operation == "post_ticket_comment")] | length' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")" -eq 0 ]
}

@test "clean recovers an interrupted ticket preparation before new work" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"interrupted prep","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  printf '{"1":2}\n' > "$ORCHESTRATOR_ROOT/failure-counts.json"
  printf '{"tickets":[{"id":"1","run_id":"001","reason":"approval"}]}\n' > "$ORCHESTRATOR_ROOT/approval-pending.json"
  transaction_json="$(_clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry)"
  [ "$(printf '%s\n' "$transaction_json" | jq -r '.status')" = "preparing" ]
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" '.in_flight_ticket_id=$id' 1
  _adapter_operation_set_ticket_status 1 Ready
  _adapter_operation_set_ticket_size 1 M
  _adapter_operation_clear_ticket_failures 1
  _approval_pending_remove 1
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["1"]
     | .applied_tickets = [{id:"1",after:{status:"Ready",size:"M"}}]
     | .in_flight_ticket_id=null'
  _runtime_cleanup_unregistered_processes_json() { printf '[]\n'; }

  _clean_recover_incomplete_ticket_prep

  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 1 size)" = "S" ]
  [ "$(_adapter_operation_get_ticket_failures 1)" -eq 2 ]
  [ "$(_approval_pending_has_id 1)" = "true" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
}

@test "ticket preparation rollback preserves unrelated concurrent ledger updates" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"selected rollback","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"unrelated update","description":"two","status":"Ready","priority":"P2","size":"M"}
]}
JSON
  printf '{"1":2}\n' > "$ORCHESTRATOR_ROOT/failure-counts.json"
  printf '{"tickets":[{"id":"1","run_id":"001","reason":"selected"}]}\n' > "$ORCHESTRATOR_ROOT/approval-pending.json"
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" '.in_flight_ticket_id=$id' 1
  _adapter_operation_set_ticket_status 1 Ready
  _adapter_operation_clear_ticket_failures 1
  _approval_pending_remove 1
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["1"]
     | .applied_tickets = [{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null'
  _adapter_operation_set_ticket_failures 2 7
  jq '.tickets += [{"id":"2","run_id":"other","reason":"concurrent"}]' \
    "$ORCHESTRATOR_ROOT/approval-pending.json" > "$ORCHESTRATOR_ROOT/approval-pending.json.tmp"
  mv "$ORCHESTRATOR_ROOT/approval-pending.json.tmp" "$ORCHESTRATOR_ROOT/approval-pending.json"

  rollback_json="$(_clean_rollback_ticket_prep_transaction_json "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json")"

  [ "$(printf '%s\n' "$rollback_json" | jq -r '.status')" = "rolled_back" ]
  [ "$(_adapter_operation_get_ticket_failures 1)" -eq 2 ]
  [ "$(_adapter_operation_get_ticket_failures 2)" -eq 7 ]
  [ "$(_approval_pending_has_id 1)" = "true" ]
  [ "$(_approval_pending_has_id 2)" = "true" ]
}

@test "ticket preparation rollback preserves concurrent changes to an applied ticket" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"selected drift","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _adapter_operation_set_ticket_status 1 Ready
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["1"]
     | .applied_tickets = [{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null'
  _adapter_operation_set_ticket_status 1 "In Progress"

  rollback_json="$(_clean_rollback_ticket_prep_transaction_json "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json")"

  [ "$(printf '%s\n' "$rollback_json" | jq -r '.status')" = "partial_failure" ]
  [ "$(printf '%s\n' "$rollback_json" | jq -r '.unresolved_ticket_ids | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
}

@test "ticket preparation rollback rechecks an applied ticket immediately before compensation" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"late selected drift","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _adapter_operation_set_ticket_status 1 Ready
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["1"]
     | .applied_tickets = [{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null'
  : > "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"
  _adapter_operation_get_ticket() {
    local ticket_id="$1" tmp_file
    tmp_file="${ORCHESTRATOR_TEST_ADAPTER_STORE_FILE}.tmp"
    jq -c --arg id "$ticket_id" '
      .tickets |= map(if (.id | tostring) == $id then .status = "In Progress" else . end)
    ' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" > "$tmp_file"
    mv "$tmp_file" "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
    jq -c --arg id "$ticket_id" '.tickets[] | select((.id | tostring) == $id)' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
  }

  rollback_json="$(_clean_rollback_ticket_prep_transaction_json "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json")"

  [ "$(printf '%s\n' "$rollback_json" | jq -r '.status')" = "partial_failure" ]
  [ "$(printf '%s\n' "$rollback_json" | jq -r '.unresolved_ticket_ids | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(jq -s '[.[] | select(.operation == "set_ticket_status")] | length' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")" -eq 0 ]
}

@test "ticket preparation rollback reverses actual application order without lexical sorting" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":2,"title":"first applied","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":10,"title":"second applied","description":"ten","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  _clean_begin_ticket_prep_transaction_json '["001"]' '["2","10"]' retry >/dev/null
  _adapter_operation_set_ticket_status 2 Ready
  _adapter_operation_set_ticket_status 10 Ready
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["2","10"]
     | .applied_tickets = [
         {id:"2",after:{status:"Ready",size:"S"}},
         {id:"10",after:{status:"Ready",size:"S"}}
       ]
     | .in_flight_ticket_id=null'
  : > "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"

  rollback_json="$(_clean_rollback_ticket_prep_transaction_json "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json")"

  [ "$(printf '%s\n' "$rollback_json" | jq -r '.status')" = "rolled_back" ]
  restored_order="$(jq -sr '[.[] | select(.operation == "set_ticket_status") | .payload.ticket_id] | join(",")' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")"
  [ "$restored_order" = "10,2" ]
}

@test "clean reports source cleanup failure after publishing fallback archive" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$ORCHESTRATOR_ROOT/runs/999"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/999/run"
  mkdir -p "$source_path"
  printf 'summary\n' > "$source_path/summary.json"
  setup_mock_command_path
  export CLEAN_TEST_REAL_MV
  CLEAN_TEST_REAL_MV="$(command -v mv)"
  export CLEAN_TEST_SOURCE="$source_path"
  write_mock_command mv <<'SCRIPT'
#!/usr/bin/env bash
case "${1:-}" in
  "$CLEAN_TEST_SOURCE")
    printf 'mv: cannot move %s: Permission denied\n' "$1" >&2
    exit 1
    ;;
esac
exec "$CLEAN_TEST_REAL_MV" "$@"
SCRIPT
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '0\n'
SCRIPT
  _clean_remove_archive_source() {
    printf 'rm: cannot remove %s: Permission denied\n' "$1" > "$2"
    return 1
  }

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "source_remove_failed" ]
  [ -d "$source_path" ]
  [ -f "$dest_path/summary.json" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/failed-runs/999" -maxdepth 1 -name 'run.copying.*' -print -quit 2>/dev/null)" ]
}
