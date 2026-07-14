#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

run_contract_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    ORCHESTRATOR_TEST_RUN_TICKET_CONTRACT_ASSESSMENT_BODY=1 \
    ORCHESTRATOR_TEST_RUN_COMPLETION_ASSESSMENT_BODY=1 \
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

json_output() {
  printf "%s\n" "$output" | sed -n '/^{/,$p' | tail -n 1
}

@test "_ticket_verification_contract_json keeps generic CLI tickets local_only without an inferred runtime" {
  cat > "$TEST_ROOT/generic-ticket.json" <<'JSON'
{"id":"1","title":"Polish CLI parsing","description":"Tighten argument parsing for the bash CLI and keep local verification simple.","status":"Ready","type":"Task","priority":"P2","size":"S","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON

  run_contract_helper '_ticket_verification_contract_json "$TEST_ROOT/generic-ticket.json"'
  [ "$status" -eq 0 ]
  local contract_json
  contract_json="$(json_output)"
  [ "$(printf "%s\n" "$contract_json" | jq -r '.required')" = "false" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.section_present')" = "false" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.inferred')" = "false" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.completion_mode')" = "local_only" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.target_runtime')" = "" ]
  [ "$(printf "%s\n" "$contract_json" | jq '.required_proof | length')" -eq 0 ]
}

@test "_ticket_requires_verification_contract infers runtime proof only for concrete platform behavior" {
  cat > "$TEST_ROOT/windows-ticket.json" <<'JSON'
{"id":"2","title":"Keep Run key autostart in sync","description":"Ensure the Windows Run key autostart flow survives relaunches and registry refreshes without drifting.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON

  run_contract_helper '
    if _ticket_requires_verification_contract "$TEST_ROOT/windows-ticket.json"; then
      printf "requires=true\n"
    else
      printf "requires=false\n"
    fi
    printf "contract=%s\n" "$(_ticket_verification_contract_json "$TEST_ROOT/windows-ticket.json" | jq -c .)"
    printf "policy=%s\n" "$(_ticket_execution_policy_json "$TEST_ROOT/windows-ticket.json" | jq -c .)"
  '
  [ "$status" -eq 0 ]

  local contract_json policy_json
  contract_json="$(printf "%s\n" "$output" | sed -n 's/^contract=//p')"
  policy_json="$(printf "%s\n" "$output" | sed -n 's/^policy=//p')"

  [[ "$output" == *"requires=true"* ]]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.required')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.inferred')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.completion_mode')" = "target_runtime_required" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.target_runtime')" = "windows" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.required_proof[0]')" = "Prove the autostart flow works on the real windows runtime and survives relaunch." ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.disallowed_substitutions[0]')" = "scripted replay" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.required')" = "true" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.inferred')" = "true" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.ticket_model')" = "single_ticket_phased" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.continue_policy')" = "allow_non_proof_dependents" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.proof_auto_repair_attempts')" = "1" ]
}

@test "_ticket_requires_verification_contract ignores vague target-runtime wording without a concrete proof ask" {
  cat > "$TEST_ROOT/vague-ticket.json" <<'JSON'
{"id":"3","title":"Document target runtime options","description":"Write notes about target runtime tradeoffs for future planning, but keep this ticket documentation-only.","status":"Ready","type":"Task","priority":"P3","size":"S","disciplines":["Docs"],"accountable":[],"dependencies":[],"comments":[]}
JSON

  run_contract_helper '
    if _ticket_requires_verification_contract "$TEST_ROOT/vague-ticket.json"; then
      printf "requires=true\n"
    else
      printf "requires=false\n"
    fi
    _ticket_verification_contract_json "$TEST_ROOT/vague-ticket.json"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"requires=false"* ]]
  [ "$(printf "%s\n" "$output" | tail -n 1 | jq -r '.required')" = "false" ]
  [ "$(printf "%s\n" "$output" | tail -n 1 | jq -r '.completion_mode')" = "local_only" ]
  [ "$(printf "%s\n" "$output" | tail -n 1 | jq -r '.target_runtime')" = "" ]
}

