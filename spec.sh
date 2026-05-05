#!/usr/bin/env bash
# spec.sh — Import the future-state spec pointer for Goldfish
#
# Usage:
#   goldfish spec --from PATH [options] [project-path]
#
# Options:
#   --from <path>  Import an existing product/spec file
#   --form <path>  Alias for --from
#   --json|-j      Emit machine-readable output
#   --quiet|-q     Suppress human-readable output
#
# v1.0.0 note:
#   This command intentionally only imports an existing spec. Goldfish does not
#   yet generate or assess future-state specs.

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
project_arg=''
spec_source_input=''

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from|--form)
      [[ $# -ge 2 && "${2:-}" != --* ]] || _error "Missing value for $1"
      [[ -z "$spec_source_input" ]] || _error 'Only one spec source may be provided.'
      spec_source_input="$2"
      shift 2 ;;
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

[[ -n "$spec_source_input" ]] || _error 'goldfish spec requires --from PATH.'
[[ -f "$spec_source_input" ]] || _error "Missing spec source: $spec_source_input"

# ── Setup project state ───────────────────────────────────────────────────────
_setup "$project_arg"
_ensure_config
_acquire_project_command_lock spec
_load_config

spec_target="$(_shared_spec_file)"
temp_target_file="${spec_target}.tmp.$$"

cp "$spec_source_input" "$temp_target_file"
mv "$temp_target_file" "$spec_target"

# ── Emit result ───────────────────────────────────────────────────────────────
if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg spec_file "$spec_target" \
    --arg spec_source "$spec_source_input" \
    '{
      ok: true,
      project_root: $project_root,
      config_root: $config_root,
      spec_file: $spec_file,
      spec_source: $spec_source,
      status: "imported",
      v1_status: "import_only"
    }'
else
  print_banner 'Goldfish spec'
  print_field 'Project root' "$PROJECT_ROOT"
  print_field 'Spec file' "$spec_target"
  print_field 'Updated spec' "$spec_source_input"
  print_field 'v1.0.0 status' 'import only'
fi
