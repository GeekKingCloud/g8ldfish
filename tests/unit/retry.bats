#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'retried %s\n' "$ORCHESTRATOR_TICKET_ID" > "retried-$ORCHESTRATOR_TICKET_ID.txt"
SCRIPT
}

teardown() {
  teardown_test_repo
}

write_failed_run_summary() {
  local run_id="$1" ticket_id="$2" ids_json="${3:-}" base_commit="${4:-}" integration_branch integration_dir tickets_json
  if [[ -z "$ids_json" ]]; then
    ids_json="$(jq -nc --arg id "$ticket_id" '[$id]')"
  fi
  integration_branch="g8ldfish_${run_id}"
  integration_dir="$ORCHESTRATOR_ROOT/worktrees/$run_id/integration"
  [[ -n "$base_commit" ]] || base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/$run_id"
  if ! git -C "$PROJECT_ROOT" show-ref --verify --quiet "refs/heads/$integration_branch"; then
    git -C "$PROJECT_ROOT" branch "$integration_branch" main
  fi
  tickets_json="$(jq -c --argjson ids "$ids_json" '
    [$ids[] as $wanted
      | .tickets[]
      | (.id | tostring) as $id
      | select($id == $wanted)
      | {id:$id,title:(.title // ""),status:"Ready",failure_count:0,approval_entry:null}]
  ' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE")"
  jq -n \
    --arg run_id "$run_id" \
    --arg base_commit "$base_commit" \
    --argjson ids "$ids_json" \
    --argjson tickets "$tickets_json" \
    '{schema_version:"1",run_id:$run_id,captured_at:"2026-07-10T00:00:00Z",base:{ref:"main",commit:$base_commit},ticket_ids:$ids,tickets:$tickets}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/ticket-cohort.json"
  jq -n \
    --arg run_id "$run_id" \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/$run_id" \
    --arg integration_branch "$integration_branch" \
    --arg integration_dir "$integration_dir" \
    --arg base_commit "$base_commit" \
    --argjson ids "$ids_json" \
    '{
      run_id:$run_id,
      run_dir:$run_dir,
      integration_branch:$integration_branch,
      integration_dir:$integration_dir,
      integration_branch_established:true,
      ticket_cohort_file:($run_dir + "/ticket-cohort.json"),
      base:{ref:"main",commit:$base_commit},
      retry:null,
      rerun:null,
      execution:{schema_version:"1",ticket_ids:$ids,max_parallel:1,verification_level:"low",policy_mode:"approval-aware",backlog:false},
      recovery:{round:0,parent_run_id:null}
    }' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/run.json"
  jq -n \
    --arg run_id "$run_id" \
    --arg ticket_id "$ticket_id" \
    --arg integration_branch "$integration_branch" \
    '{status:"partial_failure",run_id:$run_id,integration_branch:$integration_branch,processed:[],failed:[$ticket_id],blocked:[]}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/summary.json"
}

@test "direct internal retry launch is rejected without an authenticated handoff" {
  run env G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_CONSUMED=true \
    bash "$ORCHESTRATOR_REPO/run.sh" --g8ldfish-internal-retry-launch --quiet --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"requires an authenticated retry command handoff"* ]]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "run snapshot cleanup marker cannot delete an unrelated file" {
  victim="$TEST_ROOT/unrelated-snapshot-victim.txt"
  printf 'keep\n' > "$victim"

  run env \
    G8LDFISH_RUN_SCRIPT_SNAPSHOT=true \
    G8LDFISH_RUN_SNAPSHOT_FILE="$victim" \
    G8LDFISH_RUN_SOURCE_DIR="$ORCHESTRATOR_REPO" \
    bash "$ORCHESTRATOR_REPO/run.sh" --help

  [ "$status" -eq 0 ]
  [ -f "$victim" ]
  [ "$(cat "$victim")" = "keep" ]
}

@test "retry rejects unknown options" {
  run bash "$ORCHESTRATOR_REPO/retry.sh" --not-a-real-option

  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option for retry: --not-a-real-option"* ]]
}

@test "retry rejects more than one run selector including explicit latest" {
  run bash "$ORCHESTRATOR_REPO/retry.sh" latest 12

  [ "$status" -eq 1 ]
  [[ "$output" == *"Only one run id may be provided"* ]]
}

@test "retry carries the source run integration commit into the fresh run" {
  local source_sha invocation_log
  invocation_log="$TEST_ROOT/retry-lineage-workers.log"
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"integrated foundation","description":"Create the foundation used by the dependent ticket.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"retry dependent work","description":"Continue from the integrated foundation.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"],"dependencies":["1"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s\n' "$ORCHESTRATOR_RUN_ID" "$ORCHESTRATOR_TICKET_ID" >> "$TEST_ROOT/retry-lineage-workers.log"
case "$ORCHESTRATOR_TICKET_ID" in
  1)
    printf 'foundation from run 001\n' > foundation.txt
    ;;
  2)
    test -f foundation.txt || {
      printf 'retry worker did not inherit foundation.txt\n' >&2
      exit 42
    }
    if [[ "$ORCHESTRATOR_RUN_ID" == '001' ]]; then
      printf 'force the source run to stop after ticket 1 integrates\n' >&2
      exit 43
    fi
    printf 'continued from inherited foundation\n' > continued.txt
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --parallel 2 --verify low --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "001" ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(printf '%s\n' "$output" | jq -r '.failed | join(",")')" = "2" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:foundation.txt)" = "foundation from run 001" ]
  source_sha="$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)"
  jq '.reason="product_behavior_failed"
      | .summary="Scoring loses an earlier success when two throws resolve together."
      | .recommended_fix="Process every throw-resolution event exactly once."
      | .agent_fix_prompt="Repair the multi-resolution scoring path and prove both result orders."' \
    "$ORCHESTRATOR_ROOT/runs/001/results/2.json" > "$ORCHESTRATOR_ROOT/runs/001/results/2.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/results/2.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/results/2.json"
  jq '.tickets += [{
    id:3,
    title:"later unrelated work",
    description:"This ticket was added after run 001 started.",
    status:"Backlog",
    type:"Task",
    priority:"P2",
    size:"S",
    disciplines:["Core"],
    accountable:[],
    dependencies:[],
    comments:[]
  }]' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" > "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE.tmp"
  mv "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE.tmp" "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:foundation.txt)" = "foundation from run 001" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:continued.txt)" = "continued from inherited foundation" ]
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$source_sha" g8ldfish_002
  [ "$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)" = "$source_sha" ]
  [ "$(grep -c '^001|1$' "$invocation_log")" -eq 1 ]
  [ "$(grep -c '^002|1$' "$invocation_log" || true)" -eq 0 ]
  [ "$(grep -c '^002|2$' "$invocation_log")" -eq 1 ]
  [ "$(grep -c '|3$' "$invocation_log" || true)" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(adapter_ticket_field 3 status)" = "Backlog" ]
  [ "$(jq -r '.ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json")" = "1,2" ]
  [ "$(jq -r '.ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json")" = "2" ]
  [ "$(jq -r '.retry.source_run_id' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "001" ]
  [ "$(jq -r '.retry.source_integration_branch' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "g8ldfish_001" ]
  [ "$(jq -r '.retry.source_commit' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "$source_sha" ]
  [ "$(jq -r '.execution.max_parallel' "$ORCHESTRATOR_ROOT/runs/002/run.json")" -eq 2 ]
  [ "$(jq -r '.execution.verification_level' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "low" ]
  [ "$(jq -r '.run_id' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "002" ]
  [ "$(jq -r '.base.commit' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "$(jq -r '.base.commit' "$ORCHESTRATOR_ROOT/runs/002/ticket-cohort.json")" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/002/retry-context/2.json")" = "product_behavior_failed" ]
  grep -Fq 'Process every throw-resolution event exactly once.' "$ORCHESTRATOR_ROOT/runs/002/tickets/2.attempt-1.prompt.md"
}

@test "retry fails before ticket mutation when execution metadata is invalid" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"invalid execution contract","description":"one","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  jq 'del(.execution.schema_version)' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid execution metadata"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]

  jq '.execution.schema_version="1" | .run_id="999"' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"
  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid execution metadata"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "retry fails before queue mutation when integrated source lineage is missing" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"missing source branch","description":"Do not retry without the integrated source branch.","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  jq '.integration_branch_established = false' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  jq -n --arg integrated_commit_sha "$(git -C "$PROJECT_ROOT" rev-parse main)" '{integrated_commit_sha:$integrated_commit_sha}' > "$ORCHESTRATOR_ROOT/runs/001/results/7.json"
  git -C "$PROJECT_ROOT" branch -D g8ldfish_001 > /dev/null

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"source branch 'g8ldfish_001' is missing"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry rejects recorded integrated commits missing from the source branch" {
  local result_worktree="$TEST_ROOT/mismatched-result" integrated_commit
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"mismatched integrated result","description":"Reject source branches that omit recorded integration commits.","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" worktree add -b mismatched-result "$result_worktree" main > /dev/null
  printf 'recorded elsewhere\n' > "$result_worktree/elsewhere.txt"
  git -C "$result_worktree" add elsewhere.txt
  git -C "$result_worktree" commit -m 'recorded integrated result' > /dev/null
  integrated_commit="$(git -C "$result_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$result_worktree" > /dev/null
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  jq -n --arg integrated_commit_sha "$integrated_commit" '{integrated_commit_sha:$integrated_commit_sha}' > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not contain recorded integrated commit '$integrated_commit'"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry fails if preparation removes a required source branch" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_failed_run_summary 001 1
  jq '.processed = ["1"]' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  lineage_json="$(_retry_source_lineage_before_prep_json 001)"
  git -C "$PROJECT_ROOT" branch -D g8ldfish_001 > /dev/null

  run _retry_source_lineage_after_prep_json "$lineage_json"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Retry preparation removed required source branch 'g8ldfish_001'"* ]]
}

@test "retry rejects a post-preparation source branch rewind" {
  local source_worktree="$TEST_ROOT/rewound-source"
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" worktree add "$source_worktree" g8ldfish_001 > /dev/null
  printf 'integrated before retry\n' > "$source_worktree/integrated.txt"
  git -C "$source_worktree" add integrated.txt
  git -C "$source_worktree" commit -m 'integrated retry source' > /dev/null
  lineage_json="$(_retry_source_lineage_before_prep_json 001)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null
  git -C "$PROJECT_ROOT" branch -f g8ldfish_001 main > /dev/null

  run _retry_source_lineage_after_prep_json "$lineage_json"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unrelated source commit"* ]]
}

@test "retry rejects an unexplained post-preparation source branch advance" {
  local source_worktree="$TEST_ROOT/advanced-source" lineage_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_failed_run_summary 001 1
  lineage_json="$(_retry_source_lineage_before_prep_json 001)"
  git -C "$PROJECT_ROOT" worktree add "$source_worktree" g8ldfish_001 > /dev/null
  printf 'unrelated advance\n' > "$source_worktree/unrelated.txt"
  git -C "$source_worktree" add unrelated.txt
  git -C "$source_worktree" commit -m 'unrelated source advance' > /dev/null
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null

  run _retry_source_lineage_after_prep_json "$lineage_json" '{}'

  [ "$status" -eq 1 ]
  [[ "$output" == *"not proven stale-attempt recovery"* ]]
}

@test "retry rejects an existing fresh target branch before queue mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"ambiguous retry target","description":"Do not mutate the queue when the new run branch already exists.","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" branch g8ldfish_002 main

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Retry target branch 'g8ldfish_002' already exists"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry rejects an older lineage when a newer run recorded integrated work" {
  local newer_worktree="$TEST_ROOT/newer-integration"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"older lineage failure","description":"Do not retry behind newer integrated work.","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  write_failed_run_summary 002 2
  git -C "$PROJECT_ROOT" worktree add "$newer_worktree" g8ldfish_002 > /dev/null
  printf 'newer integrated work\n' > "$newer_worktree/newer.txt"
  git -C "$newer_worktree" add newer.txt
  git -C "$newer_worktree" commit -m 'newer integrated work' > /dev/null
  git -C "$PROJECT_ROOT" worktree remove "$newer_worktree" > /dev/null
  jq '.processed = ["2"]' "$ORCHESTRATOR_ROOT/runs/002/summary.json" > "$ORCHESTRATOR_ROOT/runs/002/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/summary.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Run 001 is not the current integrated lineage"* ]]
  [[ "$output" == *"Run(s) 002 contain completed work"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/003" ]
}

@test "retry rejects a source branch that omits its inherited retry commit" {
  local source_worktree="$TEST_ROOT/inherited-source" source_sha
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"broken inherited lineage","description":"Reject a retry branch that lost its inherited base.","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" worktree add "$source_worktree" g8ldfish_001 > /dev/null
  printf 'must be inherited\n' > "$source_worktree/must-inherit.txt"
  git -C "$source_worktree" add must-inherit.txt
  git -C "$source_worktree" commit -m 'required inherited commit' > /dev/null
  source_sha="$(git -C "$source_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null
  write_failed_run_summary 002 1
  jq --arg source_sha "$source_sha" '
    .retry = {
      source_run_id:"001",
      source_integration_branch:"g8ldfish_001",
      source_commit:$source_sha,
      baseline_kind:"integration_branch"
    }
  ' "$ORCHESTRATOR_ROOT/runs/002/run.json" > "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/run.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 002 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not contain its inherited retry commit"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/003" ]
}

@test "retry uses the base commit when an empty source run lost its branch" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"empty source retry","description":"Retry from base because the source integrated no work.","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  jq '.integration_branch_established = false' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"
  git -C "$PROJECT_ROOT" branch -D g8ldfish_001 > /dev/null

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(jq -r '.retry.baseline_kind' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "base_branch" ]
  [ "$(jq -r '.retry.source_integration_branch // ""' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "" ]
  git -C "$PROJECT_ROOT" merge-base --is-ancestor main g8ldfish_002
}

@test "resume of a pre-worktree retry preserves the inherited source commit" {
  local source_worktree="$TEST_ROOT/chained-source" source_sha
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"Build Unreal prototype","description":"Create an Unreal Engine game prototype.","status":"Backlog","priority":"P1","size":"M","disciplines":["Game"]}
]}
JSON
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" worktree add "$source_worktree" g8ldfish_001 > /dev/null
  printf 'inherited retry baseline\n' > "$source_worktree/inherited.txt"
  git -C "$source_worktree" add inherited.txt
  git -C "$source_worktree" commit -m 'source work before chained retry' > /dev/null
  source_sha="$(git -C "$source_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "blocked" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_002)" ]
  [ "$(jq -r '.retry.source_commit' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "$source_sha" ]

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"continue inherited work","description":"Continue after the intermediate preflight failure.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
test -f inherited.txt || {
  printf 'chained retry lost inherited source work\n' >&2
  exit 45
}
printf 'continued chained retry\n' > chained.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/resume.sh" 002 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:inherited.txt)" = "inherited retry baseline" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:chained.txt)" = "continued chained retry" ]
  [ "$(jq -r '.retry.source_run_id' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "001" ]
  [ "$(jq -r '.retry.source_commit' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "$source_sha" ]
  [ "$(jq -r '.integration_branch_established' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "true" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_003)" ]
}

@test "resume rejects an existing retry branch that omits its recorded base commit" {
  local source_worktree="$TEST_ROOT/resume-source" source_sha
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"resume lineage guard","description":"Do not resume from an unrelated branch.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" worktree add "$source_worktree" g8ldfish_001 > /dev/null
  printf 'required resume base\n' > "$source_worktree/resume-base.txt"
  git -C "$source_worktree" add resume-base.txt
  git -C "$source_worktree" commit -m 'required resume source' > /dev/null
  source_sha="$(git -C "$source_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null
  git -C "$PROJECT_ROOT" branch g8ldfish_002 main
  mkdir -p "$ORCHESTRATOR_ROOT/worktrees/002"
  git -C "$PROJECT_ROOT" worktree add "$ORCHESTRATOR_ROOT/worktrees/002/integration" g8ldfish_002 > /dev/null
  write_failed_run_summary 002 1 '["1"]' "$source_sha"
  jq --arg source_sha "$source_sha" '
    .integration_branch_established=false
    | .retry={source_run_id:"001",source_integration_branch:"g8ldfish_001",source_commit:$source_sha,baseline_kind:"integration_branch"}
  ' "$ORCHESTRATOR_ROOT/runs/002/run.json" > "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/run.json"

  run bash "$ORCHESTRATOR_REPO/resume.sh" 002 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not contain recorded base commit '$source_sha'"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ -z "$(git -C "$PROJECT_ROOT" show g8ldfish_002:resume-base.txt 2>/dev/null || true)" ]
}

@test "retry of a pre-worktree retry creates a new run from the inherited commit" {
  local source_worktree="$TEST_ROOT/retry-chain-source" source_sha
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"retry inherited work","description":"Continue inherited work in another fresh run.","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" worktree add "$source_worktree" g8ldfish_001 > /dev/null
  printf 'retry inherited baseline\n' > "$source_worktree/retry-inherited.txt"
  git -C "$source_worktree" add retry-inherited.txt
  git -C "$source_worktree" commit -m 'retry inherited source' > /dev/null
  source_sha="$(git -C "$source_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null
  write_failed_run_summary 002 1 '["1"]' "$source_sha"
  git -C "$PROJECT_ROOT" branch -D g8ldfish_002 > /dev/null
  jq --arg source_sha "$source_sha" '
    .integration_branch_established=false
    | .retry={source_run_id:"001",source_integration_branch:"g8ldfish_001",source_commit:$source_sha,baseline_kind:"integration_branch"}
  ' "$ORCHESTRATOR_ROOT/runs/002/run.json" > "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/run.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
test -f retry-inherited.txt || exit 46
printf 'retry chain continued\n' > retry-chain.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/retry.sh" 002 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "003" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_003:retry-inherited.txt)" = "retry inherited baseline" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_003:retry-chain.txt)" = "retry chain continued" ]
  [ "$(jq -r '.retry.source_run_id' "$ORCHESTRATOR_ROOT/runs/003/run.json")" = "002" ]
  [ "$(jq -r '.retry.baseline_kind' "$ORCHESTRATOR_ROOT/runs/003/run.json")" = "inherited_retry" ]
  [ "$(jq -r '.retry.source_commit' "$ORCHESTRATOR_ROOT/runs/003/run.json")" = "$source_sha" ]
}