@test "_ticket_verification_contract_json respects explicit headers without relying on inference" {
  cat > "$TEST_ROOT/explicit-ticket.json" <<'JSON'
{"id":"4","title":"Verify browser interactions","description":"Keep the dashboard click flow stable.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: browser\n- Required Proof:\n  - Prove the dashboard behavior on a real browser runtime.\n- Disallowed Substitutions:\n  - scripted replay\n\n## Execution Policy\n- Ticket Model: single_ticket_phased\n- Continue Policy: allow_non_proof_dependents\n- Proof Auto-Repair Attempts: 2","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON

  run_contract_helper '
    printf "contract=%s\n" "$(_ticket_verification_contract_json "$TEST_ROOT/explicit-ticket.json" | jq -c .)"
    printf "policy=%s\n" "$(_ticket_execution_policy_json "$TEST_ROOT/explicit-ticket.json" | jq -c .)"
  '
  [ "$status" -eq 0 ]

  local contract_json policy_json
  contract_json="$(printf "%s\n" "$output" | sed -n 's/^contract=//p')"
  policy_json="$(printf "%s\n" "$output" | sed -n 's/^policy=//p')"

  [ "$(printf "%s\n" "$contract_json" | jq -r '.required')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.section_present')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.inferred')" = "false" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.completion_mode')" = "target_runtime_required" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.target_runtime')" = "browser" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.required')" = "true" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.section_present')" = "true" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.inferred')" = "false" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.ticket_model')" = "single_ticket_phased" ]
  [ "$(printf "%s\n" "$policy_json" | jq -r '.proof_auto_repair_attempts')" = "2" ]
}

