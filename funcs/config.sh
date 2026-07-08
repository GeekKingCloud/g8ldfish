#!/usr/bin/env bash
# config.sh — config, runtime path, and project bootstrap helpers for g8ldfish

# ── g8ldfish Runtime Paths ────────────────────────────────────────────────────────
_g8ldfish_root() {
  printf '%s/.g8ldfish' "$PROJECT_ROOT"
}

_config_root() {
  printf '%s' "$(_g8ldfish_root)"
}

_internal_root() {
  printf '%s/internal' "$(_g8ldfish_root)"
}

_legacy_orchestrator_root() {
  printf '%s/orchestrator' "$(_g8ldfish_root)"
}

_orchestrator_root() {
  printf '%s/orchestrator' "$(_internal_root)"
}

_legacy_worker_root() {
  printf '%s/worker' "$(_g8ldfish_root)"
}

_worker_root() {
  printf '%s/worker' "$(_internal_root)"
}

_orchestrator_runs_root() {
  printf '%s/runs' "$ORCHESTRATOR_ROOT"
}

_orchestrator_worktrees_root() {
  printf '%s/worktrees' "$ORCHESTRATOR_ROOT"
}

_config_file() {
  printf '%s/config.env' "$(_g8ldfish_root)"
}

# ── Ticket-Manager Adapter Selection ──────────────────────────────────────────
# ADAPTER maps directly to a packaged adapter folder name. Project overrides
# live under .g8ldfish/internal, with legacy paths read only for migration support.
_adapter_root() {
  printf '%s\n' "${ORCHESTRATOR_ADAPTER_ROOT:-$ORCHESTRATOR_DIR/adapters/ticket_managers}"
}

_adapter_dir() {
  local adapter="${1:-${ADAPTER:-}}"
  printf '%s/%s\n' "$(_adapter_root)" "$adapter"
}

_adapter_guide_path() {
  local adapter="${1:-${ADAPTER:-}}"
  printf '%s/AGENTS.md\n' "$(_adapter_dir "$adapter")"
}

_adapter_config_template_path() {
  local adapter="${1:-${ADAPTER:-}}"
  printf '%s/config.env\n' "$(_adapter_dir "$adapter")"
}

_adapter_project_config_path() {
  local adapter="${1:-${ADAPTER:-}}"
  printf '%s/internal/adapters/ticket_managers/%s.env\n' "$CONFIG_ROOT" "$adapter"
}

_legacy_adapter_project_config_path() {
  local adapter="${1:-${ADAPTER:-}}"
  printf '%s/adapters/ticket_managers/%s.env\n' "$CONFIG_ROOT" "$adapter"
}

_selected_adapter_name() {
  printf '%s\n' "${SELECTED_ADAPTER:-${ADAPTER:-}}"
}

_validate_adapter() {
  local adapter="${1:-}" label="${2:-ADAPTER}"

  [[ -n "$adapter" ]] || return 0

  if [[ ! "$adapter" =~ ^[A-Za-z0-9._-]+$ ]]; then
    _error "$label must be a ticket-manager adapter name, not a command string or path."
  fi
}

_require_selected_adapter_name() {
  local selected
  selected="$(_selected_adapter_name)"
  [[ -n "$selected" ]] || _error "No adapter configured. Set ADAPTER in .g8ldfish/config.env."
  printf '%s\n' "$selected"
}

_load_selected_adapter() {
  local selected="${1:-${ADAPTER:-}}"
  local runtime_config="" legacy_config=""

  ADAPTER="$selected"
  SELECTED_ADAPTER="$selected"
  _validate_adapter "$SELECTED_ADAPTER" 'ADAPTER'

  if [[ -z "$SELECTED_ADAPTER" ]]; then
    SELECTED_ADAPTER_DIR=""
    SELECTED_ADAPTER_GUIDE_FILE=""
    SELECTED_ADAPTER_CONFIG_TEMPLATE=""
    SELECTED_ADAPTER_RUNTIME_CONFIG_FILE=""
    export ADAPTER SELECTED_ADAPTER SELECTED_ADAPTER_DIR
    export SELECTED_ADAPTER_GUIDE_FILE SELECTED_ADAPTER_CONFIG_TEMPLATE
    export SELECTED_ADAPTER_RUNTIME_CONFIG_FILE
    return 0
  fi

  SELECTED_ADAPTER_DIR="$(_adapter_dir "$SELECTED_ADAPTER")"
  SELECTED_ADAPTER_GUIDE_FILE="$(_adapter_guide_path "$SELECTED_ADAPTER")"
  SELECTED_ADAPTER_CONFIG_TEMPLATE="$(_adapter_config_template_path "$SELECTED_ADAPTER")"
  runtime_config="$(_adapter_project_config_path "$SELECTED_ADAPTER")"
  legacy_config="$(_legacy_adapter_project_config_path "$SELECTED_ADAPTER")"
  SELECTED_ADAPTER_RUNTIME_CONFIG_FILE="$runtime_config"
  [[ -f "$runtime_config" || ! -f "$legacy_config" ]] || SELECTED_ADAPTER_RUNTIME_CONFIG_FILE="$legacy_config"

  [[ -d "$SELECTED_ADAPTER_DIR" ]] || _error "Unsupported adapter '$SELECTED_ADAPTER'. Missing $SELECTED_ADAPTER_DIR"
  [[ -f "$SELECTED_ADAPTER_GUIDE_FILE" ]] || _error "Adapter '$SELECTED_ADAPTER' is missing $SELECTED_ADAPTER_GUIDE_FILE"

  if [[ -f "$SELECTED_ADAPTER_RUNTIME_CONFIG_FILE" ]]; then
    _reject_deprecated_adapter_override_keys "$SELECTED_ADAPTER_RUNTIME_CONFIG_FILE"
    _load_adapter_runtime_config_file "$SELECTED_ADAPTER_RUNTIME_CONFIG_FILE" "$SELECTED_ADAPTER_CONFIG_TEMPLATE"
  fi

  export ADAPTER SELECTED_ADAPTER SELECTED_ADAPTER_DIR
  export SELECTED_ADAPTER_GUIDE_FILE SELECTED_ADAPTER_CONFIG_TEMPLATE
  export SELECTED_ADAPTER_RUNTIME_CONFIG_FILE
}

# ── Coding-Agent Adapter Selection ────────────────────────────────────────────
_coding_agent_adapter_root() {
  printf '%s\n' "${ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT:-$ORCHESTRATOR_DIR/adapters/coding_agents}"
}

_coding_agent_adapter_dir() {
  local adapter="${1:-${SELECTED_CODING_AGENT:-${CODING_AGENT_DEFAULT:-}}}"
  printf '%s/%s\n' "$(_coding_agent_adapter_root)" "$adapter"
}

_coding_agent_adapter_runner_path() {
  local adapter="${1:-${SELECTED_CODING_AGENT:-${CODING_AGENT_DEFAULT:-}}}"
  printf '%s/adapter.sh\n' "$(_coding_agent_adapter_dir "$adapter")"
}

_coding_agent_adapter_config_template_path() {
  local adapter="${1:-${SELECTED_CODING_AGENT:-${CODING_AGENT_DEFAULT:-}}}"
  printf '%s/config.env\n' "$(_coding_agent_adapter_dir "$adapter")"
}

_coding_agent_adapter_project_config_path() {
  local adapter="${1:-${SELECTED_CODING_AGENT:-${CODING_AGENT_DEFAULT:-}}}"
  printf '%s/internal/adapters/coding_agents/%s.env\n' "$CONFIG_ROOT" "$adapter"
}

_legacy_coding_agent_adapter_project_config_path() {
  local adapter="${1:-${SELECTED_CODING_AGENT:-${CODING_AGENT_DEFAULT:-}}}"
  printf '%s/adapters/coding_agents/%s.env\n' "$CONFIG_ROOT" "$adapter"
}

