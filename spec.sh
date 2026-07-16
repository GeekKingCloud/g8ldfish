#!/usr/bin/env bash
# spec.sh — Internal future-state context aggregation pipeline
#
# Internal options:
#   --g8ldfish-internal-source <path-or-hint>  Add future-state source material
# Options (Output):
#   --json|-j      Emit machine-readable output
#   --quiet|-q     Suppress human-readable output
#   --help|-h      Show spec usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
project_arg=''
spec_source_inputs=()
internal_run_preflight='false'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --g8ldfish-internal-source)
      [[ $# -ge 2 && "${2:-}" != --* ]] || _error "Missing value for $1"
      spec_source_inputs+=("$2")
      shift 2 ;;
    --g8ldfish-internal-run-preflight)
      internal_run_preflight='true'
      shift ;;
    --json|-j)
      ORCHESTRATOR_JSON=true
      export ORCHESTRATOR_JSON
      shift ;;
    --quiet|-q)
      ORCHESTRATOR_QUIET=true
      export ORCHESTRATOR_QUIET
      shift ;;
    --help|-h)
      _show_help "$0"
      exit 0 ;;
    --*)
      _error "Unknown option for spec: $1" ;;
    *)
      [[ -z "$project_arg" ]] || _error "Unexpected argument: $1"
      project_arg="$1"
      shift ;;
  esac
done

# ── Setup project state ───────────────────────────────────────────────────────
_setup "$project_arg"
_ensure_config
if [[ "$internal_run_preflight" != 'true' ]]; then
  _acquire_project_command_lock spec
else
  _assert_internal_run_context_handoff
fi
_load_config

spec_target="$(_shared_spec_file)"
spec_dir="$(_shared_spec_dir)"
spec_references_dir="$(_shared_spec_references_dir)"
spec_references_index_file="$(_shared_spec_references_index_file)"
spec_sources_json='[]'
spec_reference_sources_json='[]'
spec_summary=''
spec_report_dir=''

_resolve_spec_source_inputs() {
  local source_path resolved_path source_abs
  local -a resolved_sources=()

  for source_path in "${spec_source_inputs[@]}"; do
    if source_abs="$(_source_hint_existing_path_absolute "$source_path" 2>/dev/null)"; then
      resolved_sources+=("$source_abs")
      continue
    fi
    if _source_hint_looks_like_path "$source_path"; then
      _error "Missing spec source: $source_path"
    fi
    while IFS= read -r resolved_path || [[ -n "$resolved_path" ]]; do
      resolved_path="${resolved_path%$'\r'}"
      [[ -n "$resolved_path" ]] || continue
      resolved_sources+=("$resolved_path")
    done < <(_source_hint_resolve_paths 'spec' "$source_path")
  done

  [[ "${#resolved_sources[@]}" -gt 0 ]] || _error 'No spec sources resolved from internal source values.'
  spec_source_inputs=("${resolved_sources[@]}")
}

_collect_spec_sources_interactive() {
  local hint resolved_path added_count=0

  [[ "${ORCHESTRATOR_JSON:-false}" != 'true' ]] || _error 'Internal spec aggregation requires a source input.'
  _stdin_is_tty || _error 'Internal spec aggregation requires a source input.'

  print_banner 'g8ldfish spec'
  _out '  Point me toward product goals, design notes, architecture docs, diagrams, schemas, or proof expectations.'
  _out '  Give a path or describe the source. Leave blank when there are no more sources.'
  _out ''

  while :; do
    _tty_read hint 'Spec/source material: '
    [[ -n "${hint//[[:space:]]/}" ]] || break
    while IFS= read -r resolved_path || [[ -n "$resolved_path" ]]; do
      resolved_path="${resolved_path%$'\r'}"
      [[ -n "$resolved_path" ]] || continue
      spec_source_inputs+=("$resolved_path")
      added_count=$((added_count + 1))
    done < <(_source_hint_resolve_paths 'spec' "$hint")
  done

  [[ "$added_count" -gt 0 ]] || _error 'Internal spec aggregation requires a source input.'
}

_require_readable_spec_source() {
  local path="$1"
  [[ -f "$path" || -d "$path" ]] || _error "Missing spec source: $path"
}