@test "execution policy parses escaped whole-body Markdown and preserves literal code backslashes" {
  cat > "$TEST_ROOT/escaped-policy-ticket.json" <<'JSON'
{"id":"23","title":"Repair browser proof","description":"## Verification Contract\\n- Completion Mode: target_runtime_required\\n- Target Runtime: browser\\n- Required Proof:\\n  - Prove the browser behavior.\\n\\n## Execution Policy\\n- Ticket Model: single_ticket_phased\\n- Continue Policy: allow_non_proof_dependents\\n- Proof Auto-Repair Attempts: 1\\n\\n## Local Verification\\n- Keep the code example `\\\\n` literal.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON

  run_contract_helper '
    printf "contract=%s\n" "$(_ticket_verification_contract_json "$TEST_ROOT/escaped-policy-ticket.json" | jq -c .)"
    printf "policy=%s\n" "$(_ticket_execution_policy_json "$TEST_ROOT/escaped-policy-ticket.json" | jq -c .)"
    printf "body=%s\n" "$(_ticket_markdown_section_body "$(jq -r .description "$TEST_ROOT/escaped-policy-ticket.json")" "## Local Verification")"
  '
  [ "$status" -eq 0 ]
  local contract_json policy_json
  contract_json="$(printf '%s\n' "$output" | sed -n 's/^contract=//p')"
  policy_json="$(printf '%s\n' "$output" | sed -n 's/^policy=//p')"
  [ "$(printf '%s\n' "$contract_json" | jq -r '.section_present')" = "true" ]
  [ "$(printf '%s\n' "$policy_json" | jq -r '.proof_auto_repair_attempts')" = "1" ]
  [ "$(printf '%s\n' "$policy_json" | jq -r '.proof_auto_repair_attempts_source')" = "explicit" ]
  [[ "$output" == *'`\n` literal.'* ]]
}

@test "execution policy uses a bounded safe default for malformed proof repair counts" {
  jq -nc --arg description $'## Verification Contract\r\n- Completion Mode: target_runtime_required\r\n- Target Runtime: browser\r\n\r\n## Execution Policy\r\n- Ticket Model: single_ticket_phased\r\n- Proof Auto-Repair Attempts: many' \
    '{id:"24",title:"Malformed policy",description:$description,status:"Ready"}' > "$TEST_ROOT/malformed-policy-ticket.json"

  run_contract_helper '_ticket_execution_policy_json "$TEST_ROOT/malformed-policy-ticket.json"'
  [ "$status" -eq 0 ]
  local policy_json
  policy_json="$(json_output)"
  [ "$(printf '%s\n' "$policy_json" | jq -r '.section_present')" = "true" ]
  [ "$(printf '%s\n' "$policy_json" | jq -r '.proof_auto_repair_attempts')" = "1" ]
  [ "$(printf '%s\n' "$policy_json" | jq -r '.proof_auto_repair_attempts_source')" = "safe_default" ]
}

@test "execution policy respects explicit zero and bounds excessive repair counts" {
  cat > "$TEST_ROOT/zero-policy-ticket.json" <<'JSON'
{"id":"25","title":"No automatic proof repair","description":"## Execution Policy\n- Proof Auto-Repair Attempts: 0","status":"Ready"}
JSON
  cat > "$TEST_ROOT/high-policy-ticket.json" <<'JSON'
{"id":"26","title":"Bound automatic proof repair","description":"## Execution Policy\n- Proof Auto-Repair Attempts: 999","status":"Ready"}
JSON

  run_contract_helper '
    printf "zero=%s\n" "$(_ticket_execution_policy_json "$TEST_ROOT/zero-policy-ticket.json" | jq -c .)"
    printf "high=%s\n" "$(_ticket_execution_policy_json "$TEST_ROOT/high-policy-ticket.json" | jq -c .)"
  '
  [ "$status" -eq 0 ]
  local zero_json high_json
  zero_json="$(printf '%s\n' "$output" | sed -n 's/^zero=//p')"
  high_json="$(printf '%s\n' "$output" | sed -n 's/^high=//p')"
  [ "$(printf '%s\n' "$zero_json" | jq -r '.proof_auto_repair_attempts')" = "0" ]
  [ "$(printf '%s\n' "$high_json" | jq -r '.proof_auto_repair_attempts')" = "3" ]
  [ "$(printf '%s\n' "$high_json" | jq -r '.proof_auto_repair_attempts_source')" = "explicit_bounded" ]
}

@test "_ticket_verification_contract_json honors explicit headers without launching advisory assessment" {
  cat > "$TEST_ROOT/explicit-no-agent-ticket.json" <<'JSON'
{"id":"10","title":"Verify browser interactions","description":"Keep the dashboard click flow stable.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: browser\n- Required Proof:\n  - Prove the dashboard behavior on a real browser runtime.\n- Disallowed Substitutions:\n  - scripted replay","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "ticket_contract_assessment" ]]; then
  touch "$TEST_ROOT/contract-agent-called"
  cat <<'JSON' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{"ok":false,"error":"Should not be called for explicit contracts."}
JSON
fi
SCRIPT

  run_contract_helper '_ticket_verification_contract_json "$TEST_ROOT/explicit-no-agent-ticket.json"'
  [ "$status" -eq 0 ]
  local contract_json
  contract_json="$(json_output)"
  [ "$(printf "%s\n" "$contract_json" | jq -r '.section_present')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.assessed // false')" = "false" ]
  [ ! -f "$TEST_ROOT/contract-agent-called" ]
}

@test "_ticket_verification_contract_json uses valid advisory assessment to strengthen contract" {
  cat > "$TEST_ROOT/agent-assessed-ticket.json" <<'JSON'
{"id":"5","title":"Verify device behavior","description":"Make sure the hardware integration works on the target device.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "ticket_contract_assessment" ]]; then
  cat <<'JSON' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": true,
  "verification_contract": {
    "required": true,
    "completion_mode": "target_runtime_required",
    "target_runtime": "device",
    "required_proof": ["Prove the hardware behavior on the real target device."],
    "disallowed_substitutions": ["simulator-only proof"]
  },
  "execution_policy": {},
  "dependency_gates": [],
  "allows_empty_commit": false,
  "summary": "Agent assessment identified real device proof."
}
JSON
fi
SCRIPT

  run_contract_helper '_ticket_verification_contract_json "$TEST_ROOT/agent-assessed-ticket.json"'
  [ "$status" -eq 0 ]
  local contract_json
  contract_json="$(json_output)"
  [ "$(printf "%s\n" "$contract_json" | jq -r '.assessed')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.completion_mode')" = "target_runtime_required" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.target_runtime')" = "device" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.required_proof[0]')" = "Prove the hardware behavior on the real target device." ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.disallowed_substitutions[0]')" = "simulator-only proof" ]
}

@test "_ticket_verification_contract_json rejects advisory attempts to weaken deterministic runtime proof" {
  cat > "$TEST_ROOT/weaken-ticket.json" <<'JSON'
{"id":"8","title":"Keep Run key autostart in sync","description":"Ensure the Windows Run key autostart flow survives relaunches and registry refreshes without drifting.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "ticket_contract_assessment" ]]; then
  cat <<'JSON' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": true,
  "verification_contract": {
    "required": false,
    "completion_mode": "local_only",
    "target_runtime": "",
    "required_proof": [],
    "disallowed_substitutions": []
  },
  "execution_policy": {},
  "dependency_gates": [],
  "allows_empty_commit": false,
  "summary": "Incorrectly tried to weaken proof."
}
JSON
fi
SCRIPT

  run_contract_helper '_ticket_verification_contract_json "$TEST_ROOT/weaken-ticket.json"'
  [ "$status" -eq 0 ]
  local contract_json
  contract_json="$(json_output)"
  [ "$(printf "%s\n" "$contract_json" | jq -r '.required')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.completion_mode')" = "target_runtime_required" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.target_runtime')" = "windows" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.required_proof[0]')" = "Prove the autostart flow works on the real windows runtime and survives relaunch." ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.disallowed_substitutions[0]')" = "scripted replay" ]
}

