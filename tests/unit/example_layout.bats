#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
}

@test ".g8ldfish.example contains concrete v0.9 project and internal run artifacts" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    ! find .g8ldfish.example -name .gitkeep | grep .
    ! test -d .g8ldfish.example/adapters
    ! test -d .g8ldfish.example/orchestrator
    ! test -d .g8ldfish.example/worker
    ! test -f .g8ldfish.example/RESEARCH.md
    ! test -f .g8ldfish.example/lessons_learned.md
    test -f .g8ldfish.example/project_context.md
    test -f .g8ldfish.example/project-context/analysis.md
    test -f .g8ldfish.example/project-context/metadata.json
    test -f .g8ldfish.example/project-context/references.json
    test -f .g8ldfish.example/spec/spec.md
    test -f .g8ldfish.example/spec/references.json
    test -f .g8ldfish.example/internal/orchestrator/runs/001/state.json
    test -f .g8ldfish.example/internal/orchestrator/runs/001/summary.json
    test -f .g8ldfish.example/internal/orchestrator/runs/001/tickets/1.attempt-1.prompt.md
    test -f .g8ldfish.example/internal/orchestrator/runs/001/results/2.json
    test -f .g8ldfish.example/internal/orchestrator/runs/001/runtime/adapter/list_tickets-output.json
    test -f .g8ldfish.example/internal/orchestrator/runs/001/notes/1.attempt-1.completion.json
    test -f .g8ldfish.example/internal/orchestrator/runs/001/notes/2.attempt-1.completion.json
    test -f .g8ldfish.example/internal/worker/lessons_learned.md
    test -f .g8ldfish.example/internal/worker/research/summary.md
  '
  [ "$status" -eq 0 ]
}