@test "retry defaults to the latest run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"old failure","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"latest failure","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":3,"title":"unrelated backlog","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  write_failed_run_summary 002 2

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "003" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(adapter_ticket_field 3 status)" = "Backlog" ]
}

@test "retry launches run with the current Bash instead of PATH bash" {
  local real_bash
  real_bash="$(command -v bash)"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"latest failure","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  setup_mock_command_path
  export REAL_BASH="$real_bash"
  export G8LDFISH_RUN_SCRIPT="$ORCHESTRATOR_REPO/run.sh"
  write_mock_command bash <<EOF
#!$real_bash
if [[ "\${1:-}" == "\$G8LDFISH_RUN_SCRIPT" ]]; then
  printf 'wrong bash selected\n' >&2
  exit 97
fi
exec "\$REAL_BASH" "\$@"
EOF

  run env PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" "$real_bash" "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [[ "$output" != *"wrong bash selected"* ]]
}

@test "retry non-verbose output summarizes prep without per-ticket cleanup chatter" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first retry","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"second retry","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1 '["1","2"]'
  jq '.failed = ["1", "2"]' \
    "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preparing retry from run 001."* ]]
  [[ "$output" == *"Retry source run 001 checked 2 ticket(s): 2 moved to Ready, 0 already Ready, 0 failure counter(s) cleared, 0 approval hold(s) cleared, 0 size bump(s)."* ]]
  [[ "$output" == *"Cleanup checked process/artifact state: 0 registered process record(s), 0 unregistered runtime process(es), run artifact archive: skipped (0), branch cleanup: skipped (0)."* ]]
  [[ "$output" == *"Retry prepared 2 ticket(s) from run 001; launching fresh run 002."* ]]
  [[ "$output" == *"Starting orchestration (parallel=1, verification=low, ticket_scope=1,2)."* ]]
  [[ "$output" == *"Loading 2 ticket detail(s) for this run."* ]]
  [[ "$output" != *"selected="* ]]
  [[ "$output" != *"Preparing ticket #1"* ]]
  [[ "$output" != *"Preparing ticket #2"* ]]
  [[ "$output" != *"Ticket #1 status set to Ready"* ]]
  [[ "$output" != *"Stopped 0 registered process record(s)."* ]]
  [[ "$output" != *"Archived 0 run artifact set(s)."* ]]
}

