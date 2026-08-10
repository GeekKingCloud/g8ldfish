#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

run_agent_task_helper() {
  local command="$1"
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" TEST_ROOT="$TEST_ROOT" COMMAND="$command" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _load_config
    eval "$COMMAND"
  '
}

@test "agent task prompt assembly includes markdown asset text and file contract" {
  printf '{"task":"prompt_assembly_test"}\n' > "$TEST_ROOT/request.json"

  run_agent_task_helper '
    set -euo pipefail
    for asset in \
      prompts/tasks/SCAN.md \
      "$(_agent_task_scan_sufficiency_prompt_asset)" \
      "$(_agent_task_ticket_contract_prompt_asset)" \
      "$(_agent_task_completion_prompt_asset)" \
      "$(_agent_task_quality_review_prompt_asset)" \
      "$(_agent_task_orchestrator_brief_prompt_asset)" \
      "$(_agent_task_pr_draft_prompt_asset)" \
      "$(_agent_task_follow_up_comment_prompt_asset)"
    do
      prompt_file="$TEST_ROOT/$(basename "$asset").assembled.md"
      _agent_task_write_prompt "$prompt_file" "$asset" "$TEST_ROOT/request.json" "$TEST_ROOT/output.json"
      grep -q "Write exactly one JSON object" "$prompt_file"
      grep -q "## Task Files" "$prompt_file"
      grep -q "$TEST_ROOT/request.json" "$prompt_file"
      grep -q "$TEST_ROOT/output.json" "$prompt_file"
      grep -q "Discover and read every project-owned" "$prompt_file"
      grep -q "Do not mutate g8ldfish state files" "$prompt_file"
    done
  '
  [ "$status" -eq 0 ]
}

@test "agent task launch scopes git safe directories to its standalone worktree" {
  printf '{"task":"git_safe_directory"}\n' > "$TEST_ROOT/request.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
test "$GIT_CONFIG_KEY_0" = "safe.directory"
test "$GIT_CONFIG_VALUE_0" != "*"
env | grep '^GIT_CONFIG_VALUE_' | sort > "$ORCHESTRATOR_PROJECT_ROOT/agent-task-git-values.txt"
printf '{"ok":true,"summary":"git config captured"}\n' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
SCRIPT

  run_agent_task_helper '
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    export ORCHESTRATOR_TEST_RUN_TICKET_CONTRACT_ASSESSMENT_BODY=1
    mkdir -p "$RUN_DIR" "$TEST_ROOT/task-worktree"
    _agent_task_run \
      ticket_contract_assessment \
      prompts/tasks/TICKET_CONTRACT_ASSESS.md \
      "$TEST_ROOT/request.json" \
      "$TEST_ROOT/output.json" \
      "$TEST_ROOT/prompt.md" \
      "$TEST_ROOT/task.log" \
      "$TEST_ROOT/task-worktree" \
      30
  '
  [ "$status" -eq 0 ]
  grep -Fq "GIT_CONFIG_VALUE_0=$TEST_ROOT/task-worktree" "$TEST_ROOT/task-worktree/agent-task-git-values.txt"
  ! grep -Fq "$PROJECT_ROOT" "$TEST_ROOT/task-worktree/agent-task-git-values.txt"
  ! grep -Fq "$ORCHESTRATOR_ROOT/runs/001" "$TEST_ROOT/task-worktree/agent-task-git-values.txt"
  ! grep -Eq '^GIT_CONFIG_VALUE_[0-9]+=\*$' "$TEST_ROOT/task-worktree/agent-task-git-values.txt"
}

