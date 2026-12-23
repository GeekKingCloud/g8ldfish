#!/usr/bin/env bats
# tests/unit/package.bats - npm-compatible package metadata

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
}

_node_bash_path() {
  local bash_path
  bash_path="$(command -v bash)"
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -w "$bash_path"
  else
    printf '%s\n' "$bash_path"
  fi
}

@test "package: bundled coding adapters load in the checkout and unpacked distribution" {
  local archive root command flag
  archive="$(npm pack "$ORCHESTRATOR_REPO" --silent --pack-destination "$BATS_TEST_TMPDIR")"
  tar -xzf "$BATS_TEST_TMPDIR/$archive" -C "$BATS_TEST_TMPDIR"
  for root in "$ORCHESTRATOR_REPO" "$BATS_TEST_TMPDIR/package"; do
    for command in g8ldfish init run resume retry clean check cancel install update uninstall scan spec; do
      cp "$ORCHESTRATOR_REPO/funcs/help/$command.txt" "$BATS_TEST_TMPDIR/expected"
      # The legacy uninstaller prints one extra blank line.
      if [[ "$command" == uninstall ]]; then printf '\n' >> "$BATS_TEST_TMPDIR/expected"; fi
      for flag in --help -h; do
        bash "$root/$command.sh" "$flag" > "$BATS_TEST_TMPDIR/actual" 2>&1
        [ -s "$BATS_TEST_TMPDIR/actual" ]
        cmp "$BATS_TEST_TMPDIR/expected" "$BATS_TEST_TMPDIR/actual"
      done
    done
    run bash -euo pipefail -c '
      source "$1/funcs/helpers.sh"
      CONFIG_ROOT="$2"
      for name in claude codex cursor custom; do
        _load_selected_coding_agent "$name"
        ORCHESTRATOR_LAUNCHER_SELF_TEST=1 "$SELECTED_CODING_AGENT_RUNNER_FILE" | jq -es "length == 1 and (.[0] | type == \"object\")"
      done
    ' _ "$root" "$BATS_TEST_TMPDIR"
    [ "$status" -eq 0 ]
  done
}

@test "package: metadata exposes public bin entries" {
  expected_version="$(cat "$ORCHESTRATOR_REPO/VERSION")"

  jq -e \
    --arg expected_version "$expected_version" \
    '.name == "g8ldfish"
     and .version == $expected_version
     and .license == "GPL-3.0-only"
     and .bin.g8ldfish == "bin/g8ldfish.js"
     and .bin.goldfish == "bin/g8ldfish.js"
     and .bin.gf == "bin/g8ldfish.js"
     and .bin.g8 == "bin/g8ldfish.js"' \
    "$ORCHESTRATOR_REPO/package.json" >/dev/null
}

@test "package: VERSION matches package.json version" {
  run bash -c 'printf "%s" "$(cat "$1")"' _ "$ORCHESTRATOR_REPO/VERSION"
  [ "$status" -eq 0 ]
  [ "$output" = "$(jq -r '.version' "$ORCHESTRATOR_REPO/package.json")" ]
}

@test "package: node launcher prints version" {
  command -v node >/dev/null 2>&1 || skip "node not available"
  expected_version="$(cat "$ORCHESTRATOR_REPO/VERSION")"

  run node "$ORCHESTRATOR_REPO/bin/g8ldfish.js" version
  [ "$status" -eq 0 ]
  [ "$output" = "g8ldfish $expected_version" ]
}

@test "package: node launcher honors G8LDFISH_BASH override" {
  command -v node >/dev/null 2>&1 || skip "node not available"
  command -v bash >/dev/null 2>&1 || skip "bash not available"
  expected_version="$(cat "$ORCHESTRATOR_REPO/VERSION")"

  run env G8LDFISH_BASH="$(_node_bash_path)" node "$ORCHESTRATOR_REPO/bin/g8ldfish.js" version
  [ "$status" -eq 0 ]
  [ "$output" = "g8ldfish $expected_version" ]
}

@test "package: node launcher explains missing Bash dependency" {
  command -v node >/dev/null 2>&1 || skip "node not available"

  run env G8LDFISH_BASH="$BATS_TEST_TMPDIR/missing-bash" node "$ORCHESTRATOR_REPO/bin/g8ldfish.js" version
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: failed to launch "*"/missing-bash:"* ]]
  [[ "$output" == *"g8ldfish package installs require Bash 4.3 or newer."* ]]
  [[ "$output" == *"On Windows, install Git Bash or set G8LDFISH_BASH to a Bash executable."* ]]
}

@test "package: dry-run tarball includes runtime files and excludes test files" {
  command -v npm >/dev/null 2>&1 || skip "npm not available"

  run bash -c 'npm pack "$1" --dry-run --json --pack-destination "$2" 2>/dev/null' _ "$ORCHESTRATOR_REPO" "$BATS_TEST_TMPDIR"
  [ "$status" -eq 0 ]

  printf '%s' "$output" > "$BATS_TEST_TMPDIR/npm-pack.json"
  node "$ORCHESTRATOR_REPO/tests/helpers/check_package_contents.js" "$BATS_TEST_TMPDIR/npm-pack.json"
}