@test "retry surfaces adapter list failures without jq follow-on errors" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"adapter failure","description":"one","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  write_failed_run_summary 001 1
  export ORCHESTRATOR_TEST_ADAPTER_LIST_ERROR='adapter list unavailable'

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"adapter list unavailable"* ]]
  [[ "$output" != *"jq: invalid JSON text passed to --argjson"* ]]
}

@test "retry reuses the recorded verification level" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"latest failure","description":"one","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.verification_level')" = "low" ]
  [ "$(jq -r '.verification_level' "$ORCHESTRATOR_ROOT/runs/002/results/1.json")" = "low" ]
  [ "$(jq -r '.tickets["1"].verification.quality.status' "$ORCHESTRATOR_ROOT/runs/002/state.json")" = "skipped" ]
}

@test "retry preserves selected run scratch while launching a fresh run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"preserve scratch","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics" "$ORCHESTRATOR_ROOT/worktrees/001"
  printf 'temp\n' > "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics/temp.txt"
  git -C "$PROJECT_ROOT" worktree add "$ORCHESTRATOR_ROOT/worktrees/001/integration" g8ldfish_001 > /dev/null
  git -C "$PROJECT_ROOT" worktree add -b worker/1-preserve-scratch "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch" main > /dev/null
  printf 'worker evidence\n' > "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch/evidence.txt"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics/temp.txt" ]
  [ -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ -d "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch" ]
  [ -f "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch/evidence.txt" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run/summary.json' -type f -print -quit 2>/dev/null)" ]
}

