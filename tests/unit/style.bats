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
