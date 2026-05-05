#!/usr/bin/env bash
# prompts.sh — shared prompt file helpers for Goldfish workers

: "${ORCHESTRATOR_DIR:=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# ── Prompt Asset Resolution ───────────────────────────────────────────────────
_prompt_repo_file() {
  local relative_path="$1"
  local prompt_file="$ORCHESTRATOR_DIR/$relative_path"

  [[ -f "$prompt_file" ]] || _error "Prompt file not found: $relative_path"
  printf '%s\n' "$prompt_file"
}

# ── Prompt File Assembly ──────────────────────────────────────────────────────
# Stable instructions live in markdown assets. Shell callers append only runtime
# paths, JSON snippets, and other generated context.
_prompt_write_base_file() {
  local output_file="$1" relative_path="$2"
  cat "$(_prompt_repo_file "$relative_path")" > "$output_file"
}

_prompt_render_file_with_replacements() {
  local relative_path="$1"
  shift
  local rendered token value

  [[ $(( $# % 2 )) -eq 0 ]] || _error "Prompt replacement list for $relative_path must be token/value pairs."
  rendered="$(cat "$(_prompt_repo_file "$relative_path")")"
  while [[ $# -gt 0 ]]; do
    token="$1"
    value="$2"
    rendered="${rendered//$token/$value}"
    shift 2
  done
  printf '%s\n' "$rendered"
}

_prompt_write_base_file_with_replacements() {
  local output_file="$1" relative_path="$2"
  shift 2
  _prompt_render_file_with_replacements "$relative_path" "$@" > "$output_file"
}

_prompt_append_file() {
  local output_file="$1" relative_path="$2"
  cat "$(_prompt_repo_file "$relative_path")" >> "$output_file"
}

_prompt_append_file_with_replacements() {
  local output_file="$1" relative_path="$2"
  shift 2
  _prompt_render_file_with_replacements "$relative_path" "$@" >> "$output_file"
}

_prompt_append_repository_instructions() {
  local output_file="$1"
  printf '\n\n' >> "$output_file"
  _prompt_append_file "$output_file" 'prompts/shared/REPO_INSTRUCTIONS.md'
}

_prompt_append_progress_markers() {
  local output_file="$1" phase="$2"

  awk -v phase="$phase" '
    {
      gsub(/__PHASE__/, phase)
      print
    }
  ' "$(_prompt_repo_file 'prompts/shared/PROGRESS_MARKERS.md')" >> "$output_file"
}