@test "retry positional number selects a run id, not a ticket id" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":5,"title":"wrong run ticket","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":7,"title":"selected run ticket","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 005 5
  write_failed_run_summary 012 7

  run bash "$ORCHESTRATOR_REPO/retry.sh" 12 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "7" ]
  [ "$(adapter_ticket_field 5 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 7 status)" = "Done" ]
}

@test "retry includes every unfinished source-cohort ticket and excludes unrelated work" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":5,"title":"retry me","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":7,"title":"retry me too","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":9,"title":"prepare but do not run","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 5 '["5","7"]'
  jq '.failed=["5"] | .blocked=["7"]' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "5,7" ]
  [ "$(adapter_ticket_field 5 status)" = "Done" ]
  [ "$(adapter_ticket_field 7 status)" = "Done" ]
  [ "$(adapter_ticket_field 9 status)" = "Backlog" ]
}

@test "retry command recovers interrupted ticket preparation before launching new work" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"recover before retry","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" '.in_flight_ticket_id=$id' 1
  _adapter_operation_set_ticket_status 1 Ready
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["1"]
     | .applied_tickets = [{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null
     | .status="prepared_pending_handoff"
     | .target_run_id="002"'
  mkdir -p "$ORCHESTRATOR_ROOT/runs/002/runtime"
  printf 'abandoned\n' > "$ORCHESTRATOR_ROOT/runs/002/runtime/abandoned.txt"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(jq -r '.retry.source_run_id' "$ORCHESTRATOR_ROOT/runs/002/run.json")" = "001" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runs/002/runtime/abandoned.txt" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
  statuses="$(jq -sr '[.[] | select(.operation == "set_ticket_status") | .payload.status] | join(",")' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")"
  [[ "$statuses" == *"Backlog,Ready"* ]]
}

