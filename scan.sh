#!/usr/bin/env bash
# scan.sh — Internal current-state context aggregation pipeline
#
# Internal options:
#   --g8ldfish-internal-source <path-or-hint>  Add context source material
# Options (Output):
#   --json|-j      Emit machine-readable output
#   --quiet|-q     Suppress human-readable output
#   --help|-h      Show scan usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
project_arg=''
context_source_inputs=()
internal_run_preflight='false'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --g8ldfish-internal-source)
      [[ $# -ge 2 && "${2:-}" != --* ]] || _error "Missing value for $1"
      context_source_inputs+=("$2")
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
    --context|--spec|--scan)
      _error "Unknown option for scan: $1" ;;
    --*)
      _error "Unknown option: $1" ;;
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
  _acquire_project_command_lock scan
else
  _assert_internal_run_context_handoff
fi
_load_config

project_context_target="$(_shared_project_context_file)"
project_context_bundle_dir="$(_shared_project_context_dir)"
project_context_analysis_target="$(_shared_project_context_analysis_file)"
project_context_metadata_target="$(_shared_project_context_metadata_file)"
project_context_references_dir="$(_shared_project_context_references_dir)"
project_context_references_index_file="$(_shared_project_context_references_index_file)"
spec_target="$(_shared_spec_file)"
project_context_source=''
project_context_sources_json='[]'
scan_reference_sources_json='[]'
scan_report_dir=''
scan_project_context_file=''
scan_metadata_file=''
scan_summary=''
scan_sufficiency_json='null'
scan_sufficiency_report_dir=''

_require_readable_source() {
  local path="$1" label="$2"
  [[ -f "$path" || -d "$path" ]] || _error "Missing $label: $path"
}

