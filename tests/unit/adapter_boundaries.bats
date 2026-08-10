#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
}

@test "core files do not name concrete adapters" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    names="$(
      find adapters/ticket_managers adapters/coding_agents -mindepth 1 -maxdepth 1 -type d -exec basename {} \; |
        grep -v "^custom$" |
        sort -u
    )"
    [[ -n "${names//[[:space:]]/}" ]]
    pattern="$(printf "%s\n" "$names" | paste -sd "|" -)"
    reference_pattern="adapters/(ticket_managers|coding_agents)/(${pattern})(/|$)|([[:alnum:]_]*(adapter|coding_agent)[[:alnum:]_]*)[[:space:]]*(=|==|!=)[^[:alnum:]_-]*(${pattern})([^[:alnum:]_-]|$)|(^|[[:space:]|])(${pattern})([|)]|$)|(^|[[:space:];])exec[[:space:]]+(${pattern})([[:space:];]|$)|(^|[[:space:];])command[[:space:]]+(-[[:alnum:]-]+[[:space:]]+)*(${pattern})([[:space:];]|$)|^[[:space:]]*(${pattern})([[:space:]]|$)"
    sample_name="$(printf "%s\n" "$names" | sed -n "1p")"
    printf "adapter=\"%s\"\n" "$sample_name" | grep -E -i -q "$reference_pattern"
    printf "  %s)\n" "$sample_name" | grep -E -i -q "$reference_pattern"
    printf "  custom|%s)\n" "$sample_name" | grep -E -i -q "$reference_pattern"
    printf "exec %s --json\n" "$sample_name" | grep -E -i -q "$reference_pattern"
    printf "command -v %s\n" "$sample_name" | grep -E -i -q "$reference_pattern"
    printf "%s --json\n" "$sample_name" | grep -E -i -q "$reference_pattern"
    ! printf "ordinary %s prose\n" "$sample_name" | grep -E -i -q "$reference_pattern"
    if find . \
      \( -path "./adapters/ticket_managers/*" \
        -o -path "./adapters/coding_agents/*" \
        -o -path "./.g8ldfish.example/*" \
        -o -path "./.github/*" \
        -o -path "./tests/*" \
        -o -path "./.git/*" \) -prune \
      -o -type f \
        ! -name README.md \
        ! -name STYLE.md \
        ! -name AGENTS.md \
        ! -name CHANGELOG.md \
        ! -name .gitignore \
        -print0 |
      xargs -0 grep -I -E -i -n "$reference_pattern"; then
      exit 1
    fi
  '
  [ "$status" -eq 0 ]
}

@test "production adapter trees do not contain fake adapter names" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    [[ ! -e adapters/coding_agents/fixture ]]
    [[ ! -e adapters/ticket_managers/fixture ]]
  '
  [ "$status" -eq 0 ]
}

@test "custom coding agent adapter is a documented template" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    test -f adapters/coding_agents/custom/adapter.sh
    grep -q "ORCHESTRATOR_PROMPT_FILE" adapters/coding_agents/custom/adapter.sh
    grep -q "ORCHESTRATOR_CODING_AGENT_MODEL" adapters/coding_agents/custom/adapter.sh
    grep -q "custom coding-agent adapter is a template" adapters/coding_agents/custom/adapter.sh
  '
  [ "$status" -eq 0 ]
}

@test "ticket manager adapters do not use metadata sidecars" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    ! find adapters/ticket_managers -mindepth 2 -maxdepth 2 -type f -name metadata.env | grep .
  '
  [ "$status" -eq 0 ]
}

@test "ticket manager adapters ship guides and do not use coding-agent runner names" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    ! find adapters/ticket_managers -mindepth 2 -maxdepth 2 -type f -name adapter.sh | grep .
    find adapters/ticket_managers -mindepth 2 -maxdepth 2 -type f -name AGENTS.md | grep .
  '
  [ "$status" -eq 0 ]
}

@test "adapter-specific tests live under adapter kind folders" {
  run_test_bash '
    set -euo pipefail
    cd "$ORCHESTRATOR_REPO"
    [[ ! -d tests/adapters ]]
    ! find adapters -mindepth 2 -maxdepth 3 -type d -name tests | grep .
    if [[ -d tests/unit/adapters ]]; then
      unexpected="$(
        find tests/unit/adapters -mindepth 1 -maxdepth 1 -type d \
        ! -name ticket_managers \
        ! -name coding_agents \
          -print
      )"
      [[ -z "$unexpected" ]]
    fi
  '
  [ "$status" -eq 0 ]
}