@test "agent task launch sanitizes ambient policy and worker-only writable grants" {
  printf '{"task":"policy_isolation"}\n' > "$TEST_ROOT/request.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
jq -nc \
  --arg policy "${ORCHESTRATOR_ACTIVE_POLICY_MODE:-}" \
  --arg requests "${ORCHESTRATOR_REQUESTS_DIR:-}" \
  --arg temp_root "${ORCHESTRATOR_TEMP_ROOT:-}" \
  --arg scratch "${ORCHESTRATOR_TICKET_SCRATCHPAD_DIR:-}" \
  --arg changelog "${ORCHESTRATOR_AGENT_CHANGELOG_FILE:-}" \
  '{ok:true,policy:$policy,requests:$requests,temp_root:$temp_root,scratch:$scratch,changelog:$changelog}' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
SCRIPT

  run_agent_task_helper '
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    export ORCHESTRATOR_TEST_RUN_TICKET_CONTRACT_ASSESSMENT_BODY=1
    export ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous
    export ORCHESTRATOR_REQUESTS_DIR="$TEST_ROOT/injected-requests"
    export ORCHESTRATOR_TEMP_ROOT="$TEST_ROOT/injected-temp"
    export ORCHESTRATOR_TICKET_SCRATCHPAD_DIR="$TEST_ROOT/injected-scratch"
    export ORCHESTRATOR_AGENT_CHANGELOG_FILE="$TEST_ROOT/injected-changelog"
    mkdir -p "$RUN_DIR" "$TEST_ROOT/task-worktree"
    _agent_task_run scan prompts/tasks/SCAN.md "$TEST_ROOT/request.json" "$TEST_ROOT/output.json" "$TEST_ROOT/prompt.md" "$TEST_ROOT/task.log" "$TEST_ROOT/task-worktree" 30
  '

  [ "$status" -eq 0 ]
  [ "$(jq -r '.policy' "$TEST_ROOT/output.json")" = "approval-aware" ]
  [ "$(jq -r '[.requests,.temp_root,.scratch,.changelog] | all(. == "")' "$TEST_ROOT/output.json")" = "true" ]
}

@test "agent task launch rejects a symlinked output parent" {
  printf '{"task":"linked_output"}\n' > "$TEST_ROOT/request.json"
  mkdir -p "$TEST_ROOT/external-output" "$TEST_ROOT/task-worktree"
  ln -s "$TEST_ROOT/external-output" "$PROJECT_ROOT/task-output-link"

  run_agent_task_helper '
    _agent_task_run scan prompts/tasks/SCAN.md "$TEST_ROOT/request.json" "$PROJECT_ROOT/task-output-link/output.json" "$TEST_ROOT/prompt.md" "$TEST_ROOT/task.log" "$TEST_ROOT/task-worktree" 30
  '

  [ "$status" -ne 0 ]
  [[ "$output" == *"symbolic-link path"* ]]
  [ ! -e "$TEST_ROOT/external-output/output.json" ]
}

@test "agent task launch gives repeated same-second tasks unique agent ids" {
  printf '{"task":"unique_agent_id"}\n' > "$TEST_ROOT/request.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_AGENT_ID" >> "$ORCHESTRATOR_PROJECT_ROOT/agent-task-ids.txt"
printf '{"ok":true,"summary":"agent id captured"}\n' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
SCRIPT

  run_agent_task_helper '
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    export ORCHESTRATOR_TEST_RUN_TICKET_CONTRACT_ASSESSMENT_BODY=1
    mkdir -p "$RUN_DIR" "$TEST_ROOT/task-worktree"
    _agent_task_run ticket_contract_assessment prompts/tasks/TICKET_CONTRACT_ASSESS.md "$TEST_ROOT/request.json" "$TEST_ROOT/output-1.json" "$TEST_ROOT/prompt-1.md" "$TEST_ROOT/task-1.log" "$TEST_ROOT/task-worktree" 30
    _agent_task_run ticket_contract_assessment prompts/tasks/TICKET_CONTRACT_ASSESS.md "$TEST_ROOT/request.json" "$TEST_ROOT/output-2.json" "$TEST_ROOT/prompt-2.md" "$TEST_ROOT/task-2.log" "$TEST_ROOT/task-worktree" 30
  '
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_ROOT/task-worktree/agent-task-ids.txt" | tr -d ' ')" = "2" ]
  [ "$(sort -u "$TEST_ROOT/task-worktree/agent-task-ids.txt" | wc -l | tr -d ' ')" = "2" ]
}

@test "agent task directory allocation does not reuse claimed task directories" {
  run_agent_task_helper '
    task_root="$TEST_ROOT/agent-tasks"
    first="$(_agent_task_next_dir orchestrator_brief "$task_root")"
    second="$(_agent_task_next_dir orchestrator_brief "$task_root")"
    test -d "$first"
    test -d "$second"
    test "$first" != "$second"
    printf "%s\n%s\n" "$first" "$second"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"/orchestrator_brief/001"* ]]
  [[ "$output" == *"/orchestrator_brief/002"* ]]
}

