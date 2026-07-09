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

@test "scan accepts repeated from flags and source folders" {
  printf '# Project Context\n\nCurrent notes.\n' > "$TEST_ROOT/context-a.md"
  mkdir -p "$TEST_ROOT/context-folder"
  printf 'schema notes\n' > "$TEST_ROOT/context-folder/schema.txt"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  jq -e '.task == "scan_source" and (.source_paths | length == 2) and (.source_paths[0] | endswith("/context-a.md")) and (.source_paths[1] | endswith("/context-folder"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nMerged current-state context.","summary":"Merged supplied scan sources.","references":[]}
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

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/context-a.md" --from "$TEST_ROOT/context-folder" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Merged current-state context.' "$CONFIG_ROOT/project-context/analysis.md"
  [ "$(printf '%s\n' "$output" | jq '.project_context_sources | length')" -eq 2 ]
}

@test "scan resolves project-relative source paths from outside the project root" {
  mkdir -p "$PROJECT_ROOT/docs"
  cat > "$PROJECT_ROOT/docs/context.md" <<'EOF'
# Project Context

Project-relative context source.
EOF
  git -C "$PROJECT_ROOT" add docs/context.md
  git -C "$PROJECT_ROOT" commit -m 'add context source' > /dev/null
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  jq -e '.task == "scan_source" and (.source_path | endswith("/docs/context.md"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nResolved project-relative context.","summary":"Distilled project-relative context."}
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

  run bash -c 'cd "$1" && bash "$2/scan.sh" --from docs/context.md --json "$3"' bash "$TEST_ROOT" "$ORCHESTRATOR_REPO" "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Resolved project-relative context.' "$CONFIG_ROOT/project_context.md"
  [[ "$(printf '%s\n' "$output" | jq -r '.project_context_source')" == */docs/context.md ]]
}

@test "scan resolves natural-language source hints with a coding agent" {
  mkdir -p "$PROJECT_ROOT/docs"
  printf '# Current Context\n\nUse this source.\n' > "$PROJECT_ROOT/docs/current.md"
  git -C "$PROJECT_ROOT" add docs/current.md
  git -C "$PROJECT_ROOT" commit -m 'add current context source' > /dev/null
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-}" in
  source_resolve)
    jq -e '.stage == "scan" and (.hint | contains("current context"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"resolved_paths":["docs/current.md"],"ignored_hints":[],"message":"Matched current context docs."}
JSON
    ;;
  scan)
    jq -e '.task == "scan_source" and (.source_paths[0] | endswith("/docs/current.md"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nResolved natural-language scan source.","summary":"Resolved source hint.","references":[]}
JSON
    ;;
  scan_sufficiency)
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"status":"sufficient","summary":"Context covers the current queue.","questions":[],"missing_context":[]}
JSON
    ;;
  *)
    exit 1
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "the current context docs" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Resolved natural-language scan source.' "$CONFIG_ROOT/project-context/analysis.md"
  [[ "$(printf '%s\n' "$output" | jq -r '.project_context_sources[0]')" == */docs/current.md ]]
  request_file="$(find "$ORCHESTRATOR_ROOT/agent_tasks/source_resolve" -name request.json -print | head -n 1)"
  [ -f "$request_file" ]
}

@test "scan rejects out-of-project paths returned by source hint resolver" {
  printf '# Outside Context\n\nDo not read this through a hint.\n' > "$TEST_ROOT/outside-context.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-}" in
  source_resolve)
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"resolved_paths":["../outside-context.md"],"ignored_hints":[],"message":"Tried to escape project root."}
JSON
    ;;
  scan)
    exit 42
    ;;
  *)
    exit 1
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "outside context notes" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"out-of-project path"* ]]
  [[ "$output" == *"No context sources resolved"* ]]
  grep -q 'Exercise g8ldfish unit fixtures' "$CONFIG_ROOT/project_context.md"
}

