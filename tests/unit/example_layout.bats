#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
}

@test ".goldfish.example contains concrete v1 project and internal run artifacts" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    ! find .goldfish.example -name .gitkeep | grep .
    ! find .goldfish.example -name README.md | grep .
    ! test -d .goldfish.example/adapters
    ! test -d .goldfish.example/orchestrator
    ! test -d .goldfish.example/worker
    ! test -f .goldfish.example/RESEARCH.md
    ! test -f .goldfish.example/lessons_learned.md
    test -f .goldfish.example/project_context.md
    test -f .goldfish.example/project-context/analysis.md
    test -f .goldfish.example/project-context/metadata.json
    test -f .goldfish.example/spec.md
    test -f .goldfish.example/internal/orchestrator/runs/001/state.json
    test -f .goldfish.example/internal/orchestrator/runs/001/summary.json
    test -f .goldfish.example/internal/orchestrator/runs/001/tickets/1.attempt-1.prompt.md
    test -f .goldfish.example/internal/orchestrator/runs/001/results/2.json
    test -f .goldfish.example/internal/orchestrator/runs/001/runtime/adapter/list_tickets-output.json
    test -f .goldfish.example/internal/orchestrator/runs/001/notes/1.attempt-1.completion.json
    test -f .goldfish.example/internal/orchestrator/runs/001/notes/2.attempt-1.completion.json
    test -f .goldfish.example/internal/worker/lessons_learned.md
    test -f .goldfish.example/internal/worker/research/summary.md
  '
  [ "$status" -eq 0 ]
}

@test "example run JSON artifacts are valid" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    find .goldfish.example/internal/orchestrator/runs/001 -type f -name "*.json" -print0 |
      while IFS= read -r -d "" file; do
        jq -e . "$file" >/dev/null
      done
  '
  [ "$status" -eq 0 ]
}