@test "agent task launch fails when advisory work mutates a non-disposable worktree" {
  printf '{"task":"mutation_guard"}\n' > "$TEST_ROOT/request.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'mutated\n' >> "$ORCHESTRATOR_WORKTREE/app.txt"
printf '{"ok":true,"summary":"mutated source"}\n' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
SCRIPT

  run_agent_task_helper '
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    mkdir -p "$RUN_DIR"
    _agent_task_run scan prompts/tasks/SCAN.md "$TEST_ROOT/request.json" "$TEST_ROOT/output.json" "$TEST_ROOT/prompt.md" "$TEST_ROOT/task.log" "$PROJECT_ROOT" 30
  '
  [ "$status" -ne 0 ]
  [[ "$output" == *"mutated non-disposable worktree files"* ]]
}

@test "ticket contract assessment validator accepts only bounded advisory schema" {
  cat > "$TEST_ROOT/ticket-contract.json" <<'JSON'
{
  "ok": true,
  "verification_contract": {
    "required": true,
    "completion_mode": "target_runtime_required",
    "target_runtime": "windows",
    "required_proof": ["Prove the tray behavior on Windows."],
    "disallowed_substitutions": ["scripted replay"]
  },
  "execution_policy": {
    "ticket_model": "single_ticket_phased",
    "continue_policy": "allow_non_proof_dependents",
    "proof_auto_repair_attempts": 1
  },
  "dependency_gates": [],
  "allows_empty_commit": false,
  "summary": "Target runtime proof is required."
}
JSON

  run_agent_task_helper '_agent_task_validate_ticket_contract_assessment "$TEST_ROOT/ticket-contract.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]

  printf '{"ok":true,"verification_contract":{"completion_mode":"anything"}}\n' > "$TEST_ROOT/ticket-contract.json"
  run_agent_task_helper '_agent_task_validate_ticket_contract_assessment "$TEST_ROOT/ticket-contract.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  [[ "$output" == *"Deterministic ticket parsing will be used."* ]]

  cat > "$TEST_ROOT/ticket-contract.json" <<'JSON'
{
  "ok": true,
  "verification_contract": {
    "required": true,
    "completion_mode": "target_runtime_required",
    "target_runtime": "",
    "required_proof": [],
    "disallowed_substitutions": []
  },
  "execution_policy": {},
  "dependency_gates": [],
  "allows_empty_commit": false,
  "summary": "Invalid target-runtime contract."
}
JSON
  run_agent_task_helper '_agent_task_validate_ticket_contract_assessment "$TEST_ROOT/ticket-contract.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
  [[ "$output" == *"Deterministic ticket parsing will be used."* ]]
}

@test "orchestrator brief validator accepts only bounded advisory schema" {
  cat > "$TEST_ROOT/orchestrator-brief.json" <<'JSON'
{
  "ok": true,
  "summary": "Keep the canvas shell small and verifiable.",
  "development_role": "Frontend Engineer",
  "brief_markdown": "Read the canvas shell first, keep the implementation narrow, and prove keyboard control locally.",
  "binding_requirements": ["Keep the ticket bounded to the canvas shell."],
  "implementation_assumptions": ["The current canvas entry point is reusable."],
  "architecture_constraints": ["Preserve the existing canvas loop."],
  "owner_decisions": ["Scoring remains out of scope."],
  "owner_questions": ["Should remapping be planned separately?"],
  "read_first": ["src/game.js"],
  "implementation_focus": ["Build only the static shell requested by this ticket."],
  "verification_focus": ["Run the existing smoke command."],
  "risks": ["Do not broaden into scoring or level design."]
}
JSON

  run_agent_task_helper '_agent_task_validate_orchestrator_brief "$TEST_ROOT/orchestrator-brief.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.implementation_focus[0]')" = "Build only the static shell requested by this ticket." ]

  printf '{"ok":true,"summary":"missing brief","brief_markdown":"","read_first":[],"implementation_focus":[],"verification_focus":[],"risks":[]}\n' > "$TEST_ROOT/orchestrator-brief.json"
  run_agent_task_helper '_agent_task_validate_orchestrator_brief "$TEST_ROOT/orchestrator-brief.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
  [[ "$output" == *"Normal worker prompt context will be used."* ]]

  printf '{"ok":true,"summary":"bad arrays","brief_markdown":"brief","read_first":[{"path":"src/game.js"}],"implementation_focus":[],"verification_focus":[],"risks":[]}\n' > "$TEST_ROOT/orchestrator-brief.json"
  run_agent_task_helper '_agent_task_validate_orchestrator_brief "$TEST_ROOT/orchestrator-brief.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  jq -nc --arg brief "$(printf 'x%.0s' {1..4001})" '{ok:true,summary:"too long",brief_markdown:$brief,read_first:[],implementation_focus:[],verification_focus:[],risks:[]}' > "$TEST_ROOT/orchestrator-brief.json"
  run_agent_task_helper '_agent_task_validate_orchestrator_brief "$TEST_ROOT/orchestrator-brief.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
}

