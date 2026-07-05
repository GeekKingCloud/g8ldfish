#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_temp_test_root
}

teardown() {
  teardown_temp_test_root
}

@test "capability preflight handles large selected ticket queues without argv overflow" {
  tickets_file="$TEST_ROOT/tickets.json"
  {
    printf '['
    for ((i = 1; i <= 220; i++)); do
      [[ "$i" -eq 1 ]] || printf ','
      printf '{"id":"%s","title":"Large ticket %s","description":"' "$i" "$i"
      printf 'npm tooling and browser proof. %.0s' {1..200}
      printf '","status":"Ready","disciplines":["Frontend"]}'
    done
    printf ']\n'
  } > "$tickets_file"
  pending_json="$(jq -c '[.[].id | tostring]' "$tickets_file")"

  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" TICKETS_FILE="$tickets_file" PENDING_JSON="$pending_json" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/orchestration/capability_preflight.sh"
    tickets_json="$(cat "$TICKETS_FILE")"
    selected="$(_capability_preflight_selected_tickets_json "$tickets_json" "$PENDING_JSON")"
    requirements="$(_capability_preflight_inferred_requirements_json "$tickets_json" "$PENDING_JSON" "")"
    selected_file="$(mktemp)"
    requirements_file="$(mktemp)"
    printf "%s\n" "$selected" > "$selected_file"
    printf "%s\n" "$requirements" > "$requirements_file"
    jq -nc --slurpfile selected "$selected_file" --slurpfile requirements "$requirements_file" \
      "{selected_count:(\$selected[0] | length), requirement_ids:(\$requirements[0] | map(.id) | unique)}"
    rm -f "$selected_file" "$requirements_file"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.selected_count')" = "220" ]
  [ "$(printf '%s\n' "$output" | jq -r '.requirement_ids | index("node_js") != null')" = "true" ]
}
