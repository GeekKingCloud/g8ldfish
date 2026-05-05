#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
}

@test "all prompt files are referenced by runtime scripts" {
  local repo_root expected referenced
  repo_root="$BATS_TEST_DIRNAME/../.."
  expected="$(cd "$repo_root" && find prompts -type f -name '*.md' | LC_ALL=C sort)"
  referenced="$(grep -RhoE 'prompts/[A-Za-z0-9_./-]+\.md' "$repo_root"/*.sh "$repo_root/funcs" 2>/dev/null | LC_ALL=C sort -u)"

  [ "$referenced" = "$expected" ]
}

@test "check and adapter prompts keep stable role text in markdown assets" {
  local repo_root
  repo_root="$BATS_TEST_DIRNAME/../.."

  run_test_bash '
    set -euo pipefail
    cd "$1"
    ! grep -R -E -n "Task kind: goldfish_check_|# Goldfish Check|## Output Contract|Read the operation request JSON exactly as written|Discover and read every project-owned" \
      funcs/check_reports.sh funcs/adapter_operations.sh funcs/agent/prompts.sh
  ' bash "$repo_root"
  [ "$status" -eq 0 ]
}

@test "work-family prompt contracts stay in markdown assets" {
  local repo_root
  repo_root="$BATS_TEST_DIRNAME/../.."

  run_test_bash '
    set -euo pipefail
    cd "$1"
    ! grep -R -E -n "Write structured JSON to|If Goldfish interrupts you because|Decide which dependency-ready|Include these sections exactly|Stop implementation now|Stop verification now|Start from the existing implementation candidate|Narrow the retry to the reported failure|Treat research context as read-only" \
      funcs/agent/prompts.sh funcs/agent/launchers.sh funcs/check_reports.sh
  ' bash "$repo_root"
  [ "$status" -eq 0 ]
}

@test "small worker prompt fragments keep actionable contracts" {
  local repo_root
  repo_root="$BATS_TEST_DIRNAME/../.."

  run_test_bash '
    set -euo pipefail
    cd "$1"
    grep -Fq "Use the deterministic check JSON as the source of truth" prompts/check/CHECK_REPORT_FOCUS.md
    grep -Fq "end with concrete next steps that match Goldfish" prompts/check/CHECK_REPORT_FOCUS.md
    grep -Fq "append concise findings instead of rewriting the whole file" prompts/worker/WORKER_RESEARCH_WRITE.md
    grep -Fq "distinguish confirmed facts from open questions" prompts/worker/WORKER_RESEARCH_WRITE.md
    grep -Fq "Treat shared research context as read-only background context" prompts/worker/WORKER_RESEARCH_READ_ONLY.md
    grep -Fq "do not edit the shared research file unless this ticket is explicitly a" prompts/worker/WORKER_RESEARCH_READ_ONLY.md
    grep -Fq "narrow the retry to the reported failure or first incomplete phase" prompts/worker/WORKER_RETRY.md
    grep -Fq "preserve implementation and verification evidence that already worked" prompts/worker/WORKER_RETRY.md
    grep -Fq "The current worktree is the implementation candidate" prompts/worker/WORKER_VERIFY_RETRY.md
    grep -Fq "only make the smallest concrete fix needed" prompts/worker/WORKER_VERIFY_RETRY.md
  ' bash "$repo_root"
  [ "$status" -eq 0 ]
}

@test "agent judgment task prompt assets are explicit markdown contracts" {
  local repo_root
  repo_root="$BATS_TEST_DIRNAME/../.."

  run_test_bash '
    set -euo pipefail
    cd "$1"
    for prompt in \
      prompts/tasks/SCAN.md \
      prompts/tasks/SCAN_SUFFICIENCY.md \
      prompts/tasks/TICKET_CONTRACT_ASSESS.md \
      prompts/tasks/COMPLETION_ASSESS.md \
      prompts/tasks/PR_DRAFT.md \
      prompts/tasks/FOLLOW_UP_COMMENT.md
    do
      test -s "$prompt"
      grep -Fq "Write exactly one JSON object" "$prompt"
      grep -Fq "On failure" "$prompt"
    done
  ' bash "$repo_root"
  [ "$status" -eq 0 ]
}