@test "retry recovery preserves a prepared handoff after target metadata owns it" {
  local base_commit
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"durable retry handoff","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" '.in_flight_ticket_id=$id' 1
  _adapter_operation_set_ticket_status 1 Ready
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["1"]
     | .applied_tickets = [{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null
     | .status="prepared_pending_handoff"
     | .target_run_id="002"'
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  write_failed_run_summary 002 1 '["1"]' "$base_commit"
  jq --arg source_commit "$base_commit" '
    .retry={source_run_id:"001",source_integration_branch:"g8ldfish_001",source_commit:$source_commit,baseline_kind:"integration_branch"}
  ' "$ORCHESTRATOR_ROOT/runs/002/run.json" > "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/run.json"

  run _clean_recover_incomplete_ticket_prep

  [ "$status" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/002/run.json" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
}

@test "retry command blocks when interrupted ticket preparation cannot roll back exactly" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"unrecoverable prep","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids = ["1"]
     | .applied_tickets = [{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null'
  write_backlog <<'JSON'
{"tickets":[]}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"could not be rolled back exactly"* ]]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json")" = "partial_failure" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry dangerous grants worker policy without deleting source-run diagnostics" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"dangerous retry","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  jq '.execution.policy_mode="dangerous"' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics"
  printf 'keep\n' > "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics/keep.txt"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
[[ "$ORCHESTRATOR_ACTIVE_POLICY_MODE" == "dangerous" ]]
printf 'dangerous\n' > dangerous-retry.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/retry.sh" --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics/keep.txt" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run/summary.json' -type f -print -quit 2>/dev/null)" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:dangerous-retry.txt)" = "dangerous" ]
}

@test "retry requires renewed dangerous authorization from a dangerous source run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"renew dangerous retry","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  jq '.execution.policy_mode="dangerous"' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"Pass --dangerous again to authorize retry"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry rejects a malformed source ticket cohort before mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"malformed cohort source","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  cat > "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json" <<'JSON'
{"schema_version":"1","run_id":"001","captured_at":"2026-07-10T00:00:00Z","ticket_ids":["1"],"tickets":[]}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid ticket cohort artifact"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry rejects a missing canonical ticket cohort before mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"missing cohort source","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  jq '.ticket_cohort_file = ".g8ldfish/internal/orchestrator/runs/001/ticket-cohort.json"' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"
  rm "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"declares a ticket cohort artifact, but it is missing"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry automatically moves all unfinished source-cohort tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"planned backlog","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1 '["1","2"]'
  jq '.blocked = ["2"]' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  run _clean_ticket_cohort_ids_json 001
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'sort | join(",")')" = "1,2" ]
  run _clean_ticket_candidates_json 001
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'sort | join(",")')" = "1,2" ]

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | sort | join(",")')" = "1,2" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
}