_resolve_context_source_inputs() {
  local source_hint resolved_path source_abs
  local -a resolved_inputs=()

  for source_hint in "${context_source_inputs[@]}"; do
    if source_abs="$(_source_hint_existing_path_absolute "$source_hint" 2>/dev/null)"; then
      resolved_inputs+=("$source_abs")
      continue
    fi
    if _source_hint_looks_like_path "$source_hint"; then
      _error "Missing context source: $source_hint"
    fi
    while IFS= read -r resolved_path || [[ -n "$resolved_path" ]]; do
      resolved_path="${resolved_path%$'\r'}"
      [[ -n "$resolved_path" ]] && resolved_inputs+=("$resolved_path")
    done < <(_source_hint_resolve_paths "scan" "$source_hint")
  done

  [[ "${#resolved_inputs[@]}" -gt 0 ]] || _error 'No context sources resolved from internal source values.'
  context_source_inputs=("${resolved_inputs[@]}")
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

_scan_context_section_body() {
  local file="$1"
  local heading="$2"
  [[ -f "$file" ]] || return 0
  awk -v heading="$heading" '
    $0 == heading { capture=1; next }
    capture && /^## / { exit }
    capture { print }
  ' "$file"
}

_scan_metadata_json_array_from_lines() {
  jq -Rcs 'split("\n") | map(gsub("^[[:space:]-]*"; "") | gsub("[[:space:]]+$"; "")) | map(select(length > 0 and (test("^[0-9]+$") | not)))'
}

_scan_findings_line_values() {
  local findings="$1"
  local label_regex="$2"

  printf '%s\n' "$findings" | awk -v label_regex="$label_regex" '
    BEGIN { IGNORECASE = 1 }
    /^#+/ { next }
    $0 ~ label_regex {
      line = $0
      sub(/^[[:space:]-]*/, "", line)
      sub(/^\*\*[^*]+\*\*:[[:space:]]*/, "", line)
      sub(/^[^:]+:[[:space:]]*/, "", line)
      print line
    }
  '
}

_scan_findings_backtick_values() {
  local findings="$1"

  printf '%s\n' "$findings" | awk '
    {
      line = $0
      while (match(line, /`[^`]+`/)) {
        value = substr(line, RSTART + 1, RLENGTH - 2)
        if (index(value, "/") || index(value, "\\") || index(value, ".") ||
            value ~ /package.json|README|Makefile|Dockerfile|Gemfile|Cargo.toml|pyproject.toml/) {
          print value
        }
        line = substr(line, RSTART + RLENGTH)
      }
    }
  '
}

_scan_findings_classification() {
  local findings="$1"
  local line lower
  line="$(_scan_findings_line_values "$findings" "classification" | head -n 1)"
  lower="$(printf '%s\n' "$line" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    *greenfield*) printf 'greenfield' ;;
    *existing*prototype*) printf 'existing prototype' ;;
    *mature*existing*system*) printf 'mature existing system' ;;
    *) printf 'existing prototype' ;;
  esac
}

_write_scan_metadata() {
  local context_file="$1"
  local output_file="$2"
  local scan_findings classification evidence_json key_files_json missing_json constraints_json verification_json

  scan_findings="$(_scan_context_section_body "$context_file" "## Scan Findings")"
  if [[ -z "${scan_findings//[[:space:]]/}" ]]; then
    scan_findings="$(cat "$context_file")"
  fi

  classification="$(_scan_findings_classification "$scan_findings")"
  evidence_json="$(_scan_findings_line_values "$scan_findings" "evidence|planning implication|files scanned|maturity signal" | _scan_metadata_json_array_from_lines)"
  key_files_json="$(_scan_findings_backtick_values "$scan_findings" | _scan_metadata_json_array_from_lines)"
  missing_json="$(_scan_findings_line_values "$scan_findings" "missing|absent|not configured|gap|foundation" | _scan_metadata_json_array_from_lines)"
  constraints_json="$(_scan_findings_line_values "$scan_findings" "constraint|risk|non-goal" | _scan_metadata_json_array_from_lines)"
  verification_json="$(_scan_findings_line_values "$scan_findings" "verification|test command|check command|lint|test" | _scan_metadata_json_array_from_lines)"

  jq -n \
    --arg classification "$classification" \
    --argjson evidence "$evidence_json" \
    --argjson key_files "$key_files_json" \
    --argjson missing_foundations "$missing_json" \
    --argjson constraints "$constraints_json" \
    --argjson verification_commands "$verification_json" \
    '{
      classification: $classification,
      evidence: $evidence,
      key_files: $key_files,
      missing_foundations: $missing_foundations,
      constraints: $constraints,
      verification_commands: $verification_commands
    }' > "$output_file"
}

_scan_output_metadata_is_valid() {
  local output_json="$1"

  printf '%s\n' "$output_json" | jq -e '
    (.metadata // null) as $metadata
    | ($metadata | type) == "object"
    and (
      $metadata.classification == "greenfield"
      or $metadata.classification == "existing prototype"
      or $metadata.classification == "mature existing system"
    )
    and (($metadata.evidence // []) | type == "array")
    and (($metadata.key_files // []) | type == "array")
    and (($metadata.missing_foundations // []) | type == "array")
    and (($metadata.constraints // []) | type == "array")
    and (($metadata.verification_commands // []) | type == "array")
    and all(($metadata.evidence // [])[]; type == "string")
    and all(($metadata.key_files // [])[]; type == "string")
    and all(($metadata.missing_foundations // [])[]; type == "string")
    and all(($metadata.constraints // [])[]; type == "string")
    and all(($metadata.verification_commands // [])[]; type == "string")
  ' > /dev/null 2>&1
}

_scan_write_output_metadata() {
  local output_json="$1" output_file="$2"

  printf '%s\n' "$output_json" | jq '{
    classification: .metadata.classification,
    evidence: (.metadata.evidence // []),
    key_files: (.metadata.key_files // []),
    missing_foundations: (.metadata.missing_foundations // []),
    constraints: (.metadata.constraints // []),
    verification_commands: (.metadata.verification_commands // [])
  }' > "$output_file"
}

# ── Generate project context ──────────────────────────────────────────────────
_scan_next_report_dir() {
  local root next_id
  root="$ORCHESTRATOR_ROOT/scan_reports"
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

_scan_output_json() {
  local output_file="$1"
  if [[ ! -s "$output_file" ]]; then
    jq -nc '{ok:false,error:"Scan did not write output JSON."}'
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string"))
      or
      (.ok == true
       and ((.project_context // "") | type == "string")
       and ((.project_context // "") | length > 0)
       and ((.summary // "") | type == "string")
       and (((.references // []) | type) == "array"))
    )
  ' "$output_file" > /dev/null 2>&1; then
    jq -nc '{ok:false,error:"Scan wrote invalid output JSON."}'
    return 0
  fi
  jq -c '.' "$output_file"
}

_scan_preserve_uninstalled_output() {
  local output_file="$1" report_dir="$2" preserved=0

  [[ -s "$output_file" ]] || return 1
  cp "$output_file" "$report_dir/uninstalled-output.json" 2>/dev/null && preserved=1
  if jq -e 'type == "object" and ((.project_context // "") | type == "string") and ((.project_context // "") | length > 0)' "$output_file" >/dev/null 2>&1; then
    jq -r '.project_context' "$output_file" > "$report_dir/uninstalled-project_context.md" 2>/dev/null && preserved=1
  fi
  [[ "$preserved" -eq 1 ]]
}

_scan_failure_message() {
  local prefix="$1" output_json="$2" report_dir="$3" output_file="$4" error

  error="$(printf '%s\n' "$output_json" | jq -r '.error')"
  if _scan_preserve_uninstalled_output "$output_file" "$report_dir"; then
    printf '%s: %s Draft/output preserved in %s' "$prefix" "$error" "$report_dir"
  else
    printf '%s: %s' "$prefix" "$error"
  fi
}

_write_scanned_context() {
  local output_json="$1" report_dir="$2" temp_context_file temp_target_file report_bundle_dir temp_analysis_file temp_metadata_file
  report_bundle_dir="$report_dir/project-context"
  mkdir -p "$report_bundle_dir" "$project_context_bundle_dir"
  temp_context_file="$report_dir/project_context.tmp"
  temp_target_file="${project_context_target}.tmp.$$"
  temp_analysis_file="${project_context_analysis_target}.tmp.$$"
  temp_metadata_file="${project_context_metadata_target}.tmp.$$"
  scan_project_context_file="$report_bundle_dir/analysis.md"
  scan_metadata_file="$report_bundle_dir/metadata.json"
  printf '%s\n' "$output_json" | jq -r '.project_context' > "$temp_context_file"
  mv "$temp_context_file" "$scan_project_context_file"
  if _scan_output_metadata_is_valid "$output_json"; then
    _scan_write_output_metadata "$output_json" "$scan_metadata_file"
  else
    _write_scan_metadata "$scan_project_context_file" "$scan_metadata_file"
  fi

  cp "$scan_project_context_file" "$temp_target_file"
  mv "$temp_target_file" "$project_context_target"
  cp "$scan_project_context_file" "$temp_analysis_file"
  mv "$temp_analysis_file" "$project_context_analysis_target"
  cp "$scan_metadata_file" "$temp_metadata_file"
  mv "$temp_metadata_file" "$project_context_metadata_target"
  cp "$scan_project_context_file" "$report_dir/project_context.md"
  cp "$scan_metadata_file" "$report_dir/metadata.json"
  _merge_reference_index_from_output "$output_json" "$project_context_references_index_file" "$project_context_references_dir" "$scan_reference_sources_json"

  scan_summary="$(printf '%s\n' "$output_json" | jq -r '.summary')"
  project_context_source="$scan_project_context_file"
}

_run_project_scan() {
  local report_dir request_file output_file prompt_file log_file output_json failure_message
  report_dir="$(_scan_next_report_dir)"
  mkdir -p "$report_dir"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/agent.log"
  scan_project_context_file="$report_dir/project-context/analysis.md"
  scan_metadata_file="$report_dir/project-context/metadata.json"
  scan_report_dir="$report_dir"
  scan_reference_sources_json="$(jq -nc --arg project_root "$PROJECT_ROOT" '[$project_root]')"

  jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg current_project_context_file "$project_context_target" \
    --arg project_context_dir "$project_context_bundle_dir" \
    --arg current_analysis_file "$project_context_analysis_target" \
    --arg current_metadata_file "$project_context_metadata_target" \
    --arg reference_dir "$project_context_references_dir" \
    --arg reference_index_file "$project_context_references_index_file" \
    '{
      task: "project_scan",
      project_root: $project_root,
      config_root: $config_root,
      current_project_context_file: $current_project_context_file,
      project_context_dir: $project_context_dir,
      current_analysis_file: $current_analysis_file,
      current_metadata_file: $current_metadata_file,
      reference_dir: $reference_dir,
      reference_index_file: $reference_index_file,
      output_contract: {
        ok: "boolean",
        project_context: "markdown string when ok is true",
        metadata: "object with classification and supporting arrays when ok is true",
        summary: "string when ok is true",
        references: "optional array of source material to preserve by path/url",
        error: "string when ok is false"
      }
    }' > "$request_file"

  if ! _agent_task_run 'scan' 'prompts/tasks/SCAN.md' "$request_file" "$output_file" "$prompt_file" "$log_file" "$PROJECT_ROOT" "${SYNTHESIS_TIMEOUT:-300}"; then
    output_json="$(_scan_output_json "$output_file")"
    _scan_preserve_uninstalled_output "$output_file" "$report_dir" >/dev/null 2>&1 || true
    printf '%s\n' "$output_json" > "$output_file"
    _error "Project scan coding-agent task failed. See $log_file"
  fi

  output_json="$(_scan_output_json "$output_file")"
  if [[ "$(printf '%s\n' "$output_json" | jq -r '.ok')" != 'true' ]]; then
    failure_message="$(_scan_failure_message 'Project scan failed' "$output_json" "$report_dir" "$output_file")"
    printf '%s\n' "$output_json" > "$output_file"
    _error "$failure_message"
  fi
  printf '%s\n' "$output_json" > "$output_file"

  scan_report_dir="$report_dir"
  _write_scanned_context "$output_json" "$report_dir"
}

_scan_from_sources() {
  local source_path
  _resolve_context_source_inputs
  [[ "${#context_source_inputs[@]}" -gt 0 ]] || _error 'No matching context source was resolved.'
  for source_path in "${context_source_inputs[@]}"; do
    _require_readable_source "$source_path" 'context source'
  done
  _run_source_scan
}

_run_source_scan() {
  local report_dir request_file output_file prompt_file log_file output_json source_path source_abs source_analysis_file source_metadata_file source source_lines reference_source_lines first_source_abs failure_message
  report_dir="$(_scan_next_report_dir)"
  mkdir -p "$report_dir"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/agent.log"
  scan_report_dir="$report_dir"
  source_lines=''
  reference_source_lines=''
  for source in "${context_source_inputs[@]}"; do
    source_abs="$(_absolute_source_path "$source")"
    source_lines+="${source_abs}"$'\n'
    reference_source_lines+="${source_abs}"$'\n'
    reference_source_lines+="${source}"$'\n'
    [[ -n "${first_source_abs:-}" ]] || first_source_abs="$source_abs"
  done
  project_context_sources_json="$(printf '%s' "$source_lines" | _json_array_from_lines)"
  scan_reference_sources_json="$(printf '%s' "$reference_source_lines" | _json_array_from_lines)"
  source_path="$first_source_abs"
  if [[ -d "$source_path" ]]; then
    source_abs="$(cd "$source_path" && pwd -P)"
    if [[ -f "$source_abs/analysis.md" ]]; then
      source_analysis_file="$source_abs/analysis.md"
    fi
    if [[ -f "$source_abs/metadata.json" ]]; then
      source_metadata_file="$source_abs/metadata.json"
    fi
  else
    source_abs="$(cd "$(dirname "$source_path")" && pwd -P)/$(basename "$source_path")"
  fi
  source_analysis_file="${source_analysis_file:-}"
  source_metadata_file="${source_metadata_file:-}"

  jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg source_path "$source_abs" \
    --arg source_analysis_file "$source_analysis_file" \
    --arg source_metadata_file "$source_metadata_file" \
    --arg current_project_context_file "$project_context_target" \
    --arg current_analysis_file "$project_context_analysis_target" \
    --arg current_metadata_file "$project_context_metadata_target" \
    --arg reference_dir "$project_context_references_dir" \
    --arg reference_index_file "$project_context_references_index_file" \
    --argjson source_paths "$project_context_sources_json" \
    '{
      task: "scan_source",
      project_root: $project_root,
      config_root: $config_root,
      source_path: $source_path,
      source_paths: $source_paths,
      source_analysis_file: $source_analysis_file,
      source_metadata_file: $source_metadata_file,
      existing_project_context_file: $current_project_context_file,
      existing_analysis_file: $current_analysis_file,
      existing_metadata_file: $current_metadata_file,
      reference_dir: $reference_dir,
      reference_index_file: $reference_index_file,
      output_contract: {
        ok: "boolean",
        project_context: "markdown string when ok is true",
        metadata: "object with classification and supporting arrays when ok is true",
        summary: "string when ok is true",
        references: "optional array of source material to preserve by path/url",
        error: "string when ok is false"
      }
    }' > "$request_file"

  if ! _agent_task_run 'scan' 'prompts/tasks/SCAN.md' "$request_file" "$output_file" "$prompt_file" "$log_file" "$PROJECT_ROOT" "${SYNTHESIS_TIMEOUT:-300}"; then
    output_json="$(_scan_output_json "$output_file")"
    _scan_preserve_uninstalled_output "$output_file" "$report_dir" >/dev/null 2>&1 || true
    printf '%s\n' "$output_json" > "$output_file"
    _error "Scan source distillation coding-agent task failed. See $log_file"
  fi

  output_json="$(_scan_output_json "$output_file")"
  if [[ "$(printf '%s\n' "$output_json" | jq -r '.ok')" != 'true' ]]; then
    failure_message="$(_scan_failure_message 'Scan source distillation failed' "$output_json" "$report_dir" "$output_file")"
    printf '%s\n' "$output_json" > "$output_file"
    _error "$failure_message"
  fi
  printf '%s\n' "$output_json" > "$output_file"

  _write_scanned_context "$output_json" "$report_dir"
  project_context_source="$source_abs"
}

if [[ "${#context_source_inputs[@]}" -gt 0 ]]; then
  _scan_from_sources
else
  _run_project_scan
fi

# ── Review scan sufficiency ────────────────────────────────────────────────
_scan_sufficiency_default_json() {
  local summary="$1"
  jq -nc --arg summary "$summary" '{
    ok:false,
    status:"failed",
    error:$summary,
    summary:$summary,
    questions:[],
    missing_context:[]
  }'
}

_scan_sufficiency_next_report_dir() {
  local root next_id
  root="$ORCHESTRATOR_ROOT/scan_reviews"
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

_run_scan_sufficiency_review() {
  local report_dir request_file output_file prompt_file log_file tickets_file tickets_json output_json
  report_dir="$(_scan_sufficiency_next_report_dir)"
  mkdir -p "$report_dir"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/agent.log"
  tickets_file="$report_dir/tickets.json"
  scan_sufficiency_report_dir="$report_dir"

  if ! tickets_json="$(_adapter_operation_load_all_tickets 2> "$report_dir/adapter.log")"; then
    scan_sufficiency_json="$(_scan_sufficiency_default_json "Scan sufficiency review skipped because ticket loading failed. See $report_dir/adapter.log")"
    printf '%s\n' "$scan_sufficiency_json" > "$output_file"
    return 0
  fi
  printf '%s\n' "$tickets_json" > "$tickets_file"

  jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg project_context_file "$project_context_analysis_target" \
    --arg project_context_dir "$project_context_bundle_dir" \
    --arg project_context_analysis_file "$project_context_analysis_target" \
    --arg project_context_metadata_file "$project_context_metadata_target" \
    --arg project_context_reference_dir "$project_context_references_dir" \
    --arg project_context_reference_index_file "$project_context_references_index_file" \
    --arg spec_file "$spec_target" \
    --slurpfile tickets "$tickets_file" \
    '{
      task: "scan_sufficiency",
      project_root: $project_root,
      config_root: $config_root,
      project_context_file: $project_context_analysis_file,
      project_context_dir: $project_context_dir,
      project_context_analysis_file: $project_context_analysis_file,
      project_context_metadata_file: $project_context_metadata_file,
      project_context_reference_dir: $project_context_reference_dir,
      project_context_reference_index_file: $project_context_reference_index_file,
      legacy_project_context_file: $project_context_file,
      spec_file: $spec_file,
      tickets: $tickets[0],
      output_contract: {
        ok: "boolean",
        status: "sufficient|needs_input|failed",
        summary: "string",
        questions: "array of strings",
        missing_context: "array of strings"
      }
    }' > "$request_file"

  if [[ -z "${SELECTED_CODING_AGENT:-}" ]]; then
    scan_sufficiency_json="$(_scan_sufficiency_default_json "Scan sufficiency review skipped because CODING_AGENT_DEFAULT is not configured.")"
    printf '%s\n' "$scan_sufficiency_json" > "$output_file"
    return 0
  fi

  if ! _agent_task_run 'scan_sufficiency' "$(_agent_task_scan_sufficiency_prompt_asset)" "$request_file" "$output_file" "$prompt_file" "$log_file" "$PROJECT_ROOT" "${SYNTHESIS_TIMEOUT:-300}"; then
    scan_sufficiency_json="$(_scan_sufficiency_default_json "Scan sufficiency review skipped because the coding-agent task failed. See $log_file")"
    printf '%s\n' "$scan_sufficiency_json" > "$output_file"
    return 0
  fi

  output_json="$(_agent_task_validate_scan_sufficiency_review "$output_file")"
  printf '%s\n' "$output_json" > "$output_file"
  scan_sufficiency_json="$output_json"
}

if [[ -n "$project_context_source" ]]; then
  _run_scan_sufficiency_review
fi

# ── Emit result ───────────────────────────────────────────────────────────────
if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg project_context_file "$project_context_analysis_target" \
    --arg legacy_project_context_file "$project_context_target" \
    --arg project_context_dir "$project_context_bundle_dir" \
    --arg project_context_analysis_file "$project_context_analysis_target" \
    --arg project_context_metadata_file "$project_context_metadata_target" \
    --arg project_context_reference_dir "$project_context_references_dir" \
    --arg project_context_reference_index_file "$project_context_references_index_file" \
    --arg spec_file "$spec_target" \
    --arg project_context_source "$project_context_source" \
    --arg scan_report_dir "$scan_report_dir" \
    --arg scan_project_context_file "$scan_project_context_file" \
    --arg scan_metadata_file "$scan_metadata_file" \
    --arg scan_summary "$scan_summary" \
    --arg scan_sufficiency_report_dir "$scan_sufficiency_report_dir" \
    --argjson project_context_sources "$project_context_sources_json" \
    --argjson scan_sufficiency "$scan_sufficiency_json" \
    '{
      ok: true,
      project_root: $project_root,
      config_root: $config_root,
      project_context_file: $project_context_file,
      project_context_dir: $project_context_dir,
      project_context_analysis_file: $project_context_analysis_file,
      project_context_metadata_file: $project_context_metadata_file,
      project_context_reference_dir: $project_context_reference_dir,
      project_context_reference_index_file: $project_context_reference_index_file,
      legacy_project_context_file: $legacy_project_context_file,
      spec_file: $spec_file,
      project_context_source: (if $project_context_source == "" then null else $project_context_source end),
      project_context_sources: $project_context_sources,
      scan: (if $scan_report_dir == "" then null else {
        report_dir: $scan_report_dir,
        project_context_file: $scan_project_context_file,
        analysis_file: $scan_project_context_file,
        metadata_file: $scan_metadata_file,
        summary: $scan_summary
      } end),
      scan_sufficiency: (if $scan_sufficiency_report_dir == "" then null else
        ($scan_sufficiency + {report_dir: $scan_sufficiency_report_dir})
      end)
    }'
else
  print_banner 'g8ldfish scan'
  print_field 'Project root' "$PROJECT_ROOT" 22
  print_field 'Project context' "$project_context_analysis_target" 22
  print_field 'Legacy context copy' "$project_context_target" 22
  print_field 'Project context bundle' "$project_context_bundle_dir" 22
  if [[ -n "$project_context_source" ]]; then
    print_field 'Updated context' "$project_context_source" 22
  fi
  if [[ -n "$scan_report_dir" ]]; then
    print_field 'Scan report' "$scan_report_dir" 22
    print_field 'Generated context' "$project_context_analysis_target" 22
    if [[ -n "$scan_summary" ]]; then
      print_field 'Scan summary' "$scan_summary" 22
    fi
  fi
  if [[ -n "$scan_sufficiency_report_dir" ]]; then
    print_field 'Scan review' "$scan_sufficiency_report_dir" 22
    print_field 'Review status' "$(printf '%s\n' "$scan_sufficiency_json" | jq -r '.status // "failed"')" 22
    print_field 'Review summary' "$(printf '%s\n' "$scan_sufficiency_json" | jq -r '.summary // .error // "Scan review unavailable."')" 22
    if [[ "$(printf '%s\n' "$scan_sufficiency_json" | jq -r '.status // "failed"')" == 'needs_input' ]]; then
      _out ''
      _out '  Scan questions:'
      printf '%s\n' "$scan_sufficiency_json" | jq -r '.questions[]?' | while IFS= read -r question; do
        _out "  - $question"
      done
    fi
  fi
  if [[ -z "$project_context_source" && -z "$scan_report_dir" ]]; then
    printf '\n'
    _out '  No project context was updated. Supply current-state input through g8ldfish run --scan SOURCE.'
  fi
fi
