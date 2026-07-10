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
  local run_id="$1" ticket_id="$2" integration_branch integration_dir
  integration_branch="g8ldfish_${run_id}"
  integration_dir="$ORCHESTRATOR_ROOT/worktrees/$run_id/integration"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/$run_id"
  if ! git -C "$PROJECT_ROOT" show-ref --verify --quiet "refs/heads/$integration_branch"; then
    git -C "$PROJECT_ROOT" branch "$integration_branch" main
  fi
  jq -n \
    --arg run_id "$run_id" \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/$run_id" \
    --arg integration_branch "$integration_branch" \
    --arg integration_dir "$integration_dir" \
    '{
      run_id:$run_id,
      run_dir:$run_dir,
      integration_branch:$integration_branch,
      integration_dir:$integration_dir,
      integration_branch_established:true,
      retry:null,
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

@test "retry carries the source run integration commit into the fresh run" {
  local source_sha invocation_log
  invocation_log="$ORCHESTRATOR_ROOT/retry-lineage-workers.log"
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
printf '%s|%s\n' "$ORCHESTRATOR_RUN_ID" "$ORCHESTRATOR_TICKET_ID" >> "$ORCHESTRATOR_PROJECT_ROOT/.g8ldfish/internal/orchestrator/retry-lineage-workers.log"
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

  run bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "001" ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(printf '%s\n' "$output" | jq -r '.failed | join(",")')" = "2" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:foundation.txt)" = "foundation from run 001" ]
  source_sha="$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)"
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

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --backlog --verify low --quiet --json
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
  mkdir -p "$ORCHESTRATOR_ROOT/runs/002"
  jq -n \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/002" \
    --arg integration_dir "$ORCHESTRATOR_ROOT/worktrees/002/integration" \
    --arg source_sha "$source_sha" \
    '{
      run_id:"002",
      run_dir:$run_dir,
      integration_branch:"g8ldfish_002",
      integration_dir:$integration_dir,
      integration_branch_established:false,
      retry:{source_run_id:"001",source_integration_branch:"g8ldfish_001",source_commit:$source_sha,baseline_kind:"integration_branch"},
      recovery:{round:0,parent_run_id:null}
    }' > "$ORCHESTRATOR_ROOT/runs/002/run.json"
  jq -n '{status:"blocked",run_id:"002",integration_branch:"g8ldfish_002",processed:[],failed:[],blocked:["1"]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"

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
  mkdir -p "$ORCHESTRATOR_ROOT/runs/002"
  jq -n \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/002" \
    --arg integration_dir "$ORCHESTRATOR_ROOT/worktrees/002/integration" \
    --arg source_sha "$source_sha" \
    '{
      run_id:"002",
      run_dir:$run_dir,
      integration_branch:"g8ldfish_002",
      integration_dir:$integration_dir,
      integration_branch_established:false,
      retry:{source_run_id:"001",source_integration_branch:"g8ldfish_001",source_commit:$source_sha,baseline_kind:"integration_branch"},
      recovery:{round:0,parent_run_id:null}
    }' > "$ORCHESTRATOR_ROOT/runs/002/run.json"
  jq -n '{status:"partial_failure",run_id:"002",integration_branch:"g8ldfish_002",processed:[],failed:["1"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/002/summary.json"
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
  write_failed_run_summary 001 1
  jq '.failed = ["1", "2"]' \
    "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --backlog
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preparing retry from run 001."* ]]
  [[ "$output" == *"Retry source run 001 checked 2 ticket(s): 2 moved to Ready, 0 already Ready, 0 failure counter(s) cleared, 0 approval hold(s) cleared, 0 size bump(s)."* ]]
  [[ "$output" == *"Cleanup checked process/artifact state: 0 registered process record(s), 0 unregistered runtime process(es), run artifact archive: skipped (0), reset branch cleanup: skipped (0)."* ]]
  [[ "$output" == *"Retry prepared 2 ticket(s) from run 001; launching fresh run 002."* ]]
  [[ "$output" == *"Starting orchestration (parallel=1, verification=medium, ticket_scope=1,2)."* ]]
  [[ "$output" == *"Loading 2 ticket detail(s) for this run."* ]]
  [[ "$output" != *"selected="* ]]
  [[ "$output" != *"Preparing ticket #1"* ]]
  [[ "$output" != *"Preparing ticket #2"* ]]
  [[ "$output" != *"Ticket #1 status set to Ready"* ]]
  [[ "$output" != *"Stopped 0 registered process record(s)."* ]]
  [[ "$output" != *"Archived 0 run artifact set(s)."* ]]
}