@test "_ticket_verification_contract_json falls back when advisory assessment is invalid" {
  cat > "$TEST_ROOT/invalid-advisory-ticket.json" <<'JSON'
{"id":"9","title":"Keep Run key autostart in sync","description":"Ensure the Windows Run key autostart flow survives relaunches and registry refreshes without drifting.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "ticket_contract_assessment" ]]; then
  printf '{"ok":true,"verification_contract":{"completion_mode":"nonsense"}}\n' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
fi
SCRIPT

  run_contract_helper '_ticket_verification_contract_json "$TEST_ROOT/invalid-advisory-ticket.json"'
  [ "$status" -eq 0 ]
  local contract_json
  contract_json="$(json_output)"
  [ "$(printf "%s\n" "$contract_json" | jq -r '.assessed // false')" = "false" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.required')" = "true" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.completion_mode')" = "target_runtime_required" ]
  [ "$(printf "%s\n" "$contract_json" | jq -r '.target_runtime')" = "windows" ]
}

@test "_completion_contract_gate_json allows passed proof to restate disallowed substitutions" {
  cat > "$TEST_ROOT/no-substitution-ticket.json" <<'JSON'
{"id":"5","title":"Verify device proof","description":"Keep target proof honest.\n\n## Verification Contract\n- Completion Mode: local_only\n- Target Runtime: device\n- Required Proof:\n  - Prove the behavior on a real device runtime.\n- Disallowed Substitutions:\n  - Simulations or mocks that do not reflect actual device runtime behavior.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  cat > "$TEST_ROOT/no-substitution-report.json" <<'JSON'
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Behavior works", "status": "passed", "evidence": "Device behavior passed."}
  ],
  "proof": [
    {"requirement": "Prove the behavior on a real device runtime.", "status": "passed", "evidence": "Ran on a physical device."},
    {"requirement": "Disallowed substitutions: no simulations or mocks that do not reflect actual device runtime behavior.", "status": "passed", "evidence": "Target proof used a physical device, not a simulation or mock."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "passed",
    "cleanup": "complete"
  },
  "block_classification": "unknown"
}
JSON

  run_contract_helper '_completion_contract_gate_json "$TEST_ROOT/no-substitution-ticket.json" "$TEST_ROOT/no-substitution-report.json"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "success" ]
  [ "$(printf "%s\n" "$output" | jq -r '.proof_status')" = "passed" ]
  [ "$(printf "%s\n" "$output" | jq '.unmet_proof | length')" -eq 0 ]
}

@test "_completion_contract_gate_json lets advisory assessment downgrade ambiguous success" {
  cat > "$TEST_ROOT/advisory-ticket.json" <<'JSON'
{"id":"7","title":"Tighten acceptance proof","description":"Complete the feature with convincing proof.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  cat > "$TEST_ROOT/advisory-report.json" <<'JSON'
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Feature works", "status": "passed", "evidence": "Worker says the path was exercised."}
  ],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "not_run",
    "cleanup": "complete"
  },
  "block_classification": "unknown"
}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "completion_assessment" ]]; then
  cat <<'JSON' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": true,
  "status": "failed",
  "reason_code": "acceptance_incomplete",
  "reason": "Feature works lacks concrete evidence.",
  "recommended_fix": "Add concrete verification for the promised behavior.",
  "agent_fix_prompt": "Verify the feature through its real execution path and record the observed evidence.",
  "recommended_next_step": "retry_continue",
  "proof_status": "failed",
  "unmet_acceptance": ["Feature works lacks concrete evidence."],
  "unmet_proof": ["No command, file, or behavior proof was named."],
  "summary": "Completion report claims success but does not provide concrete proof."
}
JSON
fi
SCRIPT

  run_contract_helper '_completion_contract_gate_json "$TEST_ROOT/advisory-ticket.json" "$TEST_ROOT/advisory-report.json"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "failed" ]
  [ "$(printf "%s\n" "$output" | jq -r '.reason')" = "acceptance_incomplete" ]
  [ "$(printf "%s\n" "$output" | jq -r '.proof_status')" = "failed" ]
  [ "$(printf "%s\n" "$output" | jq -r '.recommended_fix')" = "Add concrete verification for the promised behavior." ]
  [ "$(printf "%s\n" "$output" | jq -r '.agent_fix_prompt')" = "Verify the feature through its real execution path and record the observed evidence." ]
  [ "$(printf "%s\n" "$output" | jq -r '.recommended_next_step')" = "retry_continue" ]
  [ "$(printf "%s\n" "$output" | jq -r '.advisory_assessment.ok')" = "true" ]
  [ "$(printf "%s\n" "$output" | jq -r '.unmet_acceptance | index("Feature works lacks concrete evidence.") != null')" = "true" ]
  [ "$(printf "%s\n" "$output" | jq -r '.unmet_proof | index("No command, file, or behavior proof was named.") != null')" = "true" ]
}