@test "orchestrator brief task uses orchestrator route and writes validated artifacts" {
  cat > "$TEST_ROOT/brief-ticket.json" <<'JSON'
{
  "id": "5",
  "title": "Build focused canvas shell",
  "description": "Create the smallest working canvas shell.",
  "status": "Ready",
  "priority": "P1",
  "size": "S",
  "disciplines": ["Frontend"]
}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "orchestrator_brief" ]]; then
  printf '%s:%s\n' "$ORCHESTRATOR_CODING_AGENT" "${ORCHESTRATOR_CODING_AGENT_MODEL:-}" > "$TEST_ROOT/orchestrator-brief-route.txt"
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{
  "ok": true,
  "summary": "Focus the worker on the shell.",
  "development_role": "Frontend Engineer",
  "brief_markdown": "Keep the canvas shell narrow and prove the local smoke path.",
  "binding_requirements": ["Deliver only the requested shell."],
  "implementation_assumptions": ["The local smoke path remains available."],
  "architecture_constraints": ["Preserve the existing canvas boundary."],
  "owner_decisions": [],
  "owner_questions": [],
  "read_first": ["README.md"],
  "implementation_focus": ["Build the shell only."],
  "verification_focus": ["Run the configured local verification."],
  "risks": ["Do not add unrelated gameplay systems."]
}
JSON
  exit 0
fi
exit 1
SCRIPT

  run_agent_task_helper '
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    export RUN_ID RUN_DIR
    export ORCHESTRATOR_TEST_RUN_ORCHESTRATOR_BRIEF_BODY=1
    ORCHESTRATOR_CODING_AGENT_DEFAULT=stub
    ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT=orchestrator-model
    export ORCHESTRATOR_CODING_AGENT_DEFAULT ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT
    mkdir -p "$RUN_DIR"
    coding_agent_selection_json=$(jq -nc "{adapter:\"stub\",model:\"worker-model\"}")
    _orchestrator_brief_json "$TEST_ROOT/brief-ticket.json" "$PROJECT_ROOT" 1 fresh implement "" "{}" "$coding_agent_selection_json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.brief_markdown')" = "Keep the canvas shell narrow and prove the local smoke path." ]
  [[ "$(printf '%s\n' "$output" | jq -r '.output_file')" == *"/agent_tasks/orchestrator_brief/"*"/output.json" ]]
  [ "$(cat "$TEST_ROOT/orchestrator-brief-route.txt")" = "stub:orchestrator-model" ]
}

@test "orchestrator brief task normalizes invalid raw output before prompt use" {
  cat > "$TEST_ROOT/brief-ticket.json" <<'JSON'
{
  "id": "5",
  "title": "Build focused canvas shell",
  "description": "Create the smallest working canvas shell.",
  "status": "Ready",
  "priority": "P1",
  "size": "S",
  "disciplines": ["Frontend"]
}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "orchestrator_brief" ]]; then
  long_brief="$(printf 'x%.0s' {1..4001})"
  jq -nc --arg brief "$long_brief" '{ok:true,summary:"too long",brief_markdown:$brief,read_first:[],implementation_focus:[],verification_focus:[],risks:[]}' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  exit 0