@test "retry surfaces adapter list failures without jq follow-on errors" {
  write_failed_run_summary 001 1
  export ORCHESTRATOR_TEST_ADAPTER_LIST_ERROR='adapter list unavailable'

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"adapter list unavailable"* ]]
  [[ "$output" != *"jq: invalid JSON text passed to --argjson"* ]]
}

@test "retry passes verification level through to launched run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"latest failure","description":"one","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --verify low --quiet --json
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

@test "retry reports source cleanup failure after publishing fallback archive" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$ORCHESTRATOR_ROOT/runs/999"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/999/run"
  mkdir -p "$source_path"
  printf 'summary\n' > "$source_path/summary.json"
  setup_mock_command_path
  export RETRY_TEST_REAL_MV
  RETRY_TEST_REAL_MV="$(command -v mv)"
  export RETRY_TEST_SOURCE="$source_path"
  write_mock_command mv <<'SCRIPT'
#!/usr/bin/env bash
case "${1:-}" in
  "$RETRY_TEST_SOURCE")
    printf 'mv: cannot move %s: Permission denied\n' "$1" >&2
    exit 1
    ;;
esac
exec "$RETRY_TEST_REAL_MV" "$@"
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

@test "retry tickets flag limits the launched run to selected tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":5,"title":"retry me","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":7,"title":"retry me too","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":9,"title":"prepare but do not run","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  cat > "$ORCHESTRATOR_ROOT/runs/001/summary.json" <<'JSON'
{
  "status": "partial_failure",
  "run_id": "001",
  "failed": ["5", "7", "9"],
  "blocked": []
}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" --tickets 5,7 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "5,7" ]
  [ "$(adapter_ticket_field 5 status)" = "Done" ]
  [ "$(adapter_ticket_field 7 status)" = "Done" ]
  [ "$(adapter_ticket_field 9 status)" = "Backlog" ]
}

@test "retry tickets rejects ids outside the source run cohort before mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"source failure","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"later unrelated ticket","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --tickets 2 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside source run 001's recorded cohort: 2"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry tickets rejects completed source-run ids before mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"completed source ticket","description":"one","status":"Done","priority":"P1","size":"S"},
  {"id":2,"title":"unfinished source ticket","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 2
  jq '.processed = ["1"]' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --tickets 1 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"already completed in source run 001: 1"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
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

@test "retry rejects a missing declared ticket cohort before mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"missing cohort source","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  jq '.ticket_cohort_file = ".g8ldfish/internal/orchestrator/runs/001/ticket-cohort.json"' "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/run.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/run.json"

  run bash "$ORCHESTRATOR_REPO/retry.sh" 001 --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"declares a ticket cohort artifact, but it is missing"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry rejects structured stale recovery errors before mutation" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"stale recovery guard","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config

  run _retry_require_clean_stale_recovery '[{"status":"error","run_id":"001","ticket_id":"1","error":"simulated recovery failure"}]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Stale attempt recovery failed before retry mutation: simulated recovery failure"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry leave fails clearly when no source-run tickets remain" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"leave failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --leave --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"has no unfinished tickets left to retry"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
}

@test "retry rejects tickets with leave because the tickets could not be worked on" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"explicit leave","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --tickets 1 --leave --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot use --leave with --tickets"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "retry rejects conflicting backlog modes" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"conflicting modes","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --backlog --leave --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot combine --backlog and --leave."* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "retry backlog moves all source-run backlog tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"planned backlog","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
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

  run bash "$ORCHESTRATOR_REPO/retry.sh" --backlog --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | sort | join(",")')" = "1,2" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
}

