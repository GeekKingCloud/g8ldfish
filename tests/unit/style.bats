#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
}

assert_print_field_block_width() {
  local file="$1" start="$2" end="$3" expected_count="$4"
  local line rest label width field_count=0 max_label_width=0
  local -a widths=()

  while IFS= read -r line; do
    [[ "$line" == *"print_field '"* ]] || continue
    field_count=$(( field_count + 1 ))
    rest="${line#*"print_field '"}"
    label="${rest%%\'*}"
    width="${line##* }"
    [[ "$width" =~ ^[0-9]+$ ]] || return 1
    widths+=("$width")
    (( ${#label} > max_label_width )) && max_label_width="${#label}"
  done < <(awk -v start="$start" -v end="$end" '
    index($0, start) { inside=1 }
    inside { print }
    inside && index($0, end) { exit }
  ' "$file")

  [ "$field_count" -eq "$expected_count" ]
  [ "${#widths[@]}" -eq "$expected_count" ]
  local i
  for (( i=0; i<${#widths[@]}; i++ )); do
    [ "${widths[$i]}" -eq "$max_label_width" ]
  done
}

@test "dispatcher help keeps Atoshell-style alias alignment" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"resume     | awaken     | unpause    — Resume an existing run without retry prep"* ]]
  [[ "$output" == *"cancel     | forget     | terminate  — Stop live g8ldfish work recorded for this project"* ]]
  [[ "$output" == *"install                              — Install g8ldfish locally"* ]]
  [[ "$output" == *"version    | --version  | -v         — Print the g8ldfish version"* ]]
}

@test "dispatcher menu and README use the complete measured menu grid" {
  local source_line rendered before i
  local -a runtime_rows=() readme_rows=()

  while IFS= read -r source_line; do
    rendered="${source_line#*printf \'}"
    rendered="${rendered%\\n\'}"
    runtime_rows+=("$rendered")
  done < <(grep -E "^[[:space:]]+printf '  [0-9]+\\) " "$ORCHESTRATOR_REPO/g8ldfish.sh")
  mapfile -t readme_rows < <(grep -E '^  [0-9]+\) ' "$ORCHESTRATOR_REPO/README.md")

  [ "${#runtime_rows[@]}" -eq 11 ]
  [ "${#readme_rows[@]}" -eq 11 ]
  for (( i=0; i<${#runtime_rows[@]}; i++ )); do
    before="${runtime_rows[$i]%%—*}"
    [ "${#before}" -eq 16 ]
    [ "${runtime_rows[$i]}" = "${readme_rows[$i]}" ]
  done
}

@test "README runtime-state table keeps every source pipe aligned" {
  local line char positions expected_positions='' i
  while IFS= read -r line; do
    positions=''
    for (( i=0; i<${#line}; i++ )); do
      char="${line:i:1}"
      [[ "$char" == '|' ]] && positions+=" $i"
    done
    if [[ -z "$expected_positions" ]]; then
      expected_positions="$positions"
    else
      [ "$positions" = "$expected_positions" ]
    fi
  done < <(awk '
    index($0, "Inside `.g8ldfish/internal/orchestrator/`:") { section=1; next }
    section && /^\|/ { table=1; print; next }
    table { exit }
  ' "$ORCHESTRATOR_REPO/README.md")
  [ -n "$expected_positions" ]
}

@test "human summary field blocks use measured two-space gutters" {
  assert_print_field_block_width "$ORCHESTRATOR_REPO/clean.sh" "print_field 'Protected runs'" "print_field 'Deleted branches'" 4
  assert_print_field_block_width "$ORCHESTRATOR_REPO/init.sh" "print_field 'Project root'" "print_field 'Config root'" 2
  assert_print_field_block_width "$ORCHESTRATOR_REPO/run.sh" "print_field 'What happened'" "print_field 'Next command'" 5
  assert_print_field_block_width "$ORCHESTRATOR_REPO/run.sh" "print_field 'Run'" "print_field 'PR readiness'" 10
  assert_print_field_block_width "$ORCHESTRATOR_REPO/spec.sh" "print_field 'Project root'" "print_field 'Summary'" 7
  assert_print_field_block_width "$ORCHESTRATOR_REPO/scan.sh" "print_field 'Project root'" "print_field 'Review summary'" 11
  assert_print_field_block_width "$ORCHESTRATOR_REPO/funcs/check_reports.sh" "print_field 'Run'" "print_field 'Fix error'" 18
  assert_print_field_block_width "$ORCHESTRATOR_REPO/funcs/check_reports.sh" "print_field 'What happened'" "print_field 'Next command'" 6
}
