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

@test "_normalize_ticket_json decodes whole-body escaped Markdown without corrupting literal backslashes" {
  cat > "$TEST_ROOT/escaped-tickets.json" <<'JSON'
[{"id":"23","title":"Escaped policy","description":"## Project Context\\nKeep the runtime proof honest.\\n\\n## Execution Policy\\n- Ticket Model: single_ticket_phased\\n- Proof Auto-Repair Attempts: 1\\n\\n## Local Verification\\n- Preserve the code example `\\\\n` literally.","status":"Ready"}]
JSON

  run_test_bash 'set -euo pipefail; source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"; _normalize_ticket_json < "'"$TEST_ROOT"'/escaped-tickets.json"'
  [ "$status" -eq 0 ]
  local description
  description="$(printf '%s\n' "$output" | jq -r '.[0].description' | tr -d '\r')"
  [[ "$description" == *$'## Execution Policy\n- Ticket Model: single_ticket_phased'* ]]
  [[ "$description" == *'`\n` literally.'* ]]
}

@test "_normalize_ticket_json leaves ordinary literal backslash examples untouched" {
  cat > "$TEST_ROOT/literal-tickets.json" <<'JSON'
[{"id":"24","title":"Literal example","description":"Document the JavaScript string `\\n` without Markdown section escapes.","status":"Ready"}]
JSON

  run_test_bash 'set -euo pipefail; source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"; _normalize_ticket_json < "'"$TEST_ROOT"'/literal-tickets.json"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].description')" = 'Document the JavaScript string `\n` without Markdown section escapes.' ]
}

@test "_normalize_ticket_json decodes double-serialized Markdown once and remains idempotent" {
  cat > "$TEST_ROOT/double-escaped-tickets.json" <<'JSON'
[{"id":"23","title":"Run 019 proof policy","description":"## Project Context\\\\nPreserve the current integration tree.\\\\n\\\\n## Execution Policy\\\\n- Ticket Model: single_ticket_phased\\\\n- Proof Auto-Repair Attempts: 1\\\\n\\\\n## Local Verification\\\\n```text\\\\nliteral \\\\\\\\n stays literal\\\\n```","status":"Ready"}]
JSON

  run_test_bash '
    set -euo pipefail
    source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"
    first="$(_normalize_ticket_json < "'"$TEST_ROOT"'/double-escaped-tickets.json")"
    second="$(printf "%s\n" "$first" | _normalize_ticket_json)"
    test "$first" = "$second"
    printf "%s\n" "$first"
  '
  [ "$status" -eq 0 ]
  local description
  description="$(printf '%s\n' "$output" | jq -r '.[0].description' | tr -d '\r')"
  [[ "$description" == *$'## Execution Policy\n- Ticket Model: single_ticket_phased'* ]]
  [[ "$description" == *$'```text\nliteral \\n stays literal\n```'* ]]
}

@test "_normalize_ticket_json canonicalizes CRLF Markdown without changing literal inline escapes" {
  jq -nc --arg description $'## Project Context\r\nKeep `\\n` as an inline example.\r\n\r\n## Execution Policy\r\n- Proof Auto-Repair Attempts: 1' \
    '[{id:"24",title:"CRLF policy",description:$description,status:"Ready"}]' > "$TEST_ROOT/crlf-tickets.json"

  run_test_bash 'set -euo pipefail; source "'"$ORCHESTRATOR_REPO"'/funcs/tickets.sh"; _normalize_ticket_json < "'"$TEST_ROOT"'/crlf-tickets.json"'
  [ "$status" -eq 0 ]
  local description
  description="$(printf '%s\n' "$output" | jq -r '.[0].description' | tr -d '\r')"
  [[ "$description" == *$'## Project Context\nKeep `\\n` as an inline example.\n\n## Execution Policy'* ]]
  [[ "$description" != *$'\r'* ]]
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