@test "retry rejects removed flags" {
  for flag in --run --move-ready --bump-size --size --yes --no-run --maxparallel --leave --tickets --ticket --backlog --scale --parallel --verify; do
    run bash "$ORCHESTRATOR_REPO/retry.sh" "$flag"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Unknown option for retry: $flag"* ]]
  done
}

@test "retry preserves failed-first priority and recorded cohort order" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":20,"title":"remaining first","description":"twenty","status":"Backlog","priority":"P1","size":"S"},
  {"id":3,"title":"failed priority","description":"three","status":"Backlog","priority":"P1","size":"S"},
  {"id":10,"title":"remaining last","description":"ten","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 3 '["20","3","10"]'
  jq '.blocked = ["20","10"]' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  run _clean_ticket_cohort_ids_json 001
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "20,3,10" ]
  _run_retry_prep
  [ "$(printf '%s\n' "$RETRY_SUMMARY_JSON" | jq -r '[.tickets[].id] | join(",")')" = "3,20,10" ]
}

@test "retry keeps provisionally integrated proof-blocked work unfinished" {
  local integrated_commit context_json
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"proof remains","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  integrated_commit="$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  jq -n \
    --arg commit "$integrated_commit" \
    '{
      id:"1",ticket_id:"1",status:"blocked",phase:"blocked",reason:"proof_inconclusive",
      recommended_next_step:"proof_blocked",integrated_commit_sha:$commit,integration_branch:"g8ldfish_001",
      provisional_integration:true,pending_proof:false,implementation_status:"complete",
      local_verification_status:"passed",proof_status:"blocked",unmet_proof:["Browser proof is incomplete."]
    }' > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config

  run _clean_unfinished_ticket_cohort_ids_json 001
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "1" ]
  context_json="$(_retry_context_json_for_ticket 001 1)"
  [ "$(printf '%s\n' "$context_json" | jq -r '.integrated_commit_sha')" = "$integrated_commit" ]
  [ "$(printf '%s\n' "$context_json" | jq -r '.provisional_integration')" = "true" ]
  [ "$(printf '%s\n' "$context_json" | jq -r '.proof_status')" = "blocked" ]
  printf '%s\n' "$context_json" > "$ORCHESTRATOR_ROOT/runs/001/retry-context.json"
  run _worker_retry_mode_for_result "$ORCHESTRATOR_ROOT/runs/001/retry-context.json" 1
  [ "$status" -eq 0 ]
  [ "$output" = "continue" ]
  run _worker_execution_phase_for_result "$ORCHESTRATOR_ROOT/runs/001/retry-context.json" continue
  [ "$status" -eq 0 ]
  [ "$output" = "proof_verify" ]
}

