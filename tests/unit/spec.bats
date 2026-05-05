#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

@test "spec from file imports future-state spec pointer" {
  cat > "$TEST_ROOT/spec.md" <<'EOF'
# Product Spec

Hand-authored product spec.
EOF

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Hand-authored product spec.' "$CONFIG_ROOT/spec.md"
  [ "$(printf '%s\n' "$output" | jq -r '.spec_source')" = "$TEST_ROOT/spec.md" ]
  [ "$(printf '%s\n' "$output" | jq -r '.v1_status')" = "import_only" ]
}

@test "spec accepts form typo alias for from" {
  cat > "$TEST_ROOT/spec.md" <<'EOF'
# Product Spec

Typo alias spec.
EOF

  run bash "$ORCHESTRATOR_REPO/spec.sh" --form "$TEST_ROOT/spec.md" --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  grep -q 'Typo alias spec.' "$CONFIG_ROOT/spec.md"
}

@test "spec requires from source" {
  run bash "$ORCHESTRATOR_REPO/spec.sh" --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"goldfish spec requires --from PATH"* ]]
}
