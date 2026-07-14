#!/usr/bin/env bash
# context_preflight.sh — verify scan/spec context before worker orchestration

# ── Context State ────────────────────────────────────────────────────────────
_context_file_matches_example() {
  local file="$1" example_file="$2"
  [[ -s "$file" && -f "$example_file" ]] && cmp -s "$file" "$example_file"
}

_context_project_context_status() {
  local flat_file analysis_file
  flat_file="$(_shared_project_context_file)"
  analysis_file="$(_shared_project_context_analysis_file)"

  if [[ ! -s "$flat_file" && ! -s "$analysis_file" ]]; then
    printf 'missing\n'
    return 0
  fi
  if [[ -s "$flat_file" && -s "$analysis_file" ]] && ! cmp -s "$flat_file" "$analysis_file"; then
    printf 'questionable\n'
    return 0
  fi
  if _context_file_matches_example "$flat_file" "$(_example_root)/project_context.md" \
    || _context_file_matches_example "$analysis_file" "$(_example_root)/project-context/analysis.md"; then
    printf 'stale\n'
    return 0
  fi

  printf 'ready\n'
}

_context_spec_status() {
  local spec_file
  spec_file="$(_shared_spec_file)"

  if [[ ! -s "$spec_file" ]]; then
    printf 'missing\n'
    return 0
  fi
  if _context_file_matches_example "$spec_file" "$(_example_root)/spec/spec.md"; then
    printf 'stale\n'
    return 0
  fi

  printf 'ready\n'
}

# ── Canonical Defaults ───────────────────────────────────────────────────────
_context_write_greenfield_project_context() {
  local context_file analysis_file metadata_file temp_context temp_analysis temp_metadata
  context_file="$(_shared_project_context_file)"
  analysis_file="$(_shared_project_context_analysis_file)"
  metadata_file="$(_shared_project_context_metadata_file)"
  mkdir -p "$(_shared_project_context_dir)"
  temp_context="${context_file}.tmp.$$"
  temp_analysis="${analysis_file}.tmp.$$"
  temp_metadata="${metadata_file}.tmp.$$"

  cat > "$temp_context" <<'EOF'
# Project Context

## Original Ask

No existing project/source context was provided during g8ldfish run preflight.

## Scan Findings

### Repo Classification

- **Classification**: greenfield
- **Evidence**: The operator explicitly continued without current-state source material.
- **Planning Implication**: Workers should treat the project as a new implementation surface and rely on the ticket queue plus product spec for target behavior.

### Architecture And Key Files

No existing architecture or key source files were supplied.

### Repo Conventions

No project-specific conventions were supplied before execution.

### Verification Commands

Use the configured g8ldfish verification command and ticket-specific proof requirements.

### Missing Foundations

Project scaffolding, verification wiring, and implementation structure may need to be created by the first tickets.

### Execution Constraints

Do not infer existing product behavior that has not been supplied in tickets or spec.

## Current State Notes

This is a greenfield context marker created by g8ldfish run preflight.

## Constraints

Treat missing current-state context honestly. Do not invent existing architecture.

## Planning Notes

Planning is outside g8ldfish. Execute the selected ticket queue with this greenfield boundary.
EOF
  cp "$temp_context" "$temp_analysis"
  jq -n '{
    classification:"greenfield",
    evidence:["The operator continued without current-state source material."],
    key_files:[],
    missing_foundations:["Project scaffolding and verification wiring may need to be created by tickets."],
    constraints:["Do not infer existing architecture that was not supplied."],
    verification_commands:[]
  }' > "$temp_metadata"
  mv "$temp_context" "$context_file"
  mv "$temp_analysis" "$analysis_file"
  mv "$temp_metadata" "$metadata_file"
}

_context_write_ticket_queue_spec() {
  local spec_file temp_spec
  spec_file="$(_shared_spec_file)"
  mkdir -p "$(_shared_spec_dir)"
  temp_spec="${spec_file}.tmp.$$"
  cat > "$temp_spec" <<'EOF'
# Product Spec

## Goal

Execute the selected ticket queue as the source of truth. No broader future-state product spec was supplied before this run.

## Desired Behavior

Each ticket defines its own target behavior, acceptance criteria, proof expectations, and constraints. Workers must satisfy the ticket contract without inventing unrelated scope.

## Proof Expectations

Use ticket-level verification requirements, configured local verification, and final g8ldfish review to decide whether the integrated branch is ready.

## Constraints

- Do not add roadmap, planning, or product scope that is not present in the ticket queue.
- Keep changes as narrow as the selected tickets allow.

## Open Questions

- No broader product spec was supplied.
EOF
  mv "$temp_spec" "$spec_file"
}

