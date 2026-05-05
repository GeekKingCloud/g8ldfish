#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

@test "scan from file asks coding agent to distill source context" {
  cat > "$TEST_ROOT/context.md" <<'EOF'
# Project Context

Hand-authored worker context.
EOF
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  jq -e '.task == "scan_source" and (.source_path | endswith("/context.md"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nAgent-distilled worker context.","summary":"Distilled supplied context source."}
JSON
  exit 0
fi
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan_sufficiency" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"status":"sufficient","summary":"Context covers the current queue.","questions":[],"missing_context":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/context.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Agent-distilled worker context.' "$CONFIG_ROOT/project_context.md"
  grep -q 'Agent-distilled worker context.' "$CONFIG_ROOT/project-context/analysis.md"
  [ -f "$CONFIG_ROOT/project-context/metadata.json" ]
  [ "$(jq -r '.classification' "$CONFIG_ROOT/project-context/metadata.json")" = "existing prototype" ]
  [[ "$(printf '%s\n' "$output" | jq -r '.project_context_source')" == */context.md ]]
  [[ "$(printf '%s\n' "$output" | jq -r '.project_context_file')" == */project-context/analysis.md ]]
  [[ "$(printf '%s\n' "$output" | jq -r '.legacy_project_context_file')" == */project_context.md ]]
  [ "$(printf '%s\n' "$output" | jq -r '.scan_sufficiency.status')" = "sufficient" ]
}

@test "scan accepts form typo alias for from" {
  cat > "$TEST_ROOT/context.md" <<'EOF'
# Project Context

Typo alias context.
EOF
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nDistilled typo alias context.","summary":"Distilled supplied context source."}
JSON
  exit 0
fi
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan_sufficiency" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"status":"sufficient","summary":"Context covers the current queue.","questions":[],"missing_context":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --form "$TEST_ROOT/context.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Distilled typo alias context.' "$CONFIG_ROOT/project_context.md"
  grep -q 'Distilled typo alias context.' "$CONFIG_ROOT/project-context/analysis.md"
  [ -f "$CONFIG_ROOT/project-context/metadata.json" ]
}

@test "scan rejects removed context flags" {
  run bash "$ORCHESTRATOR_REPO/scan.sh" --context "$TEST_ROOT/context.md" "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option for scan: --context"* ]]

  run bash "$ORCHESTRATOR_REPO/scan.sh" --spec "$TEST_ROOT/spec.md" "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option for scan: --spec"* ]]
}

@test "scan writes generated project context directly after validation" {
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nGenerated worker context from scan.","summary":"Scanned fixture repo."}
JSON
  exit 0
fi
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan_sufficiency" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"status":"sufficient","summary":"Context covers the current queue.","questions":[],"missing_context":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  report_dir="$(printf '%s\n' "$output" | jq -r '.scan.report_dir')"
  generated_file="$(printf '%s\n' "$output" | jq -r '.scan.project_context_file')"
  metadata_file="$(printf '%s\n' "$output" | jq -r '.scan.metadata_file')"
  [ -f "$report_dir/request.json" ]
  [ -f "$report_dir/prompt.md" ]
  [ -f "$report_dir/output.json" ]
  grep -q 'Generated worker context from scan.' "$generated_file"
  [ -f "$metadata_file" ]
  grep -q 'Generated worker context from scan.' "$CONFIG_ROOT/project_context.md"
  grep -q 'Generated worker context from scan.' "$CONFIG_ROOT/project-context/analysis.md"
  [ -f "$CONFIG_ROOT/project-context/metadata.json" ]
  [ "$(jq -r '.classification' "$CONFIG_ROOT/project-context/metadata.json")" = "existing prototype" ]
  [ "$(printf '%s\n' "$output" | jq -r '.scan_sufficiency.status')" = "sufficient" ]
}

@test "scan from portable project-context folder passes bundle paths to coding agent" {
  mkdir -p "$TEST_ROOT/project-context"
  cat > "$TEST_ROOT/project-context/analysis.md" <<'EOF'
# Project Context

Bundled context.
EOF
  cat > "$TEST_ROOT/project-context/metadata.json" <<'JSON'
{"classification":"mature existing system"}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  jq -e '.task == "scan_source" and (.source_path | endswith("/project-context")) and (.source_analysis_file | endswith("/project-context/analysis.md")) and (.source_metadata_file | endswith("/project-context/metadata.json"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nDistilled bundled context.","summary":"Distilled project-context bundle."}
JSON
  exit 0
fi
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan_sufficiency" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"status":"sufficient","summary":"Context covers the current queue.","questions":[],"missing_context":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/project-context" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Distilled bundled context.' "$CONFIG_ROOT/project-context/analysis.md"
  [ -f "$CONFIG_ROOT/project-context/metadata.json" ]
}

@test "scan rejects invalid generated output before replacing project context" {
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  printf '{"ok":true,"project_context":""}\n' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  exit 0
fi
exit 1
SCRIPT

  printf '# Project Context\n\nKeep existing context.\n' > "$CONFIG_ROOT/project_context.md"
  mkdir -p "$CONFIG_ROOT/project-context"
  printf '# Project Context\n\nKeep bundled context.\n' > "$CONFIG_ROOT/project-context/analysis.md"

  run bash "$ORCHESTRATOR_REPO/scan.sh" "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Project scan failed"* ]]
  grep -q 'Keep existing context.' "$CONFIG_ROOT/project_context.md"
  grep -q 'Keep bundled context.' "$CONFIG_ROOT/project-context/analysis.md"
}

@test "scan review reports needed input without failing source distillation" {
  cat > "$TEST_ROOT/context.md" <<'EOF'
# Project Context

Hand-authored worker context.
EOF
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nAgent-distilled worker context.","summary":"Distilled supplied context source."}
JSON
  exit 0
fi
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan_sufficiency" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"status":"needs_input","summary":"More runtime detail is needed.","questions":["Which command proves the desktop runtime?"],"missing_context":["Runtime verification command"]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/context.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Agent-distilled worker context.' "$CONFIG_ROOT/project_context.md"
  [ "$(printf '%s\n' "$output" | jq -r '.scan_sufficiency.status')" = "needs_input" ]
  [ "$(printf '%s\n' "$output" | jq -r '.scan_sufficiency.questions[0]')" = "Which command proves the desktop runtime?" ]
}

@test "scan review unavailable does not block distilled context" {
  cat > "$TEST_ROOT/context.md" <<'EOF'
# Project Context

Hand-authored worker context.
EOF
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nAgent-distilled worker context.","summary":"Distilled supplied context source."}
JSON
  exit 0
fi
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan_sufficiency" ]]; then
  exit 1
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/context.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Agent-distilled worker context.' "$CONFIG_ROOT/project_context.md"
  [ "$(printf '%s\n' "$output" | jq -r '.scan_sufficiency.status')" = "failed" ]
}
