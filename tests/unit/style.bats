#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
}

@test "dispatcher help keeps Atoshell-style alias alignment" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"resume     | awaken     | unpause    — Resume an existing run without retry prep"* ]]
  [[ "$output" == *"cancel     | forget     | terminate  — Stop live g8ldfish work recorded for this project"* ]]
  [[ "$output" == *"version    | --version  | -v         — Print the g8ldfish version"* ]]
}