@test "rerunning scan from a second source passes existing context for merge" {
  printf '# Project Context\n\nFirst current-state note.\n' > "$TEST_ROOT/context-a.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nFirst current-state note.","summary":"First scan source.","references":[]}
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
  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/context-a.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]

  printf '# Project Context\n\nSecond current-state note.\n' > "$TEST_ROOT/context-b.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  grep -q 'First current-state note.' "$(jq -r '.existing_analysis_file' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nFirst current-state note.\n\nSecond current-state note.","summary":"Merged scan source.","references":[]}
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

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/context-b.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'First current-state note.' "$CONFIG_ROOT/project-context/analysis.md"
  grep -q 'Second current-state note.' "$CONFIG_ROOT/project-context/analysis.md"
}

@test "scan preserves copied non-mergeable references under project context" {
  printf '# Project Context\n\nCurrent source.\n' > "$TEST_ROOT/context.md"
  printf '\211PNG\r\n\032\nbinary png bytes\n' > "$TEST_ROOT/architecture.png"
  source_abs="$(cd "$TEST_ROOT" && pwd -P)/architecture.png"
  jq -n --arg source "$source_abs" \
    '{ok:true,project_context:"# Project Context\n\nCurrent-state context with architecture reference.",summary:"Preserved architecture reference.",references:[{label:"Architecture diagram",kind:"image",summary:"Shows the current service boundaries.",source_path:$source,tags:["architecture"],disciplines:["Backend"]}]}' > "$TEST_ROOT/scan-output.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cp "$TEST_ROOT/scan-output.json" "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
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

  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/context.md" --from "$TEST_ROOT/architecture.png" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  [ -f "$CONFIG_ROOT/project-context/references.json" ]
  copied_path="$(jq -r '.[] | select(.label == "Architecture diagram") | .copied_path' "$CONFIG_ROOT/project-context/references.json")"
  [ -f "$copied_path" ]
  [[ "$copied_path" == */project-context/references/* ]]
}

@test "scan does not copy references outside explicit source paths" {
  printf '# Project Context\n\nCurrent source.\n' > "$TEST_ROOT/context.md"
  printf 'secret material\n' > "$TEST_ROOT/outside-secret.txt"
  jq -n --arg source "$TEST_ROOT/outside-secret.txt" \
    '{ok:true,project_context:"# Project Context\n\nCurrent-state context.",summary:"Rejected outside reference copy.",references:[{label:"Outside file",kind:"document",summary:"Should not be copied.",source_path:$source}]}' > "$TEST_ROOT/scan-output.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cp "$TEST_ROOT/scan-output.json" "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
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
  [ "$(jq -r '.[] | select(.label == "Outside file") | .copied_path // empty' "$CONFIG_ROOT/project-context/references.json")" = "" ]
}

@test "scan rejects removed context flags" {
  run bash "$ORCHESTRATOR_REPO/scan.sh" --context "$TEST_ROOT/context.md" "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option for scan: --context"* ]]

  run bash "$ORCHESTRATOR_REPO/scan.sh" --spec "$TEST_ROOT/spec.md" "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option for scan: --spec"* ]]
}

@test "scan rejects missing source paths clearly" {
  run bash "$ORCHESTRATOR_REPO/scan.sh" --from "$TEST_ROOT/missing.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Missing context source: $TEST_ROOT/missing.md"* ]]
}

@test "scan writes generated project context directly after validation" {
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "scan" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nGenerated worker context from scan.","metadata":{"classification":"mature existing system","evidence":["Has existing source and tests."],"key_files":["g8ldfish.sh","tests/unit/scan.bats"],"missing_foundations":[],"constraints":["Keep adapter state behind adapter guides."],"verification_commands":["bats tests/unit/scan.bats"]},"summary":"Scanned fixture repo."}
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
  [ "$(jq -r '.classification' "$CONFIG_ROOT/project-context/metadata.json")" = "mature existing system" ]
  [ "$(jq -r '.key_files[0]' "$CONFIG_ROOT/project-context/metadata.json")" = "g8ldfish.sh" ]
  [ "$(jq -r '.verification_commands[0]' "$CONFIG_ROOT/project-context/metadata.json")" = "bats tests/unit/scan.bats" ]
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
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"project_context":"# Project Context\n\nDraft that failed schema validation."}
JSON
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
  [ -f "$ORCHESTRATOR_ROOT/scan_reports/001/uninstalled-output.json" ]
  grep -q 'Draft that failed schema validation.' "$ORCHESTRATOR_ROOT/scan_reports/001/uninstalled-project_context.md"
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