@test "retry rejects removed flags" {
  for flag in --run --move-ready --bump-size --size --yes --no-run --maxparallel; do
    run bash "$ORCHESTRATOR_REPO/retry.sh" "$flag"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Unknown option for retry: $flag"* ]]
  done
}

@test "retry scale bumps timeout failures by one size tier" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_FAIL_BUFFER=9
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"timed out work","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  cat > "$ORCHESTRATOR_ROOT/runs/001/results/1.json" <<'JSON'
{"ticket_id":"1","reason":"agent_timed_out"}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" --scale --quiet --json
  [ "$status" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 1 size)" = "M" ]
  [ "$(grep '^WORKER_TIMEOUT_FAIL_BUFFER=' "$CONFIG_FILE" | tail -n 1)" = "WORKER_TIMEOUT_FAIL_BUFFER=9" ]
}

@test "retry scale repairs stale running timeout without a result file" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"stale timeout","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/logs" "$ORCHESTRATOR_ROOT/runs/001/tickets"
  cat > "$ORCHESTRATOR_ROOT/runs/001/state.json" <<'JSON'
{
  "run_id": "001",
  "tickets": {
    "1": {
      "id": "1",
      "title": "stale timeout",
      "phase": "implement",
      "attempt": 1,
      "next_action": "running"
    }
  }
}
JSON
  cat > "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json" <<'JSON'
{"id":1,"title":"stale timeout","description":"one","status":"Ready","priority":"P1","size":"S"}
JSON
  printf '[orchestrator] Worker ticket 1 hit its 1200s soft timeout. Entering a 120s wrap-up window.\n' > "$ORCHESTRATOR_ROOT/runs/001/logs/1.attempt-1.log"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --scale --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 1 size)" = "M" ]

  repaired_result="$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  [ -n "$repaired_result" ]
  [ -f "$repaired_result" ]
  [ "$(jq -r '.reason' "$repaired_result")" = "agent_timed_out" ]
  [ "$(jq -r '.evidence.synthetic_result' "$repaired_result")" = "true" ]
}

@test "retry scale fails loudly when a timeout failure is already XL" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"too large timeout","description":"one","status":"Backlog","priority":"P1","size":"XL"}
]}
JSON
  write_failed_run_summary 001 1
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  cat > "$ORCHESTRATOR_ROOT/runs/001/results/1.json" <<'JSON'
{"ticket_id":"1","reason":"agent_timed_out"}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" --scale --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot scale timeout-failed tickets beyond XL: 1"* ]]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 1 size)" = "XL" ]
}

@test "retry reset requires dangerous outside an interactive terminal" {
  local source_worktree="$TEST_ROOT/reset-source" source_sha
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"reset retry","description":"one","status":"In Progress","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  git -C "$PROJECT_ROOT" worktree add "$source_worktree" g8ldfish_001 > /dev/null
  printf 'preserved through reset\n' > "$source_worktree/reset-source.txt"
  git -C "$source_worktree" add reset-source.txt
  git -C "$source_worktree" commit -m 'integrated before reset retry' > /dev/null
  source_sha="$(git -C "$source_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"retry --reset requires --dangerous in non-interactive mode."* ]]

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --dangerous --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [ -d "$ORCHESTRATOR_ROOT/failed-runs" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_002:reset-source.txt)" = "preserved through reset" ]
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$source_sha" g8ldfish_002
}

@test "retry reset prepares only the selected source-run cohort by default" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"old failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"latest failed backlog","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":3,"title":"unrelated backlog","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  write_failed_run_summary 002 2

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --dangerous --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | sort | join(",")')" = "2" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(adapter_ticket_field 3 status)" = "Backlog" ]
}

@test "retry reset leave does not move failed backlog tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"old failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"latest failed backlog","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  write_failed_run_summary 002 2

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --dangerous --leave --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"has no unfinished tickets left to retry"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/003" ]
}
