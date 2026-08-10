#!/usr/bin/env bash
# source_resolver.sh — resolve free-form local source hints into readable paths

if [[ -n "${_G8LDFISH_SOURCE_RESOLVER_SH_LOADED:-}" ]]; then
  return 0
fi
_G8LDFISH_SOURCE_RESOLVER_SH_LOADED=1

# ── Source Hint Artifacts ─────────────────────────────────────────────────────
_source_hint_task_dir() {
  _agent_task_next_dir 'source_resolve'
}

_source_hint_candidate_paths_json() {
  local root="${1:?}"

  (
    cd "$root" || exit 1
    find . -maxdepth 5 \
      \( \( -type d ! -path . -name '.*' \) -o -path './node_modules' \) -prune \
      -o \( -type f -o -type d \) -print 2>/dev/null \
      | sed 's#^\./##' \
      | awk 'NF && $0 != "."' \
      | sort \
      | head -n 500
  ) | jq -Rcs 'split("\n") | map(select(length > 0))'
}

# ── Path Resolution ───────────────────────────────────────────────────────────
_source_hint_absolute_path() {
  local path="${1:?}" dir
  if [[ -d "$path" ]]; then
    (cd "$path" && pwd -P)
  else
    dir="$(cd "$(dirname "$path")" && pwd -P)"
    printf '%s/%s\n' "$dir" "$(basename "$path")"
  fi
}

_source_hint_real_path() {
  local path="${1:?}" dir target

  if command -v realpath > /dev/null 2>&1; then
    realpath "$path"
    return 0
  fi

  if [[ -d "$path" ]]; then
    (cd "$path" && pwd -P)
    return 0
  fi

  if [[ -L "$path" ]] && target="$(readlink "$path" 2>/dev/null)"; then
    case "$target" in
      /*|[A-Za-z]:*)
        _source_hint_real_path "$target"
        ;;
      *)
        dir="$(dirname "$path")"
        _source_hint_real_path "$dir/$target"
        ;;
    esac
    return 0
  fi

  _source_hint_absolute_path "$path"
}

_source_hint_existing_path_absolute() {
  local path="${1:?}" project_path

  if [[ -f "$path" || -d "$path" ]]; then
    _source_hint_real_path "$path"
    return 0
  fi

  project_path="${PROJECT_ROOT:?}/$path"
  if [[ -f "$project_path" || -d "$project_path" ]]; then
    _source_hint_real_path "$project_path"
    return 0
  fi

  return 1
}

_source_hint_path_is_inside_project() {
  local path_abs="${1:?}" project_abs
  project_abs="$(_source_hint_real_path "$PROJECT_ROOT")"
  [[ "$path_abs" == "$project_abs" || "$path_abs" == "$project_abs"/* ]]
}

_source_hint_looks_like_path() {
  local hint="${1:-}" base

  case "$hint" in
    /*|./*|../*|~/*|*\\*|*/*|[A-Za-z]:*)
      return 0 ;;
  esac

  base="$(basename "$hint")"
  [[ "$base" == *.* ]]
}

_source_hint_resolution_file_is_valid() {
  local output_file="${1:?}"

  jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string") and ((.error // "") | length > 0))
      or
      (.ok == true
       and ((.resolved_paths // []) | type == "array")
       and all((.resolved_paths // [])[]; type == "string")
       and ((.ignored_hints // []) | type == "array")
       and all((.ignored_hints // [])[]; type == "string")
       and ((.message // "") | type == "string"))
    )
  ' "$output_file" > /dev/null 2>&1
}

_source_hint_agent_is_available() {
  [[ -n "${SELECTED_CODING_AGENT:-}" || -n "${ORCHESTRATOR_CODING_AGENT_DEFAULT:-}" ]]
}

_source_hint_resolve_paths() {
  local stage="${1:?}" hint="${2:?}" trimmed task_dir candidates_file request_file output_file prompt_file log_file
  local resolved abs_path ok error emitted=0 message
  trimmed="${hint//[[:space:]]/}"

  [[ -n "$trimmed" ]] || return 0

  if abs_path="$(_source_hint_existing_path_absolute "$hint" 2>/dev/null)"; then
    printf '%s\n' "$abs_path"
    return 0
  fi

  if ! _source_hint_agent_is_available; then
    printf 'Warning: source hint was not a path and no coding agent is available to resolve it: %s\n' "$hint" >&2
    return 0
  fi

  _run_verbose_log "Resolving source hint for $stage: $hint"
  task_dir="$(_source_hint_task_dir)"
  mkdir -p "$task_dir"
  candidates_file="${task_dir}/candidate-paths.json"
  request_file="${task_dir}/request.json"
  output_file="${task_dir}/output.json"
  prompt_file="${task_dir}/prompt.md"
  log_file="${task_dir}/agent.log"

  _source_hint_candidate_paths_json "$PROJECT_ROOT" > "$candidates_file"
  jq -n \
    --arg task "source_resolve" \
    --arg stage "$stage" \
    --arg project_root "$PROJECT_ROOT" \
    --arg hint "$hint" \
    --slurpfile candidate_paths "$candidates_file" \
    '{
      task: $task,
      stage: $stage,
      project_root: $project_root,
      hint: $hint,
      candidate_paths: ($candidate_paths[0] // []),
      output_contract: {
        ok: "boolean",
        resolved_paths: "array of existing local files or folders when ok is true",
        ignored_hints: "array of unresolved hint strings",
        message: "short explanation",
        error: "string when ok is false"
      }
    }' > "$request_file"

  if ! _agent_task_run 'source_resolve' "$(_agent_task_source_resolve_prompt_asset)" "$request_file" "$output_file" "$prompt_file" "$log_file" "$PROJECT_ROOT" "${SYNTHESIS_TIMEOUT:-300}"; then
    printf 'Warning: source hint resolver failed; continuing without that source. See %s\n' "$log_file" >&2
    return 0
  fi

  if ! _source_hint_resolution_file_is_valid "$output_file"; then
    printf 'Warning: source hint resolver returned invalid output; continuing without that source. See %s\n' "$output_file" >&2
    return 0
  fi

  ok="$(jq -r '.ok' "$output_file")"
  if [[ "$ok" != "true" ]]; then
    error="$(jq -r '.error // "resolution failed"' "$output_file")"
    printf 'Warning: source hint resolver could not resolve source: %s\n' "$error" >&2
    return 0
  fi

  while IFS= read -r resolved || [[ -n "$resolved" ]]; do
    resolved="${resolved%$'\r'}"
    [[ -n "$resolved" ]] || continue
    if abs_path="$(_source_hint_existing_path_absolute "$resolved" 2>/dev/null)"; then
      if ! _source_hint_path_is_inside_project "$abs_path"; then
        printf 'Warning: source hint resolver returned an out-of-project path and it was ignored: %s\n' "$resolved" >&2
        continue
      fi
      emitted=1
      _run_verbose_log "Resolved source hint to: $abs_path"
      printf '%s\n' "$abs_path"
    else
      printf 'Warning: source hint resolver returned a missing path and it was ignored: %s\n' "$resolved" >&2
    fi
  done < <(jq -r '.resolved_paths[]?' "$output_file")

  if [[ "$emitted" -eq 0 ]]; then
    message="$(jq -r '.message // "No matching local file or folder was found."' "$output_file")"
    printf 'No matching source was resolved for hint: %s\n' "$hint" >&2
    [[ -n "${message//[[:space:]]/}" ]] && printf 'Resolver note: %s\n' "$message" >&2
  fi
}