fi
exit 1
SCRIPT

  run_agent_task_helper '
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    export RUN_ID RUN_DIR
    export ORCHESTRATOR_TEST_RUN_ORCHESTRATOR_BRIEF_BODY=1
    mkdir -p "$RUN_DIR"
    coding_agent_selection_json=$(jq -nc "{adapter:\"stub\",model:\"worker-model\"}")
    result="$(_orchestrator_brief_json "$TEST_ROOT/brief-ticket.json" "$PROJECT_ROOT" 1 fresh implement "" "{}" "$coding_agent_selection_json")"
    output_file="$(printf "%s\n" "$result" | jq -r ".output_file")"
    printf "%s\n" "$result"
    jq -r ".ok" "$output_file"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p' | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = "false" ]
}

@test "orchestrator brief task normalizes raw output when the agent exits nonzero" {
  cat > "$TEST_ROOT/brief-ticket.json" <<'JSON'
{
  "id": "5",
  "title": "Build focused canvas shell",
  "description": "Create the smallest working canvas shell.",
  "status": "Ready",
  "priority": "P1",
  "size": "S",
  "disciplines": ["Frontend"]
}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "orchestrator_brief" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{
  "ok": true,
  "summary": "Looks valid but the agent failed.",
  "brief_markdown": "This raw output must not reach the worker prompt.",
  "read_first": [],
  "implementation_focus": [],
  "verification_focus": [],
  "risks": []
}
JSON
  exit 23
fi
exit 1
SCRIPT

  run_agent_task_helper '
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    export RUN_ID RUN_DIR
    export ORCHESTRATOR_TEST_RUN_ORCHESTRATOR_BRIEF_BODY=1
    mkdir -p "$RUN_DIR"
    coding_agent_selection_json=$(jq -nc "{adapter:\"stub\",model:\"worker-model\"}")
    result="$(_orchestrator_brief_json "$TEST_ROOT/brief-ticket.json" "$PROJECT_ROOT" 1 fresh implement "" "{}" "$coding_agent_selection_json")"
    output_file="$(printf "%s\n" "$result" | jq -r ".output_file")"
    printf "%s\n" "$result"
    jq -r ".ok" "$output_file"
    jq -r ".brief_markdown" "$output_file"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p' | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = "false" ]
  [ "$(printf '%s\n' "$output" | sed -n '3p')" = "" ]
}

@test "completion assessment validator falls back conservatively on invalid output" {
  cat > "$TEST_ROOT/completion-assessment.json" <<'JSON'
{
  "ok": true,
  "status": "blocked",
  "reason_code": "proof_inconclusive",
  "reason": "Target runtime proof was inconclusive.",
  "recommended_fix": "Rerun the target-runtime scenario with stable evidence capture.",
  "agent_fix_prompt": "Repair the target-runtime proof harness and rerun the scenario.",
  "recommended_next_step": "retry_continue",
  "proof_status": "blocked",
  "unmet_acceptance": [],
  "unmet_proof": ["Target runtime proof was inconclusive."],
  "summary": "Proof needs another pass."
}
JSON

  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.recommended_fix')" = "Rerun the target-runtime scenario with stable evidence capture." ]
  [ "$(printf '%s\n' "$output" | jq -r '.agent_fix_prompt')" = "Repair the target-runtime proof harness and rerun the scenario." ]

  jq '.reason_code = "The proof looked wrong."' "$TEST_ROOT/completion-assessment.json" > "$TEST_ROOT/completion-assessment.invalid.json"
  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.invalid.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  jq '.status = "success" | .reason_code = "" | .reason = "" | .recommended_next_step = "manual_review" | .proof_status = "passed" | .unmet_proof = []' "$TEST_ROOT/completion-assessment.json" > "$TEST_ROOT/completion-assessment.invalid.json"
  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.invalid.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  jq '.reason_code = "product_behavior_failed" | .status = "failed" | .recommended_next_step = "manual_review"' "$TEST_ROOT/completion-assessment.json" > "$TEST_ROOT/completion-assessment.invalid.json"
  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.invalid.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  jq 'del(.reason_code)' "$TEST_ROOT/completion-assessment.json" > "$TEST_ROOT/completion-assessment.invalid.json"
  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.invalid.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  jq '.unmet_acceptance = ["Implementation behavior is still wrong."]' "$TEST_ROOT/completion-assessment.json" > "$TEST_ROOT/completion-assessment.invalid.json"
  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.invalid.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  printf '{"ok":true,"status":"invented","recommended_next_step":"run random command"}\n' > "$TEST_ROOT/completion-assessment.json"
  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
  [[ "$output" == *"Deterministic completion gate will be used."* ]]

  printf '{"ok":true,"status":"failed","reason_code":"proof_inconclusive","reason":"Proof is unclear.","recommended_next_step":"manual_review","proof_status":"invented","unmet_acceptance":[],"unmet_proof":[],"summary":"Bad proof status."}\n' > "$TEST_ROOT/completion-assessment.json"
  run_agent_task_helper '_agent_task_validate_completion_assessment "$TEST_ROOT/completion-assessment.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
  [[ "$output" == *"Deterministic completion gate will be used."* ]]
}