@test "example run JSON artifacts are valid" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    find .g8ldfish.example/internal/orchestrator/runs/001 -type f -name "*.json" -print0 |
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
      def has_exact_keys(\$expected): ((keys - \$expected) == [] and (\$expected - keys) == []);
      has_exact_keys([\"run_id\",\"run_dir\",\"ticket_cohort_file\",\"integration_branch\",\"integration_dir\",\"integration_branch_established\",\"base\",\"retry\",\"rerun\",\"execution\",\"recovery\"]) and
      .run_id == \"001\" and
      .ticket_cohort_file == \".g8ldfish/internal/orchestrator/runs/001/ticket-cohort.json\" and
      .integration_branch == \"g8ldfish_001\" and
      .integration_branch_established == true and
      .base.ref == \"main\" and
      (.base.commit | test(\"^[0-9a-f]{40}$\")) and
      .retry == null and
      .rerun == null and
      .execution == {schema_version:\"1\",ticket_ids:[\"1\",\"2\"],max_parallel:1,verification_level:\"medium\",policy_mode:\"approval-aware\",backlog:false} and
      (.recovery | has_exact_keys([\"round\",\"parent_run_id\"])) and
      .recovery.round == 0 and
      .recovery.parent_run_id == null
    " .g8ldfish.example/internal/orchestrator/runs/001/run.json >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example run artifacts agree on the run-scoped integration branch" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    run_branch="$(jq -r ".integration_branch" .g8ldfish.example/internal/orchestrator/runs/001/run.json)"
    summary_branch="$(jq -r ".integration_branch" .g8ldfish.example/internal/orchestrator/runs/001/summary.json)"
    state_branch="$(jq -r ".integration_branch" .g8ldfish.example/internal/orchestrator/runs/001/state.json)"
    reviewed_commit="$(jq -r ".spec_reevaluation.reviewed_commit_sha" .g8ldfish.example/internal/orchestrator/runs/001/summary.json)"
    test "$run_branch" = "g8ldfish_001"
    test "$summary_branch" = "$run_branch"
    test "$state_branch" = "$run_branch"
    test "$reviewed_commit" = "$(jq -r ".run_verification.spec_reevaluation.reviewed_commit_sha" .g8ldfish.example/internal/orchestrator/runs/001/state.json)"
    grep -q "^- Integration branch: g8ldfish_001$" .g8ldfish.example/internal/orchestrator/runs/001/pr-message.md
    grep -q "^- Reviewed commit: $reviewed_commit$" .g8ldfish.example/internal/orchestrator/runs/001/pr-message.md
    ! grep -R "g8ldfish/001" .g8ldfish.example/internal/orchestrator/runs/001 >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example finalized run records trusted integration and cohort identity" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    trust=.g8ldfish.example/internal/orchestrator/runtime/run-trust/001.json
    cohort=.g8ldfish.example/internal/orchestrator/runs/001/ticket-cohort.json
    summary=.g8ldfish.example/internal/orchestrator/runs/001/summary.json
    jq -e --slurpfile cohort "$cohort" --slurpfile summary "$summary" \
      --arg cohort_oid "$(git hash-object --no-filters "$cohort")" "
        (keys | sort) == ([\"schema_version\",\"run_id\",\"captured_at\",\"integration_branch\",\"integration_head\",\"cohort\",\"base\"] | sort) and
        .schema_version == 1 and
        .run_id == \"001\" and
        .integration_branch == \$summary[0].integration_branch and
        .integration_head == \$summary[0].spec_reevaluation.reviewed_commit_sha and
        .cohort.oid == \$cohort_oid and
        .cohort.ticket_ids == \$cohort[0].ticket_ids and
        .base == \$cohort[0].base
      " "$trust" >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example run summary uses the current run summary contract" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -e "
      def has_exact_keys(\$expected): ((keys - \$expected) == [] and (\$expected - keys) == []);
      has_exact_keys([\"status\",\"run_id\",\"run_dir\",\"ticket_cohort_file\",\"integration_branch\",\"integration_dir\",\"state_file\",\"verification_level\",\"goal_status\",\"ready_for_pr\",\"processed\",\"failed\",\"blocked\",\"pending_proof\",\"approval_needed\",\"issues\",\"backlog_complete\",\"rolled_up_branch\",\"pr_message_file\",\"spec_reevaluation\",\"recovery\",\"rerun\"]) and
      .verification_level == \"medium\" and
      .ticket_cohort_file == \".g8ldfish/internal/orchestrator/runs/001/ticket-cohort.json\" and
      .integration_dir == \".g8ldfish/internal/orchestrator/worktrees/001/integration\" and
      .state_file == \".g8ldfish/internal/orchestrator/runs/001/state.json\" and
      .pending_proof == [] and
      .approval_needed == [] and
      .backlog_complete == true and
      .rolled_up_branch == \"g8ldfish_001\" and
      .rerun == null and
      (.spec_reevaluation | type == \"object\") and
      (.recovery | has_exact_keys([\"status\",\"reason\",\"round\",\"parent_run_id\",\"error\",\"recommended_fix\",\"agent_fix_prompt\"]))
    " .g8ldfish.example/internal/orchestrator/runs/001/summary.json >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example run ticket cohort records its accepted queue boundary" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -e "
      (keys | sort) == ([\"base\",\"captured_at\",\"run_id\",\"schema_version\",\"ticket_ids\",\"tickets\"] | sort) and
      .schema_version == \"1\" and
      .run_id == \"001\" and
      .base.ref == \"main\" and
      (.base.commit | test(\"^[0-9a-f]{40}$\")) and
      .ticket_ids == [\"1\",\"2\"] and
      [.tickets[].id] == .ticket_ids and
      all(.tickets[]; .status == \"Ready\" and .failure_count == 0 and .approval_entry == null)
    " .g8ldfish.example/internal/orchestrator/runs/001/ticket-cohort.json >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example result completion report paths resolve inside the example tree" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    find .g8ldfish.example/internal/orchestrator/runs/001/results -type f -name "*.json" -print0 |
      while IFS= read -r -d "" result_file; do
        report_path="$(jq -r ".completion_report_file // empty" "$result_file")"
        [[ -n "$report_path" ]] || continue
        example_path=".g8ldfish.example/${report_path#.g8ldfish/}"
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
    find .g8ldfish.example/internal/orchestrator/runs/001/results -type f -name "*.json" -print0 |
      while IFS= read -r -d "" result_file; do
        jq -e "
          (.id | type == \"string\") and
          (.reason | type == \"string\") and
          (.log_file | test(\"^\\\\.g8ldfish/internal/orchestrator/runs/001/logs/\")) and
          (.agent_changelog_file | test(\"^\\\\.g8ldfish/internal/worker/temp/\")) and
          (.agent_lessons_file | test(\"^\\\\.g8ldfish/internal/worker/temp/\")) and
          (.archived_changelog_file | test(\"^\\\\.g8ldfish/internal/orchestrator/runs/001/notes/\")) and
          (.archived_lessons_file | test(\"^\\\\.g8ldfish/internal/orchestrator/runs/001/notes/\")) and
          (.evidence.coding_agent | type == \"string\") and
          (.evidence.coding_agent_model | type == \"string\") and
          (.evidence.coding_agent_route.adapter == .evidence.coding_agent) and
          (.candidate_sha == .commit_sha) and
          (.post_worker_gate_decision.review_required == .post_worker_gate_decision.verify_required) and
          (.post_worker_gate_decision.candidate_range.candidate_sha == .candidate_sha) and
          (.quality_review.candidate_sha == .candidate_sha) and
          ((.independent_verification // {candidate_sha:.candidate_sha}).candidate_sha == .candidate_sha) and
          (.retry_mode | type == \"string\") and
          (.verification_contract.completion_mode | type == \"string\") and
          (.completion_report.verdict == \"complete\")
        " "$result_file" >/dev/null
        for key in log_file archived_changelog_file archived_lessons_file completion_report_file; do
          artifact_path="$(jq -r --arg key "$key" ".[\$key] // empty" "$result_file")"
          [[ -n "$artifact_path" ]] || continue
          test -f ".g8ldfish.example/${artifact_path#.g8ldfish/}"
        done
        verifier_artifact="$(jq -r ".evidence.independent_verify_report // empty" "$result_file")"
        if [[ -n "$verifier_artifact" ]]; then
          test -f ".g8ldfish.example/${verifier_artifact#.g8ldfish/}"
          jq -e --arg candidate_sha "$(jq -r ".candidate_sha" "$result_file")" ".candidate_sha == \$candidate_sha and .status == \"passed\"" ".g8ldfish.example/${verifier_artifact#.g8ldfish/}" >/dev/null
        fi
      done
  '
  [ "$status" -eq 0 ]
}

@test "example worker paths use slugged worktree directories" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -e "
      .worktree == \".g8ldfish/internal/orchestrator/worktrees/001/1-add-notes-list-contract\"
    " .g8ldfish.example/internal/orchestrator/runs/001/results/1.json >/dev/null
    jq -e "
      .worktree == \".g8ldfish/internal/orchestrator/worktrees/001/2-add-verification-smoke-test\"
    " .g8ldfish.example/internal/orchestrator/runs/001/results/2.json >/dev/null
    jq -e "
      .tickets[\"1\"].history[0].worktree == \".g8ldfish/internal/orchestrator/worktrees/001/1-add-notes-list-contract\" and
      .tickets[\"2\"].history[0].worktree == \".g8ldfish/internal/orchestrator/worktrees/001/2-add-verification-smoke-test\"
    " .g8ldfish.example/internal/orchestrator/runs/001/state.json >/dev/null
  '
  [ "$status" -eq 0 ]
}

@test "example run tickets match the paired fixture ticket list" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    jq -S . tests/fixtures/g8ldfish_example/tickets.json > "$BATS_TEST_TMPDIR/expected.json"
    jq -S -s . .g8ldfish.example/internal/orchestrator/runs/001/tickets/1.json .g8ldfish.example/internal/orchestrator/runs/001/tickets/2.json > "$BATS_TEST_TMPDIR/actual.json"
    diff -u "$BATS_TEST_TMPDIR/expected.json" "$BATS_TEST_TMPDIR/actual.json"
  '
  [ "$status" -eq 0 ]
}

@test "example progress markers use the current marker contract" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    grep -R -n "\[\[orchestrator-progress\]\]" .g8ldfish.example/internal/orchestrator/runs/001/logs |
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