# ── Interactive Collection ───────────────────────────────────────────────────
_context_preflight_collect_sources() {
  local label="$1" stage="$2" first_prompt="$3" hint resolved_path
  local -a sources=()

  printf '\n%s\n' "$label" >&2
  printf '%*s\n' "${#label}" '' | tr ' ' '-' >&2
  printf '  %s\n' "$first_prompt" >&2
  printf '  Give a path or describe the source. Leave blank to use the default described above.\n' >&2
  printf '  After the first source, keep adding more sources or leave blank to continue.\n\n' >&2

  while :; do
    _tty_read hint 'Source: '
    [[ -z "${hint//[[:space:]]/}" ]] && break
    while IFS= read -r resolved_path || [[ -n "$resolved_path" ]]; do
      resolved_path="${resolved_path%$'\r'}"
      [[ -n "$resolved_path" ]] && sources+=("$resolved_path")
    done < <(_source_hint_resolve_paths "$stage" "$hint")
  done

  [[ "${#sources[@]}" -gt 0 ]] && printf '%s\n' "${sources[@]}"
}

_context_preflight_run_command() {
  local command_name="$1"
  shift
  "${BASH:-bash}" "$ORCHESTRATOR_DIR/${command_name}.sh" --g8ldfish-internal-run-preflight --quiet "$@" "$PROJECT_ROOT"
}

# ── Run Preflight ────────────────────────────────────────────────────────────
_run_context_preflight() {
  local context_status spec_status source
  local -a context_sources=("${run_scan_inputs[@]}") spec_sources=("${run_spec_inputs[@]}") args=()

  context_status="$(_context_project_context_status)"
  spec_status="$(_context_spec_status)"

  if [[ "${#context_sources[@]}" -gt 0 ]]; then
    for source in "${context_sources[@]}"; do
      args+=(--g8ldfish-internal-source "$source")
    done
    _context_preflight_run_command scan "${args[@]}"
    context_status="$(_context_project_context_status)"
  fi

  if [[ "$context_status" != 'ready' && "${#context_sources[@]}" -eq 0 ]]; then
    if [[ "${ORCHESTRATOR_JSON:-false}" == 'true' || ! _stdin_is_tty ]]; then
      _error "Project context is $context_status. Pass 'g8ldfish run --scan PATH_OR_HINT', or run g8ldfish run interactively and choose greenfield context."
    fi
    mapfile -t context_sources < <(_context_preflight_collect_sources 'Project Context' 'scan' "Project context is $context_status. Point me toward current-state source material, or leave blank for a greenfield project.")
    if [[ "${#context_sources[@]}" -eq 0 ]]; then
      _context_write_greenfield_project_context
      _out '  Wrote greenfield project context.'
    else
      args=()
      for source in "${context_sources[@]}"; do
        args+=(--g8ldfish-internal-source "$source")
      done
      _context_preflight_run_command scan "${args[@]}"
    fi
  fi

  spec_status="$(_context_spec_status)"
  if [[ "${#spec_sources[@]}" -gt 0 ]]; then
    args=()
    for source in "${spec_sources[@]}"; do
      args+=(--g8ldfish-internal-source "$source")
    done
    _context_preflight_run_command spec "${args[@]}"
    spec_status="$(_context_spec_status)"
  fi

  if [[ "$spec_status" != 'ready' && "${#spec_sources[@]}" -eq 0 ]]; then
    if [[ "${ORCHESTRATOR_JSON:-false}" == 'true' || ! _stdin_is_tty ]]; then
      _error "Product spec is $spec_status. Pass 'g8ldfish run --spec PATH_OR_HINT', or run g8ldfish run interactively and choose the ticket queue as the source of truth."
    fi
    mapfile -t spec_sources < <(_context_preflight_collect_sources 'Product Spec' 'spec' "Product spec is $spec_status. Point me toward future-state product/spec material, or leave blank to use the ticket queue as the source of truth.")
    if [[ "${#spec_sources[@]}" -eq 0 ]]; then
      _context_write_ticket_queue_spec
      _out '  Wrote minimal ticket-queue product spec.'
    else
      args=()
      for source in "${spec_sources[@]}"; do
        args+=(--g8ldfish-internal-source "$source")
      done
      _context_preflight_run_command spec "${args[@]}"
    fi
  fi
}