@test "markdown result validator supports PR drafts and follow-up comments" {
  jq -nc --arg markdown $'# PR Draft\n\nShip it.' '{ok:true, markdown:$markdown}' > "$TEST_ROOT/pr.json"
  run_agent_task_helper '_agent_task_validate_markdown_result "$TEST_ROOT/pr.json" markdown'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]

  jq -nc --arg comment "Needs target-runtime proof before PR readiness." '{ok:true, comment:$comment}' > "$TEST_ROOT/comment.json"
  run_agent_task_helper '_agent_task_validate_markdown_result "$TEST_ROOT/comment.json" comment'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]

  printf '{"ok":true,"comment":""}\n' > "$TEST_ROOT/comment.json"
  run_agent_task_helper '_agent_task_validate_markdown_result "$TEST_ROOT/comment.json" comment'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
}

@test "quality review validator accepts bounded schema and falls back conservatively" {
  cat > "$TEST_ROOT/quality-review.json" <<'JSON'
{
  "ok": true,
  "candidate_sha": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "status": "failed",
  "highest_severity": "medium",
  "findings": [
    {
      "severity": "medium",
      "category": "verification",
      "evidence": "results/1.json lacks proof for changed behavior.",
      "impact": "The ticket could integrate without real evidence.",
      "fix": "Add and run a focused verification command.",
      "closure_condition": "The focused command exercises the changed behavior and passes."
    }
  ],
  "summary": "Verification evidence is incomplete.",
  "cap_reason": "",
  "recommended_next_step": "retry_fresh"
}
JSON

  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.findings[0].category')" = "verification" ]

  jq '.ok = false' "$TEST_ROOT/quality-review.json" > "$TEST_ROOT/quality-review-valid-failure.json"
  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review-valid-failure.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.reported_ok')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "failed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.findings[0].category')" = "verification" ]

  cat > "$TEST_ROOT/quality-review.json" <<'JSON'
{"ok":true,"candidate_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"passed","highest_severity":"medium","findings":[{"severity":"medium","category":"correctness","evidence":"A material defect remains.","impact":"The candidate is wrong.","fix":"Repair it.","closure_condition":"The failing case passes."}],"summary":"Contradictory pass.","cap_reason":"","recommended_next_step":"integrate"}
JSON
  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "failed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.recommended_next_step')" = "retry_fresh" ]

  cat > "$TEST_ROOT/quality-review.json" <<'JSON'
{"ok":true,"candidate_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"failed","highest_severity":"low","findings":[{"severity":"low","category":"maintainability","evidence":"A small cleanup opportunity remains.","impact":"It is nonblocking under medium review.","fix":"Tidy it in a later bounded change.","closure_condition":"The helper is simplified without behavior change."}],"summary":"Over-strict reviewer verdict.","cap_reason":"","recommended_next_step":"retry_fresh"}
JSON
  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "passed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.recommended_next_step')" = "integrate" ]

  jq '.findings = [.findings[0],.findings[0],.findings[0],.findings[0],.findings[0],.findings[0]]' "$TEST_ROOT/quality-review.json" > "$TEST_ROOT/quality-review-too-many.json"
  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review-too-many.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]

  printf '{"ok":true,"candidate_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"passed","highest_severity":"critical","findings":[],"summary":"bad","cap_reason":"","recommended_next_step":"integrate"}\n' > "$TEST_ROOT/quality-review.json"
  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
  [[ "$output" == *"highest_severity did not match"* ]]

  printf '{"ok":false,"error":""}\n' > "$TEST_ROOT/quality-review.json"
  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.error')" = "Quality review unavailable." ]

  {
    printf '{"ok":true,"candidate_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"passed","highest_severity":"none","findings":[],"summary":"'
    head -c 66000 /dev/zero | tr '\0' x
    printf '","cap_reason":"","recommended_next_step":"integrate"}\n'
  } > "$TEST_ROOT/quality-review.json"
  run_agent_task_helper '_agent_task_validate_quality_review "$TEST_ROOT/quality-review.json" medium aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
}

