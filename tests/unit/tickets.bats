#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_temp_test_root
}

teardown() {
  teardown_temp_test_root
}

@test "_ticket_slug normalizes punctuation and truncates long titles" {
  run_test_bash 'set -euo pipefail; source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"; _ticket_slug "Proof: Desktop UI / controller lock??? with extra trailing words for truncation"'
  [ "$status" -eq 0 ]
  [ "$output" = "proof-desktop-ui-controller-lock-with-ex" ]
}

@test "_normalize_ticket_json canonicalizes legacy fields and comments" {
  cat > "$TEST_ROOT/legacy-tickets.json" <<'JSON'
{"tickets":[
  {
    "number": 12,
    "name": "Legacy ticket",
    "body": "Translate legacy adapter fields.",
    "status": "Ready",
    "discipline": "Architecture",
    "depends_on": [11],
    "comments": [{"body":"legacy note","created_by":"operator","updated_at":"2026-04-22T00:00:00Z"}]
  }
]}
JSON

  run_test_bash 'set -euo pipefail; source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"; _normalize_ticket_json < "'"$TEST_ROOT"'/legacy-tickets.json"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r ".[0].id")" = "12" ]
  [ "$(printf "%s\n" "$output" | jq -r ".[0].description")" = "Translate legacy adapter fields." ]
  [ "$(printf "%s\n" "$output" | jq -r ".[0].disciplines[0]")" = "Architecture" ]
  [ "$(printf "%s\n" "$output" | jq -r ".[0].dependencies[0]")" = "11" ]
  [ "$(printf "%s\n" "$output" | jq -r ".[0].comments[0].author")" = "operator" ]
  [ "$(printf "%s\n" "$output" | jq -r ".[0].comments[0].text")" = "legacy note" ]
}

@test "_sort_ticket_array orders tickets by priority, size, and id" {
  cat > "$TEST_ROOT/tickets.json" <<'JSON'
[
  {"id":"9","priority":"P2","size":"L"},
  {"id":"3","priority":"P1","size":"M"},
  {"id":"2","priority":"P1","size":"S"}
]
JSON

  run_test_bash 'set -euo pipefail; source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"; _sort_ticket_array < "'"$TEST_ROOT"'/tickets.json"'
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r ".[0].id")" = "2" ]
  [ "$(printf "%s\n" "$output" | jq -r ".[1].id")" = "3" ]
  [ "$(printf "%s\n" "$output" | jq -r ".[2].id")" = "9" ]
}

@test "_ticket_next_size bumps supported sizes and stops at XL" {
  run_test_bash 'set -euo pipefail; source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"; _ticket_next_size "s"; _ticket_next_size "XL" || echo stop'
  [ "$status" -eq 0 ]
  [[ "$output" == *"M"* ]]
  [[ "$output" == *"stop"* ]]
}

@test "_ticket_allows_empty_commit only for proof-oriented tickets" {
  cat > "$TEST_ROOT/proof-ticket.json" <<'JSON'
{"title":"Validate proof","description":"Run target-runtime proof and capture the proof output.","disciplines":["QA"]}
JSON
  cat > "$TEST_ROOT/implement-ticket.json" <<'JSON'
{"title":"Implement feature","description":"Add the real controller path.","disciplines":["Core"]}
JSON

  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"
    if _ticket_allows_empty_commit "'"$TEST_ROOT"'/proof-ticket.json"; then echo proof=yes; else echo proof=no; fi
    if _ticket_allows_empty_commit "'"$TEST_ROOT"'/implement-ticket.json"; then echo impl=yes; else echo impl=no; fi
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"proof=yes"* ]]
  [[ "$output" == *"impl=no"* ]]
}