@test "example run metadata uses the current run metadata contract" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -e "
      keys_unsorted == [\"run_id\",\"run_dir\",\"integration_branch\",\"integration_dir\",\"recovery\"] and
      .run_id == \"001\" and
      .integration_branch == \"goldfish\" and
      (.recovery | keys_unsorted == [\"round\",\"parent_run_id\"]) and
      .recovery.round == 0 and
      .recovery.parent_run_id == null
    " .goldfish.example/internal/orchestrator/runs/001/run.json >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example run artifacts agree on the durable integration branch" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    run_branch="$(jq -r ".integration_branch" .goldfish.example/internal/orchestrator/runs/001/run.json)"
    summary_branch="$(jq -r ".integration_branch" .goldfish.example/internal/orchestrator/runs/001/summary.json)"
    state_branch="$(jq -r ".integration_branch" .goldfish.example/internal/orchestrator/runs/001/state.json)"
    test "$run_branch" = "goldfish"
    test "$summary_branch" = "$run_branch"
    test "$state_branch" = "$run_branch"
    grep -q "^- Integration branch: goldfish$" .goldfish.example/internal/orchestrator/runs/001/pr-message.md
    ! grep -R "goldfish/001" .goldfish.example/internal/orchestrator/runs/001 >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example run summary uses the current run summary contract" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -e "
      keys_unsorted == [\"status\",\"run_id\",\"run_dir\",\"integration_branch\",\"integration_dir\",\"state_file\",\"goal_status\",\"ready_for_pr\",\"processed\",\"failed\",\"blocked\",\"pending_proof\",\"approval_needed\",\"issues\",\"backlog_complete\",\"rolled_up_branch\",\"pr_message_file\",\"spec_reevaluation\",\"recovery\"] and
      .integration_dir == \".goldfish/internal/orchestrator/worktrees/001/integration\" and
      .state_file == \".goldfish/internal/orchestrator/runs/001/state.json\" and
      .pending_proof == [] and
      .approval_needed == [] and
      .backlog_complete == true and
      .rolled_up_branch == \"goldfish\" and
      (.spec_reevaluation | type == \"object\") and
      (.recovery | keys_unsorted == [\"status\",\"reason\",\"round\",\"parent_run_id\"])
    " .goldfish.example/internal/orchestrator/runs/001/summary.json >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example result completion report paths resolve inside the example tree" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    find .goldfish.example/internal/orchestrator/runs/001/results -type f -name "*.json" -print0 |
      while IFS= read -r -d "" result_file; do
        report_path="$(jq -r ".completion_report_file // empty" "$result_file")"
        [[ -n "$report_path" ]] || continue
        example_path=".goldfish.example/${report_path#.goldfish/}"
        test -f "$example_path"
        jq -e "
          .verdict == \"complete\" and
          (.acceptance | type == \"array\") and
          (.proof | type == \"array\") and
          (.phases | type == \"object\")
        " "$example_path" >/dev/null
      done
  '
  [ "$status" -eq 0 ]
}

@test "example worker results use the current result and routing contract" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    find .goldfish.example/internal/orchestrator/runs/001/results -type f -name "*.json" -print0 |
      while IFS= read -r -d "" result_file; do
        jq -e "
          (.id | type == \"string\") and
          (.reason | type == \"string\") and
          (.log_file | test(\"^\\\\.goldfish/internal/orchestrator/runs/001/logs/\")) and
          (.agent_changelog_file | test(\"^\\\\.goldfish/internal/worker/temp/\")) and
          (.agent_lessons_file | test(\"^\\\\.goldfish/internal/worker/temp/\")) and
          (.archived_changelog_file | test(\"^\\\\.goldfish/internal/orchestrator/runs/001/notes/\")) and
          (.archived_lessons_file | test(\"^\\\\.goldfish/internal/orchestrator/runs/001/notes/\")) and
          (.evidence.coding_agent | type == \"string\") and
          (.evidence.coding_agent_model | type == \"string\") and
          (.evidence.coding_agent_route.adapter == .evidence.coding_agent) and
          (.retry_mode | type == \"string\") and
          (.verification_contract.completion_mode | type == \"string\") and
          (.completion_report.verdict == \"complete\")
        " "$result_file" >/dev/null
        for key in log_file archived_changelog_file archived_lessons_file completion_report_file; do
          artifact_path="$(jq -r --arg key "$key" ".[\$key] // empty" "$result_file")"
          [[ -n "$artifact_path" ]] || continue
          test -f ".goldfish.example/${artifact_path#.goldfish/}"
        done
      done
  '
  [ "$status" -eq 0 ]
}

@test "example worker paths use slugged worktree directories" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -e "
      .worktree == \".goldfish/internal/orchestrator/worktrees/001/1-add-notes-list-contract\"
    " .goldfish.example/internal/orchestrator/runs/001/results/1.json >/dev/null
    jq -e "
      .worktree == \".goldfish/internal/orchestrator/worktrees/001/2-add-verification-smoke-test\"
    " .goldfish.example/internal/orchestrator/runs/001/results/2.json >/dev/null
    jq -e "
      .tickets[\"1\"].history[0].worktree == \".goldfish/internal/orchestrator/worktrees/001/1-add-notes-list-contract\" and
      .tickets[\"2\"].history[0].worktree == \".goldfish/internal/orchestrator/worktrees/001/2-add-verification-smoke-test\"
    " .goldfish.example/internal/orchestrator/runs/001/state.json >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example run tickets match the paired fixture ticket list" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -S . tests/fixtures/goldfish_example/tickets.json > "$BATS_TEST_TMPDIR/expected.json"
    jq -S -s . .goldfish.example/internal/orchestrator/runs/001/tickets/1.json .goldfish.example/internal/orchestrator/runs/001/tickets/2.json > "$BATS_TEST_TMPDIR/actual.json"
    diff -u "$BATS_TEST_TMPDIR/expected.json" "$BATS_TEST_TMPDIR/actual.json"
  '
  [ "$status" -eq 0 ]
}

@test "example progress markers use the current marker contract" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    grep -R -n "\[\[orchestrator-progress\]\]" .goldfish.example/internal/orchestrator/runs/001/logs |
      while IFS=: read -r file _line text; do
        json="$(printf "%s\n" "$text" | sed "s/^.*\\[\\[orchestrator-progress\\]\\] //")"
        printf "%s\n" "$json" | jq -e ".type == \"step\" and (has(\"kind\") | not)" >/dev/null
      done
  '
  [ "$status" -eq 0 ]
}

@test "sample project fixture has an offline verification command" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO/tests/fixtures/sample_project"
    node src/check.js
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"sample-project-ok"* ]]
}