@test "independent verification validator binds candidate and enforces verdict semantics" {
  cat > "$TEST_ROOT/independent-verify.json" <<'JSON'
{"ok":true,"candidate_sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","status":"passed","checks":[{"claim":"Behavior works.","status":"passed","evidence":"Focused command passed."}],"findings":[],"summary":"Verified.","recommended_next_step":"integrate"}
JSON
  run_agent_task_helper '_agent_task_validate_independent_verify "$TEST_ROOT/independent-verify.json" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "passed" ]

  cat > "$TEST_ROOT/independent-verify.json" <<'JSON'
{"ok":true,"candidate_sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","status":"failed","checks":[{"claim":"Behavior works.","status":"failed","evidence":"Focused command failed."}],"findings":[{"severity":"high","category":"correctness","evidence":"The failure reproduces.","impact":"The ticket is not complete.","fix":"Repair the behavior.","closure_condition":"The same command passes."}],"summary":"Contradicted.","recommended_next_step":"retry_fresh"}
JSON
  run_agent_task_helper '_agent_task_validate_independent_verify "$TEST_ROOT/independent-verify.json" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "failed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.findings[0].closure_condition')" = "The same command passes." ]

  jq '.candidate_sha = "cccccccccccccccccccccccccccccccccccccccc"' "$TEST_ROOT/independent-verify.json" > "$TEST_ROOT/independent-verify-wrong-sha.json"
  run_agent_task_helper '_agent_task_validate_independent_verify "$TEST_ROOT/independent-verify-wrong-sha.json" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "failed" ]

  printf '{"ok":false,"candidate_sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","error":"Target runtime was unavailable."}\n' > "$TEST_ROOT/independent-verify.json"
  run_agent_task_helper '_agent_task_validate_independent_verify "$TEST_ROOT/independent-verify.json" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.error')" = "Target runtime was unavailable." ]

  {
    printf '{"ok":true,"candidate_sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","status":"passed","checks":[{"claim":"Behavior works.","status":"passed","evidence":"Focused command passed."}],"findings":[],"summary":"'
    head -c 66000 /dev/zero | tr '\0' x
    printf '","recommended_next_step":"integrate"}\n'
  } > "$TEST_ROOT/independent-verify.json"
  run_agent_task_helper '_agent_task_validate_independent_verify "$TEST_ROOT/independent-verify.json" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  [ "$status" -eq 0 ]
  [[ "$(printf '%s\n' "$output" | jq -r '.error')" == *"65536-byte contract limit"* ]]
}

@test "scan sufficiency validator accepts bounded review schema" {
  cat > "$TEST_ROOT/scan-sufficiency.json" <<'JSON'
{
  "ok": true,
  "status": "needs_input",
  "summary": "Runtime proof is underspecified.",
  "questions": ["Which command proves the desktop runtime?"],
  "missing_context": ["Runtime verification command"]
}
JSON

  run_agent_task_helper '_agent_task_validate_scan_sufficiency_review "$TEST_ROOT/scan-sufficiency.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "needs_input" ]

  printf '{"ok":true,"status":"invented","questions":"not an array"}\n' > "$TEST_ROOT/scan-sufficiency.json"
  run_agent_task_helper '_agent_task_validate_scan_sufficiency_review "$TEST_ROOT/scan-sufficiency.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "failed" ]
}
