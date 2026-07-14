#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

write_spec_worker() {
  local spec_body="$1" summary="${2:-Aggregated supplied spec sources.}" refs="${3:-[]}"
  jq -n --arg spec "$spec_body" --arg summary "$summary" --argjson references "$refs" \
    '{ok:true,spec:$spec,summary:$summary,references:$references}' > "$TEST_ROOT/spec-output.json"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "spec" ]]; then
  jq -e '.task == "spec_source" and (.source_paths | type == "array") and (.existing_spec_file | endswith("/spec/spec.md"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
  cp "$TEST_ROOT/spec-output.json" "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  exit 0
fi
exit 1
SCRIPT
}

@test "spec from file aggregates future-state spec into canonical folder" {
  cat > "$TEST_ROOT/spec.md" <<'EOF'
# Product Spec

Hand-authored product spec.
EOF
  write_spec_worker $'# Product Spec\n\nHand-authored product spec.'

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Hand-authored product spec.' "$CONFIG_ROOT/spec/spec.md"
  [ "$(printf '%s\n' "$output" | jq -r '.spec_source')" = "$TEST_ROOT/spec.md" ]
  [[ "$(printf '%s\n' "$output" | jq -r '.spec_file')" == */spec/spec.md ]]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "aggregated" ]
}

@test "spec accepts repeated from flags and source folders" {
  mkdir -p "$TEST_ROOT/designs"
  printf '# Product Spec\n\nFeature target.\n' > "$TEST_ROOT/spec-a.md"
  printf 'wireframe notes\n' > "$TEST_ROOT/designs/wireframe.txt"
  write_spec_worker $'# Product Spec\n\nFeature target.\n\nWireframe notes.'

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec-a.md" --g8ldfish-internal-source "$TEST_ROOT/designs" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Wireframe notes.' "$CONFIG_ROOT/spec/spec.md"
  [ "$(printf '%s\n' "$output" | jq '.spec_sources | length')" -eq 2 ]
  request_file="$(printf '%s\n' "$output" | jq -r '.report_dir')/request.json"
  jq -e '(.source_paths | length) == 2 and (.source_paths[0] | endswith("/spec-a.md")) and (.source_paths[1] | endswith("/designs"))' "$request_file" > /dev/null
}

@test "internal spec pipeline rejects removed form alias" {
  run bash "$ORCHESTRATOR_REPO/spec.sh" --form "$TEST_ROOT/spec.md" "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option for spec: --form"* ]]
}

@test "spec resolves project-relative source paths from outside the project root" {
  mkdir -p "$PROJECT_ROOT/designs"
  cat > "$PROJECT_ROOT/designs/spec.md" <<'EOF'
# Product Spec

Project-relative spec source.
EOF
  write_spec_worker $'# Product Spec\n\nResolved project-relative spec.'

  run bash -c 'cd "$1" && bash "$2/spec.sh" --g8ldfish-internal-source designs/spec.md --json "$3"' bash "$TEST_ROOT" "$ORCHESTRATOR_REPO" "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Resolved project-relative spec.' "$CONFIG_ROOT/spec/spec.md"
  [[ "$(printf '%s\n' "$output" | jq -r '.spec_source')" == */designs/spec.md ]]
}

@test "spec resolves natural-language source hints with a coding agent" {
  mkdir -p "$PROJECT_ROOT/designs"
  printf '# Target Design\n\nUse this design source.\n' > "$PROJECT_ROOT/designs/target.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-}" in
  source_resolve)
    jq -e '.stage == "spec" and (.hint | contains("target design"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"resolved_paths":["designs/target.md"],"ignored_hints":[],"message":"Matched target design docs."}
JSON
    ;;
  spec)
    jq -e '.task == "spec_source" and (.source_paths[0] | endswith("/designs/target.md"))' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"spec":"# Product Spec\n\nResolved natural-language spec source.","summary":"Resolved spec source hint.","references":[]}
JSON
    ;;
  *)
    exit 1
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "the target design doc" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Resolved natural-language spec source.' "$CONFIG_ROOT/spec/spec.md"
  [[ "$(printf '%s\n' "$output" | jq -r '.spec_sources[0]')" == */designs/target.md ]]
  request_file="$(find "$ORCHESTRATOR_ROOT/agent_tasks/source_resolve" -name request.json -print | head -n 1)"
  [ -f "$request_file" ]
}

@test "spec rejects out-of-project paths returned by source hint resolver" {
  printf '# Outside Spec\n\nDo not read this through a hint.\n' > "$TEST_ROOT/outside-spec.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-}" in
  source_resolve)
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"resolved_paths":["../outside-spec.md"],"ignored_hints":[],"message":"Tried to escape project root."}
JSON
    ;;
  spec)
    exit 42
    ;;
  *)
    exit 1
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "outside spec notes" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"out-of-project path"* ]]
  [[ "$output" == *"No spec sources resolved"* ]]
  grep -q 'Execute the unit-test ticket queue' "$CONFIG_ROOT/spec/spec.md"
}

