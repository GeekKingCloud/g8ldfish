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

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Hand-authored product spec.' "$CONFIG_ROOT/spec/spec.md"
  [ "$(printf '%s\n' "$output" | jq -r '.spec_source')" = "$TEST_ROOT/spec.md" ]
  [[ "$(printf '%s\n' "$output" | jq -r '.spec_file')" == */spec/spec.md ]]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "aggregated" ]
}

@test "spec accepts form typo alias for from" {
  cat > "$TEST_ROOT/spec.md" <<'EOF'
# Product Spec

Typo alias spec.
EOF
  write_spec_worker $'# Product Spec\n\nTypo alias spec.'

  run bash "$ORCHESTRATOR_REPO/spec.sh" --form "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Typo alias spec.' "$CONFIG_ROOT/spec/spec.md"
}

@test "spec accepts repeated from flags and source folders" {
  mkdir -p "$TEST_ROOT/designs"
  printf '# Product Spec\n\nFeature target.\n' > "$TEST_ROOT/spec-a.md"
  printf 'wireframe notes\n' > "$TEST_ROOT/designs/wireframe.txt"
  write_spec_worker $'# Product Spec\n\nFeature target.\n\nWireframe notes.'

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec-a.md" --from "$TEST_ROOT/designs" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Wireframe notes.' "$CONFIG_ROOT/spec/spec.md"
  [ "$(printf '%s\n' "$output" | jq '.spec_sources | length')" -eq 2 ]
  request_file="$(printf '%s\n' "$output" | jq -r '.report_dir')/request.json"
  jq -e '(.source_paths | length) == 2 and (.source_paths[0] | endswith("/spec-a.md")) and (.source_paths[1] | endswith("/designs"))' "$request_file" > /dev/null
}

@test "rerunning spec from a second source passes existing spec for merge" {
  printf '# Product Spec\n\nFirst target.\n' > "$TEST_ROOT/spec-a.md"
  write_spec_worker $'# Product Spec\n\nFirst target.'
  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec-a.md" --json "$PROJECT_ROOT"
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

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec-b.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'First target.' "$CONFIG_ROOT/spec/spec.md"
  grep -q 'Second target.' "$CONFIG_ROOT/spec/spec.md"
}

@test "spec migrates legacy flat spec file into canonical spec folder" {
  rm -rf "$CONFIG_ROOT/spec"
  printf '# Product Spec\n\nLegacy spec content.\n' > "$CONFIG_ROOT/spec.md"
  printf '# Product Spec\n\nNew source.\n' > "$TEST_ROOT/spec.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "spec" ]]; then
  grep -q 'Legacy spec content.' "$(jq -r '.existing_spec_file' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"spec":"# Product Spec\n\nLegacy spec content.\n\nNew source.","summary":"Migrated legacy spec.","references":[]}
JSON
  exit 0
fi
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  [ -f "$CONFIG_ROOT/spec/spec.md" ]
  [ ! -f "$CONFIG_ROOT/spec.md" ]
  grep -q 'Legacy spec content.' "$CONFIG_ROOT/spec/spec.md"
}

@test "spec preserves copied image diagram schema and link references" {
  printf '# Product Spec\n\nDesign source.\n' > "$TEST_ROOT/spec.md"
  printf '\211PNG\r\n\032\nbinary png bytes\n' > "$TEST_ROOT/wireframe.png"
  source_abs="$(cd "$TEST_ROOT" && pwd -P)/wireframe.png"
  refs="$(jq -nc --arg source "$source_abs" '[{label:"Checkout wireframe",kind:"image",summary:"Shows the desired checkout screen.",source_path:$source,tags:["frontend"],disciplines:["Frontend"]},{label:"Figma board",kind:"link",summary:"External design board.",url:"https://figma.example/design"}]')"
  write_spec_worker $'# Product Spec\n\nDesign source.\n\nSee preserved references.' 'Preserved design references.' "$refs"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --from "$TEST_ROOT/wireframe.png" --json "$PROJECT_ROOT"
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

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/delivery-target.json" --json "$PROJECT_ROOT"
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

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.[] | select(.label == "Outside file") | .copied_path // empty' "$CONFIG_ROOT/spec/references.json")" = "" ]
}

@test "spec rejects missing source paths clearly" {
  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/missing.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Missing spec source: $TEST_ROOT/missing.md"* ]]
}

@test "spec requires from source" {
  run bash "$ORCHESTRATOR_REPO/spec.sh" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"g8ldfish spec requires --from PATH"* ]]
}