_load_selected_coding_agent() {
  local selected=""
  local runtime_config="" legacy_config=""

  if [[ "$#" -gt 0 ]]; then
    selected="$1"
  else
    selected="${CODING_AGENT_DEFAULT:-}"
  fi

  SELECTED_CODING_AGENT="$selected"

  if [[ -z "$SELECTED_CODING_AGENT" ]]; then
    SELECTED_CODING_AGENT_DIR=""
    SELECTED_CODING_AGENT_CONFIG_TEMPLATE=""
    SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE=""
    SELECTED_CODING_AGENT_RUNNER_FILE=""
    export SELECTED_CODING_AGENT SELECTED_CODING_AGENT_DIR
    export SELECTED_CODING_AGENT_CONFIG_TEMPLATE SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE
    export SELECTED_CODING_AGENT_RUNNER_FILE
    return 0
  fi

  SELECTED_CODING_AGENT_DIR="$(_coding_agent_adapter_dir "$SELECTED_CODING_AGENT")"
  SELECTED_CODING_AGENT_CONFIG_TEMPLATE="$(_coding_agent_adapter_config_template_path "$SELECTED_CODING_AGENT")"
  runtime_config="$(_coding_agent_adapter_project_config_path "$SELECTED_CODING_AGENT")"
  legacy_config="$(_legacy_coding_agent_adapter_project_config_path "$SELECTED_CODING_AGENT")"
  SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE="$runtime_config"
  [[ -f "$runtime_config" || ! -f "$legacy_config" ]] || SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE="$legacy_config"
  SELECTED_CODING_AGENT_RUNNER_FILE="$(_coding_agent_adapter_runner_path "$SELECTED_CODING_AGENT")"

  [[ -d "$SELECTED_CODING_AGENT_DIR" ]] || _error "Unsupported coding agent '$SELECTED_CODING_AGENT'. Missing $SELECTED_CODING_AGENT_DIR"
  [[ -x "$SELECTED_CODING_AGENT_RUNNER_FILE" ]] || _error "Coding agent '$SELECTED_CODING_AGENT' is missing executable $SELECTED_CODING_AGENT_RUNNER_FILE"

  if [[ -f "$SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE" ]]; then
    _reject_deprecated_adapter_override_keys "$SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE"
    _load_adapter_runtime_config_file "$SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE" "$SELECTED_CODING_AGENT_CONFIG_TEMPLATE"
  fi

  export SELECTED_CODING_AGENT SELECTED_CODING_AGENT_DIR
  export SELECTED_CODING_AGENT_CONFIG_TEMPLATE SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE
  export SELECTED_CODING_AGENT_RUNNER_FILE
}

_coding_agent_discipline_key_fragment() {
  local value="$1"

  value="$(printf '%s' "$value" | tr '[:lower:]' '[:upper:]' | sed -E 's/[^A-Z0-9]+/_/g; s/^_+//; s/_+$//; s/_+/_/g')"
  printf '%s\n' "$value"
}

_coding_agent_routing_keys() {
  compgen -v CODING_AGENT_FOR_ 2>/dev/null || true
  compgen -v CODING_AGENT_MODEL_FOR_ 2>/dev/null || true
}

_clear_coding_agent_routing_env() {
  local key
  while IFS= read -r key || [[ -n "$key" ]]; do
    [[ -n "$key" ]] || continue
    unset "$key"
  done < <(_coding_agent_routing_keys)
}

