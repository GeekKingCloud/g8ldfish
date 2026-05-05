#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'review:%s\n' "$ORCHESTRATOR_TICKET_TITLE" >> app.txt
SCRIPT
}

teardown() {
  teardown_test_repo
}

@test "review dispatches a targeted worker" {
  run bash "$ORCHESTRATOR_REPO/review.sh" --pr 12 --quiet --json "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  grep -q 'review:Review PR #12' "$ORCHESTRATOR_ROOT/worktrees/001/integration/app.txt"
  grep -q '# Goldfish Pull Request Review Brief' "$ORCHESTRATOR_ROOT/runs/001/tickets/review-pr-12.attempt-1.prompt.md"
  grep -q 'full pull request review surface' "$ORCHESTRATOR_ROOT/runs/001/tickets/review-pr-12.attempt-1.prompt.md"
  [ "$(jq -r '.type' "$ORCHESTRATOR_ROOT/runs/001/tickets/review-pr-12.json")" = "Review" ]
  grep -q 'PR: #12' "$ORCHESTRATOR_ROOT/runs/001/tickets/review-pr-12.json"
}

@test "review fails fast when pr number is missing" {
  run bash "$ORCHESTRATOR_REPO/review.sh" --quiet --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Missing --pr"* ]]
}

@test "review rejects missing run value and unknown flags" {
  run bash "$ORCHESTRATOR_REPO/review.sh" --pr 12 --run --json "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Missing value for --run"* ]]

  run bash "$ORCHESTRATOR_REPO/review.sh" --pr 12 --body 'Please rename the helper.' "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option: --body"* ]]
}

@test "review records worker failure results" {
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/review.sh" --pr 12 --run 901 "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/901/results/review-pr-12.json")" = "failed" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/901/results/review-pr-12.json")" = "agent_failed" ]
}

@test "review records adapter-operation refusal before the worker can run" {
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":false,"error":"Adapter operation refused worker context."}
JSON
  exit 0
fi
exit 1
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 bash "$ORCHESTRATOR_REPO/review.sh" --pr 12 --run 902 "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/902/results/review-pr-12.json")" = "failed" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/902/results/review-pr-12.json")" = "agent_failed" ]
}

@test "review records integration verification failures" {
  cat > "$CONFIG_FILE" <<EOF
ADAPTER=stub
BASE_BRANCH=main
BASE_REMOTE=origin
VERIFY_CMD='[[ "\$PWD" != */integration ]]'
CODING_AGENT_DEFAULT=stub
EOF

  run bash "$ORCHESTRATOR_REPO/review.sh" --pr 12 --run 903 "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [ "$(jq -r '.tickets["review-pr-12"].verification.integration.status' "$ORCHESTRATOR_ROOT/runs/903/state.json")" = "failed" ]
  [ "$(jq -r '.tickets["review-pr-12"].phase' "$ORCHESTRATOR_ROOT/runs/903/state.json")" = "failed" ]
}