@test "_completion_contract_gate_json does not let advisory assessment rewrite deterministic target-runtime blockers" {
  cat > "$TEST_ROOT/advisory-blocked-ticket.json" <<'JSON'
{"id":"11","title":"Verify device proof","description":"Keep target proof honest.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove the behavior on a real device runtime.\n- Disallowed Substitutions:\n  - scripted replay","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  cat > "$TEST_ROOT/advisory-blocked-report.json" <<'JSON'
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Behavior works", "status": "passed", "evidence": "Local checks passed."}
  ],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "not_run",
    "cleanup": "complete"
  },
  "block_classification": "unknown"
}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "completion_assessment" ]]; then
  touch "$TEST_ROOT/hard-blocker-agent-called"
  cat <<'JSON' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": true,
  "status": "blocked",
  "reason_code": "external_blocker",
  "reason": "Advisory context says proof is blocked.",
  "recommended_next_step": "manual_review",
  "proof_status": "blocked",
  "unmet_acceptance": [],
  "unmet_proof": ["Advisory context says proof is blocked."],
  "summary": "Advisory tried to rewrite the deterministic runtime blocker."
}
JSON
fi
SCRIPT

  run_contract_helper '_completion_contract_gate_json "$TEST_ROOT/advisory-blocked-ticket.json" "$TEST_ROOT/advisory-blocked-report.json"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "blocked" ]
  [ "$(printf "%s\n" "$output" | jq -r '.reason')" = "target_runtime_verification_missing" ]
  [ "$(printf "%s\n" "$output" | jq -r '.recommended_next_step')" = "await_target_runtime" ]
  [ "$(printf "%s\n" "$output" | jq -r '.proof_status')" = "pending_target_runtime" ]
  [ "$(printf "%s\n" "$output" | jq -r '.advisory_assessment')" = "null" ]
  [ ! -f "$TEST_ROOT/hard-blocker-agent-called" ]
  [ "$(printf "%s\n" "$output" | jq -r '.unmet_proof | index("Advisory context says proof is blocked.") != null')" = "false" ]
}

@test "_completion_contract_gate_json flags disallowed substitutions in failed proof text" {
  cat > "$TEST_ROOT/disallowed-ticket.json" <<'JSON'
{"id":"6","title":"Verify browser proof","description":"Keep target proof honest.\n\n## Verification Contract\n- Completion Mode: local_only\n- Target Runtime: browser\n- Required Proof:\n  - Prove the behavior on a real browser runtime.\n- Disallowed Substitutions:\n  - scripted replay","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON
  cat > "$TEST_ROOT/disallowed-report.json" <<'JSON'
{
  "verdict": "incomplete",
  "acceptance": [
    {"criterion": "Behavior works", "status": "passed", "evidence": "Implementation finished."}
  ],
  "proof": [
    {"requirement": "Prove the behavior on a real browser runtime.", "status": "failed", "evidence": "Only a scripted replay was captured."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": true,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "failed",
    "cleanup": "complete"
  },
  "block_classification": "product_behavior_failed"
}
JSON

  run_contract_helper '_completion_contract_gate_json "$TEST_ROOT/disallowed-ticket.json" "$TEST_ROOT/disallowed-report.json"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.status')" = "failed" ]
  [ "$(printf "%s\n" "$output" | jq -r '.proof_status')" = "failed" ]
  [ "$(printf "%s\n" "$output" | jq -r '.unmet_proof | index("Disallowed substitution reported: scripted replay") != null')" = "true" ]
}