_coding_agent_selection_for_ticket_json() {
  local ticket_file="$1"
  local discipline="" key="" agent_var="" model_var="" agent_value="" model_value=""
  local agent_match_key="" model_match_key="" effective_agent=""
  local selected_agent="" selected_model=""
  local model_effective_agent=""
  local agent_source="default" model_source="default" matched_json='[]'

  [[ -f "$ticket_file" ]] || _error "Missing ticket file for coding-agent routing: $ticket_file"
  [[ -n "${CODING_AGENT_DEFAULT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'

  while IFS= read -r discipline || [[ -n "$discipline" ]]; do
    discipline="${discipline//$'\r'/}"
    [[ -n "$discipline" ]] || continue
    key="$(_coding_agent_discipline_key_fragment "$discipline")"
    [[ -n "$key" ]] || continue

    agent_var="CODING_AGENT_FOR_${key}"
    model_var="CODING_AGENT_MODEL_FOR_${key}"
    agent_value="${!agent_var:-}"
    model_value="${!model_var:-}"
    effective_agent="${agent_value:-${CODING_AGENT_DEFAULT:-}}"

    if [[ -n "$agent_value" ]]; then
      if [[ -n "$selected_agent" && "$selected_agent" != "$agent_value" ]]; then
        _error "Ticket has conflicting coding-agent discipline routes: $selected_agent and $agent_value."
      fi
      selected_agent="$agent_value"
      agent_source="$agent_var"
      agent_match_key="$agent_var"
    else
      agent_match_key=""
    fi

    if [[ -n "$model_value" ]]; then
      if [[ -n "$selected_model" && "$model_source" != "default" && "$selected_model" != "$model_value" ]]; then
        _error "Ticket has conflicting coding-agent model discipline routes: $selected_model and $model_value."
      fi
      selected_model="$model_value"
      model_source="$model_var"
      model_match_key="$model_var"
      if [[ -z "$model_effective_agent" ]]; then
        model_effective_agent="$effective_agent"
      elif [[ "$model_effective_agent" != "$effective_agent" ]]; then
        _error "Ticket has conflicting coding-agent model discipline routes across adapters: $model_effective_agent and $effective_agent."
      fi
    else
      model_match_key=""
    fi

    if [[ -n "$agent_match_key" || -n "$model_match_key" ]]; then
      matched_json="$(jq -nc \
        --argjson existing "$matched_json" \
        --arg discipline "$discipline" \
        --arg key "$key" \
        --arg agent_config_key "$agent_match_key" \
        --arg model_config_key "$model_match_key" \
        '$existing + [{
          discipline:$discipline,
          key:$key,
          agent_config_key:(if $agent_config_key == "" then null else $agent_config_key end),
          model_config_key:(if $model_config_key == "" then null else $model_config_key end)
        }]')"
    fi
  done < <(jq -r '(.disciplines // [])[]? | tostring' "$ticket_file")

  if [[ -z "$selected_agent" ]]; then
    selected_agent="${CODING_AGENT_DEFAULT:-}"
    selected_model="${selected_model:-${CODING_AGENT_MODEL_DEFAULT:-}}"
  elif [[ "$model_source" == "default" ]]; then
    selected_model=""
  fi
  [[ -n "$selected_agent" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'

  if [[ -n "$model_effective_agent" && "$model_effective_agent" != "$selected_agent" ]]; then
    _error "Ticket has conflicting coding-agent adapter/model discipline routes: $agent_source and $model_source."
  fi

  _validate_coding_agent "$selected_agent" 'CODING_AGENT_DEFAULT'
  _validate_coding_agent_model "$selected_model" "$model_source"
  [[ -d "$(_coding_agent_adapter_dir "$selected_agent")" ]] || _error "Unsupported coding agent '$selected_agent'. Missing $(_coding_agent_adapter_dir "$selected_agent")"
  [[ -x "$(_coding_agent_adapter_runner_path "$selected_agent")" ]] || _error "Coding agent '$selected_agent' is missing executable $(_coding_agent_adapter_runner_path "$selected_agent")"

  jq -nc \
    --arg adapter "$selected_agent" \
    --arg model "$selected_model" \
    --arg agent_source "$agent_source" \
    --arg model_source "$model_source" \
    --argjson matched_disciplines "$matched_json" \
    '{
      adapter:$adapter,
      model:$model,
      agent_source:$agent_source,
      model_source:$model_source,
      matched_disciplines:$matched_disciplines
    }'
}

_load_coding_agent_for_ticket() {
  local ticket_file="$1" selection_json adapter model

  selection_json="$(_coding_agent_selection_for_ticket_json "$ticket_file")"
  adapter="$(printf '%s\n' "$selection_json" | jq -r '.adapter')"
  model="$(printf '%s\n' "$selection_json" | jq -r '.model // empty')"

  _load_selected_coding_agent "$adapter"
  ORCHESTRATOR_CODING_AGENT="$adapter"
  ORCHESTRATOR_CODING_AGENT_MODEL="$model"
  ORCHESTRATOR_CODING_AGENT_SELECTION_JSON="$selection_json"
  export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
  export ORCHESTRATOR_CODING_AGENT_SELECTION_JSON
}

_load_default_coding_agent() {
  _validate_coding_agent "$CODING_AGENT_DEFAULT" 'CODING_AGENT_DEFAULT'
  _validate_coding_agent_model "$CODING_AGENT_MODEL_DEFAULT" 'CODING_AGENT_MODEL_DEFAULT'
  _load_selected_coding_agent "$CODING_AGENT_DEFAULT"
  ORCHESTRATOR_CODING_AGENT="${CODING_AGENT_DEFAULT:-}"
  ORCHESTRATOR_CODING_AGENT_MODEL="${CODING_AGENT_MODEL_DEFAULT:-}"
  ORCHESTRATOR_CODING_AGENT_SELECTION_JSON="$(jq -nc \
    --arg adapter "$ORCHESTRATOR_CODING_AGENT" \
    --arg model "$ORCHESTRATOR_CODING_AGENT_MODEL" \
    '{adapter:$adapter,model:$model,agent_source:"default",model_source:"default",matched_disciplines:[]}' \
  )"
  export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
  export ORCHESTRATOR_CODING_AGENT_SELECTION_JSON
}

_load_orchestrator_coding_agent() {
  local adapter model agent_source model_source

  if [[ -n "${ORCHESTRATOR_CODING_AGENT_DEFAULT:-}" ]]; then
    adapter="$ORCHESTRATOR_CODING_AGENT_DEFAULT"
    model="${ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT:-}"
    agent_source='ORCHESTRATOR_CODING_AGENT_DEFAULT'
    if [[ -n "$model" ]]; then
      model_source='ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT'
    else
      model_source='adapter_default'
    fi
  else
    adapter="${CODING_AGENT_DEFAULT:-}"
    model="${ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT:-${CODING_AGENT_MODEL_DEFAULT:-}}"
    agent_source='CODING_AGENT_DEFAULT'
    if [[ -n "${ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT:-}" ]]; then
      model_source='ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT'
    else
      model_source='CODING_AGENT_MODEL_DEFAULT'
    fi
  fi

  [[ -n "$adapter" ]] || _error 'Set CODING_AGENT_DEFAULT or ORCHESTRATOR_CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute orchestrator agent tasks.'
  _validate_coding_agent "$adapter" "$agent_source"
  _validate_coding_agent_model "$model" "$model_source"
  [[ -d "$(_coding_agent_adapter_dir "$adapter")" ]] || _error "Unsupported coding agent '$adapter'. Missing $(_coding_agent_adapter_dir "$adapter")"
  [[ -x "$(_coding_agent_adapter_runner_path "$adapter")" ]] || _error "Coding agent '$adapter' is missing executable $(_coding_agent_adapter_runner_path "$adapter")"

  _load_selected_coding_agent "$adapter"
  ORCHESTRATOR_CODING_AGENT="$adapter"
  ORCHESTRATOR_CODING_AGENT_MODEL="$model"
  ORCHESTRATOR_CODING_AGENT_SELECTION_JSON="$(jq -nc \
    --arg adapter "$adapter" \
    --arg model "$model" \
    --arg agent_source "$agent_source" \
    --arg model_source "$model_source" \
    '{adapter:$adapter,model:$model,agent_source:$agent_source,model_source:$model_source,matched_disciplines:[]}' \
  )"
  export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
  export ORCHESTRATOR_CODING_AGENT_SELECTION_JSON
}

# ── Shared Context And Artifact Paths ─────────────────────────────────────────
_set_config_value() {
  local key="$1" value="$2"
  local file replacement tmp

  file="$(_config_file)"
  _set_config_value_in_file "$file" "$key" "$value"
}

_set_config_value_in_file() {
  local file="$1" key="$2" value="$3"
  local replacement tmp

  replacement="$(_format_env_assignment "$key" "$value")"
  tmp="${file}.tmp.$$"
  awk -v key="$key" -v replacement="$replacement" '
    BEGIN { replaced = 0 }
    $0 ~ ("^[[:space:]]*" key "[[:space:]]*=") {
      print replacement
      replaced = 1
      next
    }
    { print }
    END {
      if (!replaced) {
        print replacement
      }
    }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

_shared_project_context_file() {
  printf '%s/project_context.md' "$CONFIG_ROOT"
}

_shared_project_context_dir() {
  printf '%s/project-context' "$CONFIG_ROOT"
}

_shared_project_context_analysis_file() {
  printf '%s/analysis.md' "$(_shared_project_context_dir)"
}

_shared_project_context_metadata_file() {
  printf '%s/metadata.json' "$(_shared_project_context_dir)"
}

_shared_project_context_references_dir() {
  printf '%s/references' "$(_shared_project_context_dir)"
}

_shared_project_context_references_index_file() {
  printf '%s/references.json' "$(_shared_project_context_dir)"
}

_shared_project_context_current_file() {
  local legacy_file analysis_file
  legacy_file="$(_shared_project_context_file)"
  analysis_file="$(_shared_project_context_analysis_file)"

  if [[ -s "$legacy_file" && ( ! -s "$analysis_file" || "$legacy_file" -nt "$analysis_file" ) ]]; then
    printf '%s\n' "$legacy_file"
  elif [[ -s "$analysis_file" ]]; then
    printf '%s\n' "$analysis_file"
  else
    printf '%s\n' "$legacy_file"
  fi
}

_shared_changelog_file() {
  printf '%s/changelog.md' "$CONFIG_ROOT"
}

_shared_lessons_file() {
  printf '%s/lessons_learned.md' "$WORKER_ROOT"
}

_shared_research_dir() {
  printf '%s/research' "$WORKER_ROOT"
}

_shared_research_file() {
  printf '%s/summary.md' "$(_shared_research_dir)"
}

_shared_spec_file() {
  printf '%s/spec.md' "$(_shared_spec_dir)"
}

_shared_spec_dir() {
  printf '%s/spec' "$CONFIG_ROOT"
}

_shared_spec_references_dir() {
  printf '%s/references' "$(_shared_spec_dir)"
}

_shared_spec_references_index_file() {
  printf '%s/references.json' "$(_shared_spec_dir)"
}

_legacy_shared_spec_file() {
  printf '%s/spec.md' "$CONFIG_ROOT"
}

_run_spec_reevaluation_json_file() {
  printf '%s/spec-reevaluation.json' "$RUN_DIR"
}

_run_spec_reevaluation_report_file() {
  printf '%s/spec-reevaluation.md' "$RUN_DIR"
}

_run_pr_message_file() {
  printf '%s/pr-message.md' "$RUN_DIR"
}

_run_recovery_assessment_json_file() {
  printf '%s/recovery-assessment.json' "$RUN_DIR"
}

_run_recovery_plan_file() {
  printf '%s/recovery-plan.md' "$RUN_DIR"
}

_agent_temp_root() {
  printf '%s/temp' "$WORKER_ROOT"
}

_g8ldfish_temp_root() {
  if [[ -n "${ORCHESTRATOR_TEMP_ROOT:-}" ]]; then
    printf '%s\n' "$ORCHESTRATOR_TEMP_ROOT"
  elif [[ -n "${WORKER_ROOT:-}" ]]; then
    _agent_temp_root
  elif [[ -n "${PROJECT_ROOT:-}" ]]; then
    printf '%s/.g8ldfish/internal/worker/temp\n' "$PROJECT_ROOT"
  else
    _error 'Cannot create g8ldfish temp files before PROJECT_ROOT is set.'
  fi
}

_g8ldfish_temp_file() {
  local prefix="${1:-g8ldfish}" root
  root="$(_g8ldfish_temp_root)"
  mkdir -p "$root"
  mktemp "$root/${prefix}.XXXXXX"
}

_export_git_safe_directories() {
  local path key value count=0
  local -A seen=()

  if [[ -n "${GIT_CONFIG_COUNT:-}" && "$GIT_CONFIG_COUNT" =~ ^[0-9]+$ ]]; then
    while (( count < GIT_CONFIG_COUNT )); do
      unset "GIT_CONFIG_KEY_$count" "GIT_CONFIG_VALUE_$count"
      count=$((count + 1))
    done
  fi

  count=0
  for path in "$@"; do
    [[ -n "$path" && -d "$path" ]] || continue
    [[ -z "${seen[$path]+x}" ]] || continue
    seen["$path"]=1
    key="GIT_CONFIG_KEY_$count"
    value="GIT_CONFIG_VALUE_$count"
    export "$key=safe.directory"
    export "$value=$path"
    count=$((count + 1))
  done

  if (( count > 0 )); then
    export GIT_CONFIG_COUNT="$count"
  else
    unset GIT_CONFIG_COUNT
  fi
}

# ── Bootstrap Defaults ────────────────────────────────────────────────────────
_example_root() {
  printf '%s/.g8ldfish.example' "$ORCHESTRATOR_DIR"
}

_write_default_config() {
  local file="$1"
  _config_template > "$file"
}

_write_default_project_context() {
  cp "$(_example_root)/project_context.md" "$1"
}

_write_default_lessons() {
  mkdir -p "$(dirname "$1")"
  cp "$(_example_root)/internal/worker/lessons_learned.md" "$1"
}

_write_default_changelog() {
  cp "$(_example_root)/changelog.md" "$1"
}

_write_default_research_file() {
  mkdir -p "$(dirname "$1")"
  cp "$(_example_root)/internal/worker/research/summary.md" "$1"
}

_write_default_spec_file() {
  mkdir -p "$(dirname "$1")"
  cp "$(_example_root)/spec/spec.md" "$1"
}

_ensure_json_array_file() {
  local file="$1"
  mkdir -p "$(dirname "$file")"
  if [[ ! -s "$file" ]] || ! jq -e 'type == "array"' "$file" > /dev/null 2>&1; then
    printf '[]\n' > "$file"
  fi
}

_migrate_shared_spec_file() {
  local legacy_file spec_file
  legacy_file="$(_legacy_shared_spec_file)"
  spec_file="$(_shared_spec_file)"
  mkdir -p "$(_shared_spec_dir)" "$(_shared_spec_references_dir)"

  if [[ -f "$legacy_file" && ! -f "$spec_file" ]]; then
    mv "$legacy_file" "$spec_file"
    return 0
  fi
  if [[ -f "$legacy_file" && -f "$spec_file" ]] && cmp -s "$legacy_file" "$spec_file"; then
    rm -f "$legacy_file"
  fi
}

_reference_slug() {
  local value="$1"
  value="$(basename "$value")"
  value="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9._-]+/-/g; s/^-+//; s/-+$//')"
  [[ -n "$value" ]] || value='reference'
  printf '%s\n' "$value"
}

_copy_reference_material() {
  local source_path="$1" destination_dir="$2" slug destination
  [[ -e "$source_path" ]] || return 1
  mkdir -p "$destination_dir"
  slug="$(_reference_slug "$source_path")"
  destination="$destination_dir/$slug"
  if [[ -e "$destination" ]]; then
    destination="$destination_dir/$(date +%s)-$slug"
  fi
  if [[ -d "$source_path" ]]; then
    cp -R "$source_path" "$destination"
  else
    cp "$source_path" "$destination"
  fi
  printf '%s\n' "$destination"
}

_physical_existing_path() {
  local path="$1" dir
  if [[ -d "$path" ]]; then
    (cd "$path" && pwd -P)
  elif [[ -e "$path" ]]; then
    dir="$(cd "$(dirname "$path")" && pwd -P)"
    printf '%s/%s\n' "$dir" "$(basename "$path")"
  else
    printf '%s\n' "$path"
  fi
}

_path_is_allowed_reference_source() {
  local source_path="$1" allowed_sources_json="${2:-[]}" count i allowed source_real allowed_real
  source_real="$(_physical_existing_path "$source_path")"
  count="$(printf '%s\n' "$allowed_sources_json" | jq 'if type == "array" then length else 0 end' 2>/dev/null || printf '0')"
  i=0
  while (( i < count )); do
    allowed="$(printf '%s\n' "$allowed_sources_json" | jq -r --argjson i "$i" '.[$i] // empty')"
    if [[ -n "$allowed" ]]; then
      allowed_real="$(_physical_existing_path "$allowed")"
      if [[ -e "$source_path" && -e "$allowed" && "$source_path" -ef "$allowed" ]]; then
        return 0
      fi
      if [[ "$source_path" == "$allowed" || "$source_path" == "$allowed"/* || "$source_real" == "$allowed_real" || "$source_real" == "$allowed_real"/* ]]; then
        return 0
      fi
    fi
    i=$((i + 1))
  done
  return 1
}

_merge_reference_index_from_output() {
  local output_json="$1" index_file="$2" references_dir="$3" allowed_sources_json="${4:-[]}" temp_file new_file new_refs indexed_refs count i source_path copied_path
  mkdir -p "$references_dir"
  _ensure_json_array_file "$index_file"
  temp_file="${index_file}.tmp.$$"
  new_file="${index_file}.new.$$"
  new_refs="$(printf '%s\n' "$output_json" | jq -c '(.references // []) | if type == "array" then map(select(type == "object")) else [] end')"
  indexed_refs='[]'
  count="$(printf '%s\n' "$new_refs" | jq 'length')"
  i=0
  while (( i < count )); do
    source_path="$(printf '%s\n' "$new_refs" | jq -r --argjson i "$i" '.[$i].source_path // .[$i].path // empty')"
    copied_path="$(printf '%s\n' "$new_refs" | jq -r --argjson i "$i" '.[$i].copied_path // empty')"
    if [[ -z "$copied_path" && -n "$source_path" && -e "$source_path" ]] && _path_is_allowed_reference_source "$source_path" "$allowed_sources_json"; then
      copied_path="$(_copy_reference_material "$source_path" "$references_dir" 2>/dev/null || true)"
    fi
    indexed_refs="$(printf '%s\n' "$new_refs" | jq -c \
      --argjson existing "$indexed_refs" \
      --argjson i "$i" \
      --arg copied_path "$copied_path" \
      '$existing + [(.[$i] + {
        copied_path: (if $copied_path == "" then (.[$i].copied_path // null) else $copied_path end)
      })]')"
    i=$((i + 1))
  done
  printf '%s\n' "$indexed_refs" > "$new_file"
  jq -s '.[0] + .[1]' "$index_file" "$new_file" > "$temp_file"
  rm -f "$new_file"
  mv "$temp_file" "$index_file"
}

# ── Inert Config Parsing ──────────────────────────────────────────────────────
# Config files are KEY=value data, not shell scripts. Parsing happens here so
# project config cannot run commands or depend on shell evaluation side effects.
_config_defaults() {
  cat "$ORCHESTRATOR_DIR/funcs/config_vars.sh"
}

_config_trim_into() {
  local __var_name="$1"
  local value="$2"

  while [[ "$value" == [[:space:]]* ]]; do
    value="${value#?}"
  done
  while [[ "$value" == *[[:space:]] ]]; do
    value="${value%?}"
  done
  printf -v "$__var_name" '%s' "$value"
}

_config_parse_quoted_value() {
  local __var_name="$1" rhs="$2" quote="$3" parsed="" rest="" ch
  local escaped=0 i

  for (( i = 1; i < ${#rhs}; i++ )); do
    ch="${rhs:i:1}"
    if [[ "$quote" == "'" ]]; then
      if [[ "$ch" == "'" ]]; then
        _config_trim_into rest "${rhs:i+1}"
        [[ -z "$rest" || "${rest:0:1}" == "#" ]] || return 1
        printf -v "$__var_name" '%s' "$parsed"
        return 0
      fi
      parsed+="$ch"
      continue
    fi

    if [[ "$escaped" -eq 1 ]]; then
      case "$ch" in
        '"'|"\\"|"\$"|'`') parsed+="$ch" ;;
        *) parsed+="\\$ch" ;;
      esac
      escaped=0
      continue
    fi

    case "$ch" in
      "\\")
        escaped=1
        ;;
      '"')
        _config_trim_into rest "${rhs:i+1}"
        [[ -z "$rest" || "${rest:0:1}" == "#" ]] || return 1
        printf -v "$__var_name" '%s' "$parsed"
        return 0
        ;;
      *)
        parsed+="$ch"
        ;;
    esac
  done

  return 1
}

_config_parse_value_into() {
  local __var_name="$1" rhs
  _config_trim_into rhs "$2"

  case "${rhs:0:1}" in
    '"')
      _config_parse_quoted_value "$__var_name" "$rhs" '"'
      return
      ;;
    "'")
      _config_parse_quoted_value "$__var_name" "$rhs" "'"
      return
      ;;
  esac

  rhs="${rhs%%#*}"
  _config_trim_into rhs "$rhs"
  [[ "$rhs" =~ [[:space:]\;\&\|\<\>\`\$\(\)\{\}] ]] && return 1
  printf -v "$__var_name" '%s' "$rhs"
}

_config_known_keys_from_defaults() {
  local defaults_source="${1:-}" line key known_keys=""

  if [[ -n "$defaults_source" && -f "$defaults_source" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" =~ ^[#[:space:]]*([A-Z0-9_]+)[[:space:]]*= ]] || continue
      key="${BASH_REMATCH[1]}"
      known_keys+=" $key "
    done < "$defaults_source"
  else
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" =~ ^([A-Z0-9_]+)= ]] || continue
      key="${BASH_REMATCH[1]}"
      known_keys+=" $key "
    done < <(_config_defaults)
  fi

  printf '%s\n' "$known_keys"
}

_config_key_is_dynamic_project_key() {
  local key="$1"
  [[ "$key" =~ ^CODING_AGENT_FOR_[A-Z0-9_]+$ || "$key" =~ ^CODING_AGENT_MODEL_FOR_[A-Z0-9_]+$ ]]
}

_load_config_file_with_known_keys() {
  local file="$1" known_keys="$2" allow_dynamic="${3:-false}" line trimmed key rhs value
  [[ -f "$file" ]] || return 0

  while IFS= read -r line || [[ -n "$line" ]]; do
    _config_trim_into trimmed "$line"
    [[ -z "$trimmed" || "${trimmed:0:1}" == "#" ]] && continue
    [[ "$trimmed" =~ ^([A-Z0-9_]+)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"
    rhs="${BASH_REMATCH[2]}"
    if [[ "$known_keys" != *" $key "* ]]; then
      [[ "$allow_dynamic" == 'true' ]] || continue
      _config_key_is_dynamic_project_key "$key" || continue
    fi
    if ! _config_parse_value_into value "$rhs"; then
      _error "Invalid config value for $key in $file. Use a plain KEY=value assignment or quote the value."
    fi
    printf -v "$key" '%s' "$value"
    export "$key"
  done < "$file"
}

_load_config_file() {
  local file="$1" known_keys
  known_keys="$(_config_known_keys_from_defaults)"
  _load_config_file_with_known_keys "$file" "$known_keys" true
}

_load_adapter_runtime_config_file() {
  local file="$1" template_file="${2:-}" known_keys
  [[ -f "$file" ]] || return 0
  [[ -n "$template_file" && -f "$template_file" ]] || return 0

  known_keys="$(_config_known_keys_from_defaults "$template_file")"
  _load_config_file_with_known_keys "$file" "$known_keys"
}

_escape_env_value() {
  printf '%s' "$1" | sed 's/[\\"]/\\&/g'
}

_format_env_assignment() {
  local key="$1" value="$2"

  if [[ -z "$value" ]]; then
    printf '%s=' "$key"
    return
  fi

  if [[ "$value" =~ ^[0-9]+$ ]]; then
    printf '%s=%s' "$key" "$value"
    return
  fi

  if [[ "$value" =~ ^[A-Za-z0-9._/-]+$ ]]; then
    printf '%s=%s' "$key" "$value"
    return
  fi

  printf '%s="%s"' "$key" "$(_escape_env_value "$value")"
}

_config_redacted_file() {
  local file="$1" line trimmed key
  [[ -f "$file" ]] || return 0

  while IFS= read -r line || [[ -n "$line" ]]; do
    trimmed="$line"
    while [[ "$trimmed" == [[:space:]]* ]]; do
      trimmed="${trimmed#?}"
    done
    if [[ -z "$trimmed" || "${trimmed:0:1}" == "#" ]]; then
      printf '%s\n' "$line"
      continue
    fi
    if [[ "$trimmed" =~ ^([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*= ]]; then
      key="${BASH_REMATCH[1]}"
      printf '%s=<redacted>\n' "$key"
    else
      printf '<redacted invalid config line>\n'
    fi
  done < "$file"
}

_config_default_value() {
  local key="$1"
  _config_defaults | awk -F= -v key="$key" '$1 == key { print substr($0, length(key) + 2); exit }'
}

_config_available_folder_names() {
  local root="$1"
  [[ -d "$root" ]] || return 0

  find "$root" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null \
    | LC_ALL=C sort \
    | awk 'BEGIN { sep = "" } { printf "%s%s", sep, $0; sep = ", " } END { printf "\n" }'
}

_migrate_legacy_internal_layout() {
  local legacy_path="" new_path="" parent_dir=""
  local pairs

  pairs="$(_legacy_orchestrator_root)|$(_orchestrator_root)
$(_legacy_worker_root)|$(_worker_root)
$(_g8ldfish_root)/adapters|$(_internal_root)/adapters"

  while IFS='|' read -r legacy_path new_path; do
    [[ -n "$legacy_path" && -d "$legacy_path" ]] || continue
    [[ "$legacy_path" != "$new_path" ]] || continue
    if [[ -e "$new_path" ]]; then
      continue
    fi
    parent_dir="$(dirname "$new_path")"
    mkdir -p "$parent_dir"
    mv "$legacy_path" "$new_path"
  done <<< "$pairs"
}

_migrate_worker_context_file() {
  local old_file="$1" new_file="$2" label="$3"

  [[ -f "$old_file" ]] || return 0
  mkdir -p "$(dirname "$new_file")"
  if [[ ! -f "$new_file" ]]; then
    mv "$old_file" "$new_file"
    return 0
  fi
  if [[ -s "$old_file" ]]; then
    {
      printf '\n\n## Migrated legacy %s\n\n' "$label"
      cat "$old_file"
    } >> "$new_file"
  fi
  rm -f "$old_file"
}

_migrate_worker_context_files() {
  _migrate_worker_context_file "$CONFIG_ROOT/project-context.md" "$(_shared_project_context_file)" 'project context'
  _migrate_worker_context_file "$CONFIG_ROOT/lessons-learned.md" "$(_shared_lessons_file)" 'worker lessons'
  _migrate_worker_context_file "$CONFIG_ROOT/lessons_learned.md" "$(_shared_lessons_file)" 'worker lessons'
  _migrate_worker_context_file "$CONFIG_ROOT/RESEARCH.md" "$(_shared_research_file)" 'research summary'
}

# ── Generated Config Template ─────────────────────────────────────────────────
_config_template() {
  local ticket_adapters coding_agents example_frontend_agent example_research_agent

  ticket_adapters="$(_config_available_folder_names "$ORCHESTRATOR_DIR/adapters/ticket_managers")"
  coding_agents="$(_config_available_folder_names "$ORCHESTRATOR_DIR/adapters/coding_agents")"
  example_frontend_agent="$(printf '%s\n' "$coding_agents" | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^custom$' | sed -n '1p')"
  example_research_agent="$(printf '%s\n' "$coding_agents" | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^custom$' | sed -n '2p')"

  cat <<EOF
# .g8ldfish/config.env - g8ldfish project configuration
#
# This file is local project config. Keep it out of git when it contains
# machine-specific adapter selections or secrets. Shared worker/runtime
# internal artifacts live under .g8ldfish/internal/ and can be reviewed separately.

# ── Adapters ──────────────────────────────────────────────────────────────────
# Ticket-manager adapter folder name.
# Packaged folders: ${ticket_adapters:-none}
ADAPTER=$(_config_default_value ADAPTER)
# Default coding-agent adapter folder name.
# Packaged folders: ${coding_agents:-none}
CODING_AGENT_DEFAULT=$(_config_default_value CODING_AGENT_DEFAULT)
# Default model passed to fresh sessions for the selected coding-agent adapter.
# Leave blank to use that adapter's own default. Resumed sessions keep their
# original model.
CODING_AGENT_MODEL_DEFAULT=$(_config_default_value CODING_AGENT_MODEL_DEFAULT)
# Optional coding-agent adapter for run-level g8ldfish tasks,
# such as scan/spec aggregation, worker handoff briefs, batch assessment,
# reevaluation, recovery, and check reports. Leave blank to use CODING_AGENT_DEFAULT.
ORCHESTRATOR_CODING_AGENT_DEFAULT=$(_config_default_value ORCHESTRATOR_CODING_AGENT_DEFAULT)
# Optional model passed to fresh orchestrator-task sessions. Leave blank to
# inherit CODING_AGENT_MODEL_DEFAULT when ORCHESTRATOR_CODING_AGENT_DEFAULT is blank,
# or to use the selected orchestrator adapter's own default when it is set.
ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT=$(_config_default_value ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT)
# Discipline names must match ticket disciplines exactly after case-insensitive
# normalization. "Frontend" matches CODING_AGENT_FOR_FRONTEND, but "UI" does not.
# Example:
# CODING_AGENT_FOR_FRONTEND=${example_frontend_agent:-adapter-folder}
# CODING_AGENT_MODEL_FOR_FRONTEND=sonnet
# CODING_AGENT_FOR_RESEARCH=${example_research_agent:-adapter-folder}
# CODING_AGENT_MODEL_FOR_RESEARCH=gpt-5.2
# Workers always run on the same machine and OS as g8ldfish.
# When a ticket needs proof on another runtime, use runtime grants instead of a worker-runtime override.

# ── Git branches ──────────────────────────────────────────────────────────────
# Branch g8ldfish starts integration work from when BASE_BRANCH exists locally or on
# BASE_REMOTE.
BASE_BRANCH=$(_config_default_value BASE_BRANCH)
# Remote consulted only when BASE_BRANCH is not available locally.
BASE_REMOTE=$(_config_default_value BASE_REMOTE)
# Durable branch that receives integrated ticket commits and can be used as the PR source.
G8LDFISH_BRANCH=$(_config_default_value G8LDFISH_BRANCH)

# ── Timestamps ────────────────────────────────────────────────────────────────
# Controls g8ldfish-created runtime timestamps and human progress log timestamps.
# Use UTC, MEXICO, or an IANA name such as America/Mexico_City.
TIMEZONE=$(_config_default_value TIMEZONE)

# ── Output ───────────────────────────────────────────────────────────────────
# false keeps normal runs focused on stage, ticket, warning, error, and summary
# events. Set true when debugging adapter calls and detailed coordinator flow.
VERBOSE_OUTPUT=$(_config_default_value VERBOSE_OUTPUT)

# ── Verification ──────────────────────────────────────────────────────────────
# Runs inside worker worktrees, verifier worktrees, and the integration worktree. Set to true to disable executable verification.
# Example:
# VERIFY_CMD="npm test"
VERIFY_CMD=$(_config_default_value VERIFY_CMD)
# Time budget for the executable VERIFY_CMD step, in seconds.
VERIFY_CMD_TIMEOUT=$(_config_default_value VERIFY_CMD_TIMEOUT)

# ── Worker budgets and scheduling ─────────────────────────────────────────────
# Ticket-size soft timeouts for implementation workers, in seconds.
WORKER_TIMEOUT_XS=$(_config_default_value WORKER_TIMEOUT_XS)
WORKER_TIMEOUT_S=$(_config_default_value WORKER_TIMEOUT_S)
WORKER_TIMEOUT_M=$(_config_default_value WORKER_TIMEOUT_M)
WORKER_TIMEOUT_L=$(_config_default_value WORKER_TIMEOUT_L)
WORKER_TIMEOUT_XL=$(_config_default_value WORKER_TIMEOUT_XL)
# Added to the base worker timeout for each prior agent_timed_out failure in the current run.
WORKER_TIMEOUT_FAIL_BUFFER=$(_config_default_value WORKER_TIMEOUT_FAIL_BUFFER)
# Shared wrap-up window after a coding-agent worker hits its soft timeout.
WORKER_WRAPUP_TIMEOUT=$(_config_default_value WORKER_WRAPUP_TIMEOUT)
# Maximum failed attempts for a ticket before g8ldfish stops retrying it in the same run.
MAX_FAILURES=$(_config_default_value MAX_FAILURES)

# ── Coordinator features ──────────────────────────────────────────────────────
# Quality profile for post-worker gates: fast skips the extra review, balanced
# reviews higher-risk work, and strict reviews every non-research success.
QUALITY_PROFILE=$(_config_default_value QUALITY_PROFILE)
# When enabled, g8ldfish may launch a fresh verifier worker on retries or higher-risk tickets before integration.
ENABLE_INDEPENDENT_VERIFY=$(_config_default_value ENABLE_INDEPENDENT_VERIFY)
# Time budget for adapter-operation turns, in seconds.
ADAPTER_TIMEOUT=$(_config_default_value ADAPTER_TIMEOUT)
# Time budget for synthesis workers, in seconds.
SYNTHESIS_TIMEOUT=$(_config_default_value SYNTHESIS_TIMEOUT)
# Final reevaluation gets separate attempts because it is the final PR trust gate.
REEVALUATION_MAX_ATTEMPTS=$(_config_default_value REEVALUATION_MAX_ATTEMPTS)
REEVALUATION_TIMEOUT_ATTEMPT_1=$(_config_default_value REEVALUATION_TIMEOUT_ATTEMPT_1)
REEVALUATION_TIMEOUT_ATTEMPT_2=$(_config_default_value REEVALUATION_TIMEOUT_ATTEMPT_2)
REEVALUATION_TIMEOUT_ATTEMPT_3=$(_config_default_value REEVALUATION_TIMEOUT_ATTEMPT_3)
EOF
}

# ── Timestamp Formatting ──────────────────────────────────────────────────────
_timestamp_format_date_tz() {
  local timezone="$1" stamp
  stamp="$(TZ="$timezone" date +"%Y-%m-%dT%H:%M:%S%z")" || return
  printf '%s:%s\n' "${stamp:0:${#stamp}-2}" "${stamp: -2}"
}

_timestamp_format_date_tz_at_epoch() {
  local timezone="$1" epoch="$2" stamp
  stamp="$(TZ="$timezone" date -d "@$epoch" +"%Y-%m-%dT%H:%M:%S%z" 2>/dev/null)" \
    || stamp="$(TZ="$timezone" date -r "$epoch" +"%Y-%m-%dT%H:%M:%S%z" 2>/dev/null)" \
    || return
  printf '%s:%s\n' "${stamp:0:${#stamp}-2}" "${stamp: -2}"
}

_timestamp_format_utc_at_epoch() {
  local epoch="$1"
  date -u -d "@$epoch" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || date -u -r "$epoch" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || jq -nr --argjson epoch "$epoch" '$epoch | todateiso8601'
}

_timestamp_date_has_zoneinfo() {
  local timezone="$1"
  [[ -f "/usr/share/zoneinfo/$timezone" || -f "/usr/share/lib/zoneinfo/$timezone" ]]
}

_timestamp_format_iana() {
  local timezone="$1" python_bin
  if _timestamp_date_has_zoneinfo "$timezone"; then
    _timestamp_format_date_tz "$timezone" && return
  fi
  for python_bin in python3 python; do
    if command -v "$python_bin" >/dev/null 2>&1; then
      "$python_bin" -c 'import sys
from datetime import datetime, timezone
from zoneinfo import ZoneInfo
print(datetime.now(timezone.utc).astimezone(ZoneInfo(sys.argv[1])).isoformat(timespec="seconds"))' "$timezone" 2>/dev/null && return
    fi
  done
  if command -v pwsh >/dev/null 2>&1; then
    pwsh -NoProfile -Command '$tz=[System.TimeZoneInfo]::FindSystemTimeZoneById($args[0]); $dt=[System.TimeZoneInfo]::ConvertTime([DateTimeOffset]::UtcNow,$tz); $dt.ToString("yyyy-MM-ddTHH:mm:sszzz")' "$timezone" 2>/dev/null && return
  fi
  printf 'g8ldfish: TIMEZONE="%s" requires IANA timezone support from system date, python, or pwsh\n' "$timezone" >&2
  return 1
}

_timestamp_format_iana_at_epoch() {
  local timezone="$1" epoch="$2" python_bin
  if _timestamp_date_has_zoneinfo "$timezone"; then
    _timestamp_format_date_tz_at_epoch "$timezone" "$epoch" && return
  fi
  for python_bin in python3 python; do
    if command -v "$python_bin" >/dev/null 2>&1; then
      "$python_bin" -c 'import sys
from datetime import datetime, timezone
from zoneinfo import ZoneInfo
print(datetime.fromtimestamp(int(sys.argv[2]), timezone.utc).astimezone(ZoneInfo(sys.argv[1])).isoformat(timespec="seconds"))' "$timezone" "$epoch" 2>/dev/null && return
    fi
  done
  if command -v pwsh >/dev/null 2>&1; then
    pwsh -NoProfile -Command '$tz=[System.TimeZoneInfo]::FindSystemTimeZoneById($args[0]); $dt=[System.DateTimeOffset]::FromUnixTimeSeconds([int64]$args[1]); $local=[System.TimeZoneInfo]::ConvertTime($dt,$tz); $local.ToString("yyyy-MM-ddTHH:mm:sszzz")' "$timezone" "$epoch" 2>/dev/null && return
  fi
  printf 'g8ldfish: TIMEZONE="%s" requires IANA timezone support from system date, python, or pwsh\n' "$timezone" >&2
  return 1
}

_timestamp_at_epoch() {
  local epoch="$1" timezone="${TIMEZONE:-UTC}"
  case "$(printf '%s' "$timezone" | tr '[:upper:]' '[:lower:]')" in
    utc|z|etc/utc)
      _timestamp_format_utc_at_epoch "$epoch"
      return
      ;;
    mexico|mexico-city|america/mexico-city|america/mexico_city)
      _timestamp_format_date_tz_at_epoch 'Etc/GMT+6' "$epoch"
      return
      ;;
  esac
  if [[ "$timezone" == */* ]]; then
    _timestamp_format_iana_at_epoch "$timezone" "$epoch"
    return
  fi
  _timestamp_format_date_tz_at_epoch "$timezone" "$epoch"
}

_timestamp() {
  local timezone="${TIMEZONE:-UTC}"
  case "$(printf '%s' "$timezone" | tr '[:upper:]' '[:lower:]')" in
    utc|z|etc/utc)
      date -u +"%Y-%m-%dT%H:%M:%SZ"
      return
      ;;
    mexico|mexico-city|america/mexico-city|america/mexico_city)
      _timestamp_format_date_tz 'Etc/GMT+6'
      return
      ;;
  esac
  if [[ "$timezone" == */* ]]; then
    _timestamp_format_iana "$timezone"
    return
  fi
  _timestamp_format_date_tz "$timezone"
}

# ── Config Migration And Validation ───────────────────────────────────────────
_sync_config_vars() {
  local file="$1" tmp dynamic_file line trimmed key rhs value known_keys

  _remove_config_key "$file" 'VERIFY_TIMEOUT' >/dev/null 2>&1 || true

  tmp="${file}.tmp.$$"
  dynamic_file="${file}.dynamic.$$"
  known_keys="$(_config_known_keys_from_defaults)"
  _config_template > "$tmp"
  : > "$dynamic_file"

  while IFS= read -r line || [[ -n "$line" ]]; do
    _config_trim_into trimmed "$line"
    [[ -z "$trimmed" || "${trimmed:0:1}" == "#" ]] && continue
    [[ "$trimmed" =~ ^([A-Z0-9_]+)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"
    rhs="${BASH_REMATCH[2]}"

    if [[ "$known_keys" != *" $key "* ]]; then
      _config_key_is_dynamic_project_key "$key" || continue
    fi
    if ! _config_parse_value_into value "$rhs"; then
      _error "Invalid config value for $key in $file. Use a plain KEY=value assignment or quote the value."
    fi

    if _config_key_is_dynamic_project_key "$key"; then
      printf '%s\n' "$(_format_env_assignment "$key" "$value")" >> "$dynamic_file"
      continue
    fi
    _set_config_value_in_file "$tmp" "$key" "$value"
  done < "$file"

  if [[ -s "$dynamic_file" ]]; then
    {
      printf '\n# ── Discipline routing ───────────────────────────────────────────────────────\n'
      printf '# Project-specific worker routing overrides. Keep discipline names exact after\n'
      printf '# case-insensitive normalization.\n'
      cat "$dynamic_file"
    } >> "$tmp"
  fi

  mv "$tmp" "$file"
  rm -f "$dynamic_file"
}

_migrate_coding_agent_config_key() {
  local file="$1" legacy_value="" tmp line
  [[ -f "$file" ]] || return 0

  if ! _config_file_defines_key "$file" 'CODING_AGENT'; then
    return 0
  fi

  if _config_file_defines_key "$file" 'CODING_AGENT_DEFAULT'; then
    _reject_deprecated_project_config_keys "$file"
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*CODING_AGENT[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    if ! _config_parse_value_into legacy_value "${BASH_REMATCH[1]}"; then
      _error "Invalid config value for CODING_AGENT in $file. Use a plain KEY=value assignment or quote the value."
    fi
    break
  done < "$file"

  tmp="${file}.tmp.$$"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*CODING_AGENT[[:space:]]*= ]]; then
      printf '%s\n' "$(_format_env_assignment "CODING_AGENT_DEFAULT" "$legacy_value")"
      continue
    fi
    printf '%s\n' "$line"
  done < "$file" > "$tmp"
  mv "$tmp" "$file"
}

_migrate_timezone_config_key() {
  local file="$1" legacy_value="" tmp line
  [[ -f "$file" ]] || return 0

  if ! _config_file_defines_key "$file" 'G8LDFISH_TIMEZONE'; then
    return 0
  fi

  if _config_file_defines_key "$file" 'TIMEZONE'; then
    _remove_config_key "$file" 'G8LDFISH_TIMEZONE' >/dev/null 2>&1 || true
    return 0
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*G8LDFISH_TIMEZONE[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    if ! _config_parse_value_into legacy_value "${BASH_REMATCH[1]}"; then
      _error "Invalid config value for G8LDFISH_TIMEZONE in $file. Use a plain KEY=value assignment or quote the value."
    fi
    break
  done < "$file"

  tmp="${file}.tmp.$$"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*G8LDFISH_TIMEZONE[[:space:]]*= ]]; then
      printf '%s\n' "$(_format_env_assignment "TIMEZONE" "$legacy_value")"
      continue
    fi
    printf '%s\n' "$line"
  done < "$file" > "$tmp"
  mv "$tmp" "$file"
}

_remove_config_key() {
  local file="$1" key="$2" tmp removed=0 line
  [[ -f "$file" ]] || return 1

  tmp="${file}.tmp.$$"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[#[:space:]]*${key}[[:space:]]*= ]]; then
      removed=1
      continue
    fi
    printf '%s\n' "$line"
  done < "$file" > "$tmp"

  if [[ "$removed" -eq 1 ]]; then
    mv "$tmp" "$file"
    return 0
  fi

  rm -f "$tmp"
  return 1
}

_ensure_config() {
  CONFIG_ROOT="$(_config_root)"
  ORCHESTRATOR_ROOT="$(_orchestrator_root)"
  WORKER_ROOT="$(_worker_root)"
  export CONFIG_ROOT ORCHESTRATOR_ROOT WORKER_ROOT
  _migrate_legacy_internal_layout
  mkdir -p \
    "$(_g8ldfish_root)" \
    "$CONFIG_ROOT" \
    "$(_internal_root)" \
    "$ORCHESTRATOR_ROOT" \
    "$(_orchestrator_runs_root)" \
    "$(_orchestrator_worktrees_root)" \
    "$ORCHESTRATOR_ROOT/runtime/processes" \
    "$(_shared_project_context_dir)" \
    "$(_shared_project_context_references_dir)" \
    "$(_shared_spec_dir)" \
    "$(_shared_spec_references_dir)" \
    "$WORKER_ROOT" \
    "$(_shared_research_dir)" \
    "$(_agent_temp_root)"
  _migrate_worker_context_files
  _migrate_shared_spec_file
  [[ -s "$(_config_file)" ]] || _write_default_config "$(_config_file)"
  _migrate_coding_agent_config_key "$(_config_file)"
  _migrate_timezone_config_key "$(_config_file)"
  _sync_config_vars "$(_config_file)"
  [[ -f "$(_shared_project_context_file)" ]] || _write_default_project_context "$(_shared_project_context_file)"
  [[ -f "$(_shared_project_context_analysis_file)" ]] || cp "$(_shared_project_context_file)" "$(_shared_project_context_analysis_file)"
  [[ -f "$(_shared_project_context_metadata_file)" ]] || jq -n '{classification:"existing prototype", evidence:[], key_files:[], missing_foundations:[], constraints:[], verification_commands:[]}' > "$(_shared_project_context_metadata_file)"
  _ensure_json_array_file "$(_shared_project_context_references_index_file)"
  _ensure_json_array_file "$(_shared_spec_references_index_file)"
  [[ -f "$(_shared_changelog_file)" ]] || _write_default_changelog "$(_shared_changelog_file)"
  [[ -f "$(_shared_lessons_file)" ]] || _write_default_lessons "$(_shared_lessons_file)"
  [[ -f "$(_shared_research_file)" ]] || _write_default_research_file "$(_shared_research_file)"
  [[ -f "$(_shared_spec_file)" ]] || _write_default_spec_file "$(_shared_spec_file)"
}

_config_file_defines_key() {
  local file="$1" key="$2"
  if grep -Eq "^[[:space:]]*${key}[[:space:]]*=" "$file"; then
    return 0
  fi
  return 1
}

_reject_deprecated_project_config_keys() {
  local file="$1"

  if _config_file_defines_key "$file" 'PROJECT_NAME'; then
    _error "PROJECT_NAME is no longer supported. Remove it; g8ldfish already knows the project from the repo path."
  fi
  if _config_file_defines_key "$file" 'CODING_AGENT'; then
    _error "CODING_AGENT is no longer supported. Rename it to CODING_AGENT_DEFAULT."
  fi
  if _config_file_defines_key "$file" 'GIT_REMOTE'; then
    _error "GIT_REMOTE is no longer supported. Rename it to BASE_REMOTE."
  fi
  if _config_file_defines_key "$file" 'WORKER_RUNTIME'; then
    _error "WORKER_RUNTIME is no longer supported. g8ldfish workers always run on the same OS as the g8ldfish host; remove WORKER_RUNTIME and use runtime grants when target proof needs another runtime."
  fi
  if _config_file_defines_key "$file" 'WORKER_VERIFY_CMD'; then
    _error "WORKER_VERIFY_CMD is no longer supported. g8ldfish now uses VERIFY_CMD for worker-local verification too; remove WORKER_VERIFY_CMD and keep a single VERIFY_CMD."
  fi
  if _config_file_defines_key "$file" 'PROOF_RUNTIME_CAPABILITIES'; then
    _error "PROOF_RUNTIME_CAPABILITIES is no longer supported. Remove it and rely on the g8ldfish host runtime plus runtime grants."
  fi
}

_reject_deprecated_adapter_override_keys() {
  local file="$1"
  [[ -f "$file" ]] || return 0

  if _config_file_defines_key "$file" 'PROJECT_NAME'; then
    _error "PROJECT_NAME is no longer supported in $file. Remove it; g8ldfish already knows the project from the repo path."
  fi
  if _config_file_defines_key "$file" 'GIT_REMOTE'; then
    _error "GIT_REMOTE is no longer supported in $file. Rename it to BASE_REMOTE."
  fi
  if _config_file_defines_key "$file" 'WORKER_RUNTIME'; then
    _error "WORKER_RUNTIME is no longer supported in $file. g8ldfish workers always run on the same OS as the g8ldfish host; remove WORKER_RUNTIME and use runtime grants when target proof needs another runtime."
  fi
  if _config_file_defines_key "$file" 'WORKER_VERIFY_CMD'; then
    _error "WORKER_VERIFY_CMD is no longer supported in $file. g8ldfish now uses VERIFY_CMD for worker-local verification too; remove WORKER_VERIFY_CMD and keep a single VERIFY_CMD."
  fi
  if _config_file_defines_key "$file" 'PROOF_RUNTIME_CAPABILITIES'; then
    _error "PROOF_RUNTIME_CAPABILITIES is no longer supported in $file. Remove it and rely on the g8ldfish host runtime plus runtime grants."
  fi
}

_validate_coding_agent() {
  local cmd="${1:-}" label="${2:-CODING_AGENT_DEFAULT}"

  [[ -n "$cmd" ]] || return 0

  if [[ ! "$cmd" =~ ^[A-Za-z0-9._-]+$ ]]; then
    _error "$label must be a coding agent adapter name, not a command string."
  fi
}

_validate_coding_agent_model() {
  local model="${1:-}" label="${2:-CODING_AGENT_MODEL_DEFAULT}"

  [[ -n "$model" ]] || return 0

  if [[ ! "$model" =~ ^[A-Za-z0-9._:/+-]+$ ]]; then
    _error "$label must be a coding-agent model name, not a command string."
  fi
}

_validate_coding_agent_routing_config() {
  local key value

  _validate_coding_agent "$CODING_AGENT_DEFAULT" 'CODING_AGENT_DEFAULT'
  _validate_coding_agent_model "$CODING_AGENT_MODEL_DEFAULT" 'CODING_AGENT_MODEL_DEFAULT'
  _validate_coding_agent "$ORCHESTRATOR_CODING_AGENT_DEFAULT" 'ORCHESTRATOR_CODING_AGENT_DEFAULT'
  _validate_coding_agent_model "$ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT" 'ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT'
  if [[ -n "${ORCHESTRATOR_CODING_AGENT_DEFAULT:-}" ]]; then
    [[ -d "$(_coding_agent_adapter_dir "$ORCHESTRATOR_CODING_AGENT_DEFAULT")" ]] || _error "Unsupported coding agent '$ORCHESTRATOR_CODING_AGENT_DEFAULT'. Missing $(_coding_agent_adapter_dir "$ORCHESTRATOR_CODING_AGENT_DEFAULT")"
    [[ -x "$(_coding_agent_adapter_runner_path "$ORCHESTRATOR_CODING_AGENT_DEFAULT")" ]] || _error "Coding agent '$ORCHESTRATOR_CODING_AGENT_DEFAULT' is missing executable $(_coding_agent_adapter_runner_path "$ORCHESTRATOR_CODING_AGENT_DEFAULT")"
  fi
  while IFS= read -r key || [[ -n "$key" ]]; do
    [[ -n "$key" ]] || continue
    value="${!key:-}"
    case "$key" in
      CODING_AGENT_FOR_*)
        _validate_coding_agent "$value" "$key"
        if [[ -n "$value" ]]; then
          [[ -d "$(_coding_agent_adapter_dir "$value")" ]] || _error "Unsupported coding agent '$value'. Missing $(_coding_agent_adapter_dir "$value")"
          [[ -x "$(_coding_agent_adapter_runner_path "$value")" ]] || _error "Coding agent '$value' is missing executable $(_coding_agent_adapter_runner_path "$value")"
        fi
        ;;
      CODING_AGENT_MODEL_FOR_*)
        _validate_coding_agent_model "$value" "$key"
        ;;
    esac
  done < <(_coding_agent_routing_keys)
}

_normalize_quality_profile() {
  local profile="${1:-balanced}"
  profile="$(printf '%s' "$profile" | tr '[:upper:]' '[:lower:]')"
  case "$profile" in
    fast|balanced|strict)
      printf '%s\n' "$profile"
      ;;
    *)
      return 1
      ;;
  esac
}

_validate_quality_profile() {
  local profile="${1:-balanced}" label="${2:-QUALITY_PROFILE}" normalized
  if ! normalized="$(_normalize_quality_profile "$profile")"; then
    _error "Invalid $label: $profile. Use fast, balanced, or strict."
  fi
  printf '%s\n' "$normalized"
}

_load_config() {
  CONFIG_ROOT="$(_config_root)"
  ORCHESTRATOR_ROOT="$(_orchestrator_root)"
  WORKER_ROOT="$(_worker_root)"
  export CONFIG_ROOT ORCHESTRATOR_ROOT WORKER_ROOT
  local config_file
  config_file="$(_config_file)"
  [[ -f "$config_file" ]] || _error "Missing $config_file. Run 'g8ldfish init' first."
  _reject_deprecated_project_config_keys "$config_file"
  unset CODING_AGENT SELECTED_CODING_AGENT SELECTED_CODING_AGENT_DIR
  unset SELECTED_CODING_AGENT_CONFIG_TEMPLATE SELECTED_CODING_AGENT_RUNTIME_CONFIG_FILE
  unset SELECTED_CODING_AGENT_RUNNER_FILE
  unset ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
  unset ORCHESTRATOR_CODING_AGENT_SELECTION_JSON
  # Source canonical defaults first, then parse config.env as inert key/value data.
  # shellcheck source=funcs/config_vars.sh
  source "$ORCHESTRATOR_DIR/funcs/config_vars.sh"
  _clear_coding_agent_routing_env
  _load_config_file "$config_file"
  QUALITY_PROFILE="$(_validate_quality_profile "${QUALITY_PROFILE:-balanced}")"

  _load_selected_adapter "$ADAPTER"
  _validate_coding_agent_routing_config
  _load_default_coding_agent
  export ADAPTER BASE_BRANCH BASE_REMOTE G8LDFISH_BRANCH TIMEZONE VERIFY_CMD
  export WORKER_TIMEOUT_XS WORKER_TIMEOUT_S WORKER_TIMEOUT_M WORKER_TIMEOUT_L WORKER_TIMEOUT_XL
  export WORKER_TIMEOUT_FAIL_BUFFER
  export WORKER_WRAPUP_TIMEOUT VERIFY_CMD_TIMEOUT ADAPTER_TIMEOUT SYNTHESIS_TIMEOUT
  export REEVALUATION_MAX_ATTEMPTS REEVALUATION_TIMEOUT_ATTEMPT_1
  export REEVALUATION_TIMEOUT_ATTEMPT_2 REEVALUATION_TIMEOUT_ATTEMPT_3
  export MAX_FAILURES QUALITY_PROFILE ENABLE_INDEPENDENT_VERIFY
  export VERBOSE_OUTPUT
  export CODING_AGENT_DEFAULT CODING_AGENT_MODEL_DEFAULT
  export ORCHESTRATOR_CODING_AGENT_DEFAULT ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT
}