@test "rerunning spec from a second source passes existing spec for merge" {
  printf '# Product Spec\n\nFirst target.\n' > "$TEST_ROOT/spec-a.md"
  write_spec_worker $'# Product Spec\n\nFirst target.'
  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec-a.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]

  printf '# Product Spec\n\nSecond target.\n' > "$TEST_ROOT/spec-b.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "spec" ]]; then
  grep -q 'First target.' "$(jq -r '.existing_spec_file' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"spec":"# Product Spec\n\nFirst target.\n\nSecond target.","summary":"Merged second source.","references":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec-b.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'First target.' "$CONFIG_ROOT/spec/spec.md"
  grep -q 'Second target.' "$CONFIG_ROOT/spec/spec.md"
}

@test "spec preserves copied image diagram schema and link references" {
  printf '# Product Spec\n\nDesign source.\n' > "$TEST_ROOT/spec.md"
  printf '\211PNG\r\n\032\nbinary png bytes\n' > "$TEST_ROOT/wireframe.png"
  source_abs="$(cd "$TEST_ROOT" && pwd -P)/wireframe.png"
  refs="$(jq -nc --arg source "$source_abs" '[{label:"Checkout wireframe",kind:"image",summary:"Shows the desired checkout screen.",source_path:$source,tags:["frontend"],disciplines:["Frontend"]},{label:"Figma board",kind:"link",summary:"External design board.",url:"https://figma.example/design"}]')"
  write_spec_worker $'# Product Spec\n\nDesign source.\n\nSee preserved references.' 'Preserved design references.' "$refs"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --g8ldfish-internal-source "$TEST_ROOT/wireframe.png" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  [ -f "$CONFIG_ROOT/spec/references.json" ]
  copied_path="$(jq -r '.[] | select(.label == "Checkout wireframe") | .copied_path' "$CONFIG_ROOT/spec/references.json")"
  [ -f "$copied_path" ]
  [ "$(jq -r '.[] | select(.label == "Figma board") | .url' "$CONFIG_ROOT/spec/references.json")" = "https://figma.example/design" ]
}

@test "spec preserves explicit portable JSON source artifacts" {
  cat > "$TEST_ROOT/delivery-target.json" <<'JSON'
{"schema_version":"1","platform":{"kind":"web_app"}}
JSON
  write_spec_worker $'# Product Spec\n\nImported delivery target.' 'Imported portable target artifact.' '[]'

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/delivery-target.json" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  copied_path="$(jq -r '.[] | select(.label == "delivery-target.json") | .copied_path' "$CONFIG_ROOT/spec/references.json")"
  [ -f "$copied_path" ]
  grep -q '"web_app"' "$copied_path"
}

@test "spec does not copy references outside explicit source paths" {
  printf '# Product Spec\n\nDesign source.\n' > "$TEST_ROOT/spec.md"
  printf 'secret material\n' > "$TEST_ROOT/outside-secret.txt"
  refs="$(jq -nc --arg source "$TEST_ROOT/outside-secret.txt" '[{label:"Outside file",kind:"document",summary:"Should not be copied.",source_path:$source}]')"
  write_spec_worker $'# Product Spec\n\nDesign source.' 'Rejected out-of-source reference copy.' "$refs"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.[] | select(.label == "Outside file") | .copied_path // empty' "$CONFIG_ROOT/spec/references.json")" = "" ]
}

@test "spec rejects missing source paths clearly" {
  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/missing.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Missing spec source: $TEST_ROOT/missing.md"* ]]
}

@test "spec preserves invalid draft output before replacing canonical spec" {
  printf '# Product Spec\n\nKeep existing spec.\n' > "$CONFIG_ROOT/spec/spec.md"
  printf '# Product Spec\n\nSource material.\n' > "$TEST_ROOT/spec.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "spec" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"spec":"# Product Spec\n\nDraft that failed schema validation."}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Spec aggregation failed"* ]]
  grep -q 'Keep existing spec.' "$CONFIG_ROOT/spec/spec.md"
  grep -q 'Draft that failed schema validation.' "$ORCHESTRATOR_ROOT/spec_reports/001/uninstalled-spec.md"
}

@test "spec requires from source" {
  run bash "$ORCHESTRATOR_REPO/spec.sh" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Internal spec aggregation requires a source input"* ]]
}

@test "spec preserves invalid generated output without replacing canonical spec" {
  printf '# Product Spec\n\nKeep existing target.\n' > "$CONFIG_ROOT/spec/spec.md"
  printf '# Product Spec\n\nNew source.\n' > "$TEST_ROOT/spec.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "spec" ]]; then
  printf '{"ok":true,"spec":""}\n' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Spec aggregation failed"* ]]
  [ -f "$ORCHESTRATOR_ROOT/spec_reports/001/uninstalled-output.json" ]
  grep -q 'Keep existing target.' "$CONFIG_ROOT/spec/spec.md"
}