_absolute_source_path() {
  local path="$1" dir
  if [[ -d "$path" ]]; then
    (cd "$path" && pwd -P)
  else
    dir="$(cd "$(dirname "$path")" && pwd -P)"
    printf '%s/%s\n' "$dir" "$(basename "$path")"
  fi
}

_json_array_from_lines() {
  jq -Rcs 'split("\n") | map(select(length > 0))'
}

_spec_next_report_dir() {
  local root next_id
  root="$ORCHESTRATOR_ROOT/spec_reports"
  mkdir -p "$root"
  next_id="$(
    find "$root" -maxdepth 1 -mindepth 1 -type d -name '[0-9][0-9][0-9]' 2>/dev/null \
      | sed 's#.*/##' \
      | sort -n \
      | tail -n 1
  )"
  if [[ -z "$next_id" ]]; then
    next_id='001'
  else
    next_id="$(printf '%03d' "$((10#$next_id + 1))")"
  fi
  printf '%s/%s\n' "$root" "$next_id"
}

_spec_output_json() {
  local output_file="$1"
  if [[ ! -s "$output_file" ]]; then
    jq -nc '{ok:false,error:"Spec aggregation did not write output JSON."}'
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string"))
      or
      (.ok == true
       and ((.spec // "") | type == "string")
       and ((.spec // "") | length > 0)
       and ((.summary // "") | type == "string")
       and (((.references // []) | type) == "array"))
    )
  ' "$output_file" > /dev/null 2>&1; then
    jq -nc '{ok:false,error:"Spec aggregation wrote invalid output JSON."}'
    return 0
  fi
  jq -c '.' "$output_file"
}

_spec_preserve_uninstalled_output() {
  local output_file="$1" report_dir="$2" preserved=0

  [[ -s "$output_file" ]] || return 1
  cp "$output_file" "$report_dir/uninstalled-output.json" 2>/dev/null && preserved=1
  if jq -e 'type == "object" and ((.spec // "") | type == "string") and ((.spec // "") | length > 0)' "$output_file" >/dev/null 2>&1; then
    jq -r '.spec' "$output_file" > "$report_dir/uninstalled-spec.md" 2>/dev/null && preserved=1
  fi
  [[ "$preserved" -eq 1 ]]
}

_spec_failure_message() {
  local prefix="$1" output_json="$2" report_dir="$3" output_file="$4" error

  error="$(printf '%s\n' "$output_json" | jq -r '.error')"
  if _spec_preserve_uninstalled_output "$output_file" "$report_dir"; then
    printf '%s: %s Draft/output preserved in %s' "$prefix" "$error" "$report_dir"
  else
    printf '%s: %s' "$prefix" "$error"
  fi
}

_run_spec_aggregation() {
  local report_dir request_file output_file prompt_file log_file output_json temp_target_file source source_abs source_lines reference_source_lines failure_message
  source_lines=''
  reference_source_lines=''
  for source in "${spec_source_inputs[@]}"; do
    _require_readable_spec_source "$source"
    source_abs="$(_absolute_source_path "$source")"
    source_lines+="${source_abs}"$'\n'
    reference_source_lines+="${source_abs}"$'\n'
    reference_source_lines+="${source}"$'\n'
  done
  spec_sources_json="$(printf '%s' "$source_lines" | _json_array_from_lines)"
  spec_reference_sources_json="$(printf '%s' "$reference_source_lines" | _json_array_from_lines)"

  report_dir="$(_spec_next_report_dir)"
  mkdir -p "$report_dir"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/agent.log"
  spec_report_dir="$report_dir"

  jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg spec_file "$spec_target" \
    --arg spec_dir "$spec_dir" \
    --arg reference_dir "$spec_references_dir" \
    --arg reference_index_file "$spec_references_index_file" \
    --argjson source_paths "$spec_sources_json" \
    '{
      task: "spec_source",
      project_root: $project_root,
      config_root: $config_root,
      source_paths: $source_paths,
      existing_spec_file: $spec_file,
      spec_file: $spec_file,
      spec_dir: $spec_dir,
      reference_dir: $reference_dir,
      reference_index_file: $reference_index_file,
      output_contract: {
        ok: "boolean",
        spec: "markdown string when ok is true",
        summary: "string when ok is true",
        references: "optional array of source material to preserve by path/url",
        error: "string when ok is false"
      }
    }' > "$request_file"

  if ! _agent_task_run 'spec' 'prompts/tasks/SPEC.md' "$request_file" "$output_file" "$prompt_file" "$log_file" "$PROJECT_ROOT" "${SYNTHESIS_TIMEOUT:-300}"; then
    output_json="$(_spec_output_json "$output_file")"
    _spec_preserve_uninstalled_output "$output_file" "$report_dir" >/dev/null 2>&1 || true
    printf '%s\n' "$output_json" > "$output_file"
    _error "Spec aggregation coding-agent task failed. See $log_file"
  fi

  output_json="$(_spec_output_json "$output_file")"
  if [[ "$(printf '%s\n' "$output_json" | jq -r '.ok')" != 'true' ]]; then
    failure_message="$(_spec_failure_message 'Spec aggregation failed' "$output_json" "$report_dir" "$output_file")"
    printf '%s\n' "$output_json" > "$output_file"
    _error "$failure_message"
  fi
  printf '%s\n' "$output_json" > "$output_file"

  mkdir -p "$spec_dir" "$spec_references_dir"
  temp_target_file="${spec_target}.tmp.$$"
  printf '%s\n' "$output_json" | jq -r '.spec' > "$temp_target_file"
  mv "$temp_target_file" "$spec_target"
  _merge_reference_index_from_output "$output_json" "$spec_references_index_file" "$spec_references_dir" "$spec_reference_sources_json"
  _preserve_explicit_spec_source_artifacts
  spec_summary="$(printf '%s\n' "$output_json" | jq -r '.summary')"
}

_preserve_explicit_spec_source_artifacts() {
  local refs_json='[]' source_path base kind summary synthetic_output

  while IFS= read -r source_path || [[ -n "$source_path" ]]; do
    source_path="${source_path//$'\r'/}"
    [[ -f "$source_path" ]] || continue
    base="$(basename "$source_path")"
    case "$base" in
      *.json|*.md|*.markdown|*.txt)
        kind='document'
        summary='Explicit future-state source artifact supplied to g8ldfish spec.'
        refs_json="$(jq -nc \
          --argjson refs "$refs_json" \
          --arg label "$base" \
          --arg kind "$kind" \
          --arg summary "$summary" \
          --arg source_path "$source_path" \
          '$refs + [{
            label:$label,
            kind:$kind,
            summary:$summary,
            source_path:$source_path,
            tags:["spec-source"],
            disciplines:[]
          }]')"
        ;;
    esac
  done < <(printf '%s\n' "$spec_sources_json" | jq -r '.[]?')

  [[ "$(printf '%s\n' "$refs_json" | jq 'length')" -gt 0 ]] || return 0
  synthetic_output="$(jq -nc --argjson refs "$refs_json" '{references:$refs}')"
  _merge_reference_index_from_output "$synthetic_output" "$spec_references_index_file" "$spec_references_dir" "$spec_reference_sources_json"
}

if [[ "${#spec_source_inputs[@]}" -eq 0 ]]; then
  _collect_spec_sources_interactive
else
  _resolve_spec_source_inputs
fi

_run_spec_aggregation

# ── Emit result ───────────────────────────────────────────────────────────────
if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg spec_file "$spec_target" \
    --arg spec_dir "$spec_dir" \
    --arg reference_dir "$spec_references_dir" \
    --arg reference_index_file "$spec_references_index_file" \
    --arg spec_report_dir "$spec_report_dir" \
    --arg summary "$spec_summary" \
    --argjson spec_sources "$spec_sources_json" \
    '{
      ok: true,
      project_root: $project_root,
      config_root: $config_root,
      spec_file: $spec_file,
      spec_dir: $spec_dir,
      spec_sources: $spec_sources,
      spec_source: ($spec_sources[0] // null),
      reference_dir: $reference_dir,
      reference_index_file: $reference_index_file,
      report_dir: $spec_report_dir,
      summary: $summary,
      status: "aggregated"
    }'
else
  print_banner 'g8ldfish spec'
  print_field 'Project root' "$PROJECT_ROOT" 12
  print_field 'Spec file' "$spec_target" 12
  print_field 'Spec folder' "$spec_dir" 12
  print_field 'References' "$spec_references_dir" 12
  print_field 'Report' "$spec_report_dir" 12
  print_field 'Sources' "$(printf '%s\n' "$spec_sources_json" | jq -r 'join(", ")')" 12
  [[ -z "$spec_summary" ]] || print_field 'Summary' "$spec_summary" 12
fi
