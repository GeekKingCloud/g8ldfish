#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
}

@test "shell banner headers do not leave a blank line before their section body" {
  local repo_root
  repo_root="$BATS_TEST_DIRNAME/../.."

  run_test_bash '
    set -euo pipefail
    cd "$1"
    find . \
      \( -path "./.git" -o -path "./.g8ldfish" -o -path "./.g8ldfish.example/internal" \) -prune \
      -o \( -name "*.sh" -o -name "*.bash" \) -type f -print |
      while IFS= read -r file; do
        awk "
          /^# ── .*─+\$/ {
            previous_file = FILENAME
            previous_line = FNR
            getline next_line
            if (next_line == \"\") {
              printf \"%s:%s: blank line after banner header\\n\", previous_file, previous_line
              failed = 1
            }
          }
          END { exit failed }
        " "$file"
      done
  ' bash "$repo_root"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "shell banner comment blocks stay attached to their section body" {
  local repo_root
  repo_root="$BATS_TEST_DIRNAME/../.."

  run_test_bash '
    set -euo pipefail
    cd "$1"
    find . \
      \( -path "./.git" -o -path "./.g8ldfish" -o -path "./.g8ldfish.example/internal" \) -prune \
      -o \( -name "*.sh" -o -name "*.bash" \) -type f -print |
      while IFS= read -r file; do
        awk "
          /^# ── .*─+\$/ {
            header_file = FILENAME
            header_line = FNR
            comment_count = 0
            while ((getline next_line) > 0 && next_line ~ /^#/) {
              comment_count++
            }
            if (comment_count > 0 && next_line == \"\") {
              printf \"%s:%s: blank line after banner comment block\\n\", header_file, header_line
              failed = 1
            }
          }
          END { exit failed }
        " "$file"
      done
  ' bash "$repo_root"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "root command scripts use sentence-case common lifecycle banners" {
  local repo_root
  repo_root="$BATS_TEST_DIRNAME/../.."

  run_test_bash '
    set -euo pipefail
    cd "$1"
    if grep -nE "^# ── (Build Deterministic|Cancellation State|Delegate Cleanup|Delegate To|Global Flags|Optional Agent|Project Discovery|Remove Install|Remove Launchers|Result Summary|Runtime Registry|Scoped Unregistered|Stop Registered) " ./*.sh; then
      exit 1
    fi
  ' bash "$repo_root"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "dispatcher help keeps Atoshell-style alias alignment" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"resume     | awaken     | unpause    — Resume an existing run without retry prep"* ]]
  [[ "$output" == *"cancel     | forget     | terminate  — Stop live g8ldfish work recorded for this project"* ]]
  [[ "$output" == *"version    | --version  | -v         — Print the g8ldfish version"* ]]
}

@test "README alias table and command wording match the dispatcher contract" {
  run_test_bash '
    set -euo pipefail
    cd "$1"
    grep -F "| \`retry\`      | \`loop\`      | \`stim\`          |" README.md >/dev/null
    ! grep -nE "spec pointer|Import the future-state spec pointer" README.md CHANGELOG.md g8ldfish.sh tests/unit/dispatch.bats
  ' bash "$ORCHESTRATOR_REPO"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}