@test "retry treats sparse success artifacts as unfinished" {
  local integrated_commit
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"sparse success","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  integrated_commit="$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  jq -n --arg commit "$integrated_commit" '{
    id:"1",status:"success",phase:"completed",commit_sha:$commit,integrated_commit_sha:$commit
  }' > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config

  run _clean_unfinished_ticket_cohort_ids_json 001

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "1" ]
}

@test "retry preserves a proven already-satisfied completion" {
  local source_branch source_commit
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"already complete","description":"one","status":"Done","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  source_branch='g8ldfish_001'
  source_commit="$(git -C "$PROJECT_ROOT" rev-parse "$source_branch")"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  jq -n --arg branch "$source_branch" --arg assigned_base_sha "$source_commit" '{
    id:"1",status:"success",phase:"completed",reason:"already_satisfied",already_satisfied:true,
    completion_verdict:"complete",implementation_status:"complete",local_verification_status:"passed",
    cleanup_status:"complete",proof_status:"not_required",provisional_integration:false,pending_proof:false,
    unmet_acceptance:[],unmet_proof:[],integration_branch:$branch,assigned_base_sha:$assigned_base_sha
  }' > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config

  run _clean_unfinished_ticket_cohort_ids_json 001

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq 'length')" -eq 0 ]

  unrelated_commit="$(git -C "$PROJECT_ROOT" commit-tree "$(git -C "$PROJECT_ROOT" rev-parse "$source_commit^{tree}")" -m unrelated)"
  jq --arg assigned_base_sha "$unrelated_commit" '.assigned_base_sha=$assigned_base_sha' \
    "$ORCHESTRATOR_ROOT/runs/001/results/1.json" > "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  run _clean_unfinished_ticket_cohort_ids_json 001
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "1" ]
}

@test "retry exit guard restores prepared tickets before returning failure" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"guarded preparation","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" '.in_flight_ticket_id=$id' 1
  _adapter_operation_set_ticket_status 1 Ready
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids=["1"]
     | .applied_tickets=[{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null
     | .status="prepared_pending_handoff"
     | .target_run_id="002"'

  run bash -c '
    set -euo pipefail
    ORCHESTRATOR_DIR="$1"
    source "$ORCHESTRATOR_DIR/funcs/helpers.sh"
    _setup "$2"
    _load_config
    _clean_arm_retry_handoff_exit_guard
    exit 42
  ' bash "$ORCHESTRATOR_REPO" "$PROJECT_ROOT"

  [ "$status" -eq 42 ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
}

@test "retry exit guard never rolls back a committed handoff" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"committed handoff","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.status="committed" | .target_run_id="002"'

  run bash -c '
    set -euo pipefail
    ORCHESTRATOR_DIR="$1"
    source "$ORCHESTRATOR_DIR/funcs/helpers.sh"
    _setup "$2"
    _load_config
    _clean_arm_retry_handoff_exit_guard
    exit 42
  ' bash "$ORCHESTRATOR_REPO" "$PROJECT_ROOT"

  [ "$status" -eq 42 ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
}

@test "retry handoff recovery fails closed when adapter state drifted" {
  local base_commit
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"drifted handoff","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  _clean_begin_ticket_prep_transaction_json '["001"]' '["1"]' retry >/dev/null
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" '.in_flight_ticket_id=$id' 1
  _adapter_operation_set_ticket_status 1 Ready
  _clean_update_ticket_prep_transaction "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" \
    '.applied_ticket_ids=["1"]
     | .applied_tickets=[{id:"1",after:{status:"Ready",size:"S"}}]
     | .in_flight_ticket_id=null
     | .status="prepared_pending_handoff"
     | .target_run_id="002"'
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  write_failed_run_summary 002 1 '["1"]' "$base_commit"
  jq --arg source_commit "$base_commit" '
    .retry={source_run_id:"001",source_integration_branch:"g8ldfish_001",source_commit:$source_commit,baseline_kind:"integration_branch"}
  ' "$ORCHESTRATOR_ROOT/runs/002/run.json" > "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/002/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/002/run.json"
  _adapter_operation_set_ticket_status 1 Backlog

  run _clean_recover_incomplete_ticket_prep

  [ "$status" -eq 1 ]
  [[ "$output" == *"disagrees with current ticket or ledger state"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ -f "$ORCHESTRATOR_ROOT/runtime/ticket-prep.json" ]
}
