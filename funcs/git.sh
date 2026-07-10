#!/usr/bin/env bash
# git.sh — git, branch, and worktree helpers for g8ldfish

# ── Repository And Branch Resolution ──────────────────────────────────────────
_require_git_repo() {
  git -C "$PROJECT_ROOT" rev-parse --show-toplevel > /dev/null 2>&1 || _error "$PROJECT_ROOT is not a git repository."
}

_base_ref() {
  if git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$BASE_BRANCH" > /dev/null 2>&1; then
    printf '%s' "$BASE_BRANCH"
  elif git -C "$PROJECT_ROOT" rev-parse --verify "$BASE_REMOTE/$BASE_BRANCH" > /dev/null 2>&1; then
    printf '%s/%s' "$BASE_REMOTE" "$BASE_BRANCH"
  else
    _error "Base branch '$BASE_BRANCH' was not found locally or on $BASE_REMOTE."
  fi
}

_integration_branch_name() {
  local run_id="${1:-}"
  local branch_prefix="${G8LDFISH_BRANCH:-g8ldfish}"

  if [[ -z "$run_id" ]]; then
    printf '%s' "$branch_prefix"
    return 0
  fi

  printf '%s_%s' "$branch_prefix" "$run_id"
}

_branch_is_g8ldfish_integration_branch() {
  local branch="$1"
  local branch_prefix="${G8LDFISH_BRANCH:-g8ldfish}"
  local run_suffix

  [[ -n "$branch" ]] || return 1
  [[ "$branch" == "${branch_prefix}_"* ]] || return 1
  run_suffix="${branch#"${branch_prefix}_"}"
  [[ "$run_suffix" =~ ^[0-9]+$ ]]
}

_branch_exists() {
  local branch="$1"
  git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$branch" > /dev/null 2>&1
}

_worktree_path_for_branch() {
  local branch="$1" admin_root admin_dir head_line gitfile_path

  admin_root="$(_git_worktrees_admin_root)"
  [[ -d "$admin_root" ]] || return 0

  while IFS= read -r admin_dir; do
    [[ -f "$admin_dir/HEAD" ]] || continue
    IFS= read -r head_line < "$admin_dir/HEAD" || continue
    [[ "$head_line" == "ref: refs/heads/$branch" ]] || continue
    [[ -f "$admin_dir/gitdir" ]] || continue
    IFS= read -r gitfile_path < "$admin_dir/gitdir" || continue

    if [[ "$gitfile_path" == /* ]]; then
      gitfile_path="$(_path_normalize_abs "$gitfile_path")"
    else
      gitfile_path="$(cd "$admin_dir" && _path_normalize_abs "$gitfile_path")"
    fi
    printf '%s\n' "$(dirname "$gitfile_path")"
    return 0
  done < <(find "$admin_root" -mindepth 1 -maxdepth 1 -type d | sort)
}

_git_worktrees_admin_root() {
  printf "%s/worktrees\n" "$(git -C "$PROJECT_ROOT" rev-parse --absolute-git-dir)"
}

# ── Path Safety ───────────────────────────────────────────────────────────────
_normalize_realpath_input() {
  local path="$1"

  if command -v cygpath > /dev/null 2>&1; then
    case "$path" in
      [A-Za-z]:/*|[A-Za-z]:\\*|\\\\*)
        cygpath -u "$path"
        return 0
        ;;
    esac
  fi

  printf '%s\n' "$path"
}

_path_normalize_abs() {
  local path="$1"
  local cwd part prefix normalized probe root suffix
  local -a input_parts=()
  local -a output_parts=()
  local -a suffix_parts=()

  path="$(_normalize_realpath_input "$path")"
  case "$path" in
    /*) ;;
    *)
      cwd="$(pwd -P)"
      path="$cwd/$path"
      ;;
  esac

  prefix="/"
  IFS='/' read -r -a input_parts <<< "${path#/}"
  for part in "${input_parts[@]}"; do
    case "$part" in
      ''|.) ;;
      ..)
        if [[ "${#output_parts[@]}" -gt 0 ]]; then
          unset 'output_parts[${#output_parts[@]}-1]'
        fi
        ;;
      *)
        output_parts+=("$part")
        ;;
    esac
  done

  normalized="$prefix"
  if [[ "${#output_parts[@]}" -gt 0 ]]; then
    local IFS='/'
    normalized="/${output_parts[*]}"
  fi
  probe="$normalized"
  while [[ "$probe" != "/" && ! -e "$probe" ]]; do
    suffix_parts=("${probe##*/}" "${suffix_parts[@]+"${suffix_parts[@]}"}")
    probe="${probe%/*}"
    [[ -n "$probe" ]] || probe="/"
  done

  if [[ -e "$probe" ]]; then
    if [[ -d "$probe" ]]; then
      root="$(cd "$probe" && pwd -P)"
    else
      root="$(cd "$(dirname "$probe")" && pwd -P)/$(basename "$probe")"
    fi
    if [[ "${#suffix_parts[@]}" -gt 0 ]]; then
      local IFS='/'
      suffix="${suffix_parts[*]}"
      normalized="$root/$suffix"
    else
      normalized="$root"
    fi
  fi
  printf '%s\n' "$normalized"
}

_path_relative_to() {
  local from="$1"
  local to="$2"
  local common=0 i relative=""
  local -a from_parts=()
  local -a to_parts=()

  from="$(_path_normalize_abs "$from")"
  to="$(_path_normalize_abs "$to")"
  IFS='/' read -r -a from_parts <<< "${from#/}"
  IFS='/' read -r -a to_parts <<< "${to#/}"

  while [[ "$common" -lt "${#from_parts[@]}" && "$common" -lt "${#to_parts[@]}" && "${from_parts[$common]}" == "${to_parts[$common]}" ]]; do
    common=$((common + 1))
  done

  for ((i = common; i < ${#from_parts[@]}; i++)); do
    [[ -n "${from_parts[$i]}" ]] || continue
    relative+="${relative:+/}.."
  done
  for ((i = common; i < ${#to_parts[@]}; i++)); do
    [[ -n "${to_parts[$i]}" ]] || continue
    relative+="${relative:+/}${to_parts[$i]}"
  done

  printf '%s\n' "${relative:-.}"
}

_path_within_dir() {
  local path="$1" parent="$2"
  local resolved_path resolved_parent

  resolved_path="$(_path_normalize_abs "$path")"
  resolved_parent="$(_path_normalize_abs "$parent")"
  [[ "$resolved_path" == "$resolved_parent" || "$resolved_path" == "$resolved_parent"/* ]]
}

# ── Worktree Archive And Cleanup ──────────────────────────────────────────────
# Worker branches and worktrees are disposable, but the configured integration
# branch is durable and must never be deleted by cleanup helpers.
_worktrees_root_dir() {
  printf '%s' "$(_orchestrator_worktrees_root)"
}

_worktree_snapshot_metadata_file() {
  local worktree="$1"
  printf '%s/.orchestrator-worktree-archive.json' "$worktree"
}

_remove_directory_with_retries() {
  local target="$1" label="${2:-directory}"
  local attempt max_attempts=6

  [[ -e "$target" ]] || return 0
  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    if rm -rf "$target" >/dev/null 2>&1; then
      [[ ! -e "$target" ]] && return 0
    fi
    [[ ! -e "$target" ]] && return 0
    if ((attempt < max_attempts)); then
      sleep 1
    fi
  done

  _error "Could not remove g8ldfish $label after waiting for filesystem handles to release: $target. Close terminals, editors, or tools using that path and retry."
}

_linked_worktree_admin_dir_from_path() {
  local worktree="$1" gitfile gitdir_line gitdir_path admin_root

  gitfile="$worktree/.git"
  [[ -f "$gitfile" ]] || return 1
  IFS= read -r gitdir_line < "$gitfile" || return 1
  [[ "$gitdir_line" == gitdir:\ * ]] || return 1
  gitdir_path="${gitdir_line#gitdir: }"
  if [[ "$gitdir_path" != /* ]]; then
    gitdir_path="$(cd "$worktree" && _path_normalize_abs "$gitdir_path")"
  else
    gitdir_path="$(_path_normalize_abs "$gitdir_path")"
  fi

  admin_root="$(_path_normalize_abs "$(_git_worktrees_admin_root)")"
  _path_within_dir "$gitdir_path" "$admin_root" || return 1
  printf '%s\n' "$gitdir_path"
}

_linked_worktree_branch_from_path() {
  local worktree="$1" admin_dir head_line

  admin_dir="$(_linked_worktree_admin_dir_from_path "$worktree")" || return 1
  [[ -f "$admin_dir/HEAD" ]] || return 1
  IFS= read -r head_line < "$admin_dir/HEAD" || return 1
  [[ "$head_line" == ref:\ refs/heads/* ]] || return 1
  printf '%s\n' "${head_line#ref: refs/heads/}"
}

_archived_worktree_branch_from_path() {
  local worktree="$1" metadata_file

  metadata_file="$(_worktree_snapshot_metadata_file "$worktree")"
  [[ -f "$metadata_file" ]] || return 1
  jq -r '.original_branch // empty' "$metadata_file"
}

_worktree_branch_from_path() {
  local worktree="$1" branch=''

  if branch="$(_linked_worktree_branch_from_path "$worktree" 2>/dev/null)" && [[ -n "$branch" ]]; then
    printf '%s\n' "$branch"
    return 0
  fi
  if branch="$(_archived_worktree_branch_from_path "$worktree" 2>/dev/null)" && [[ -n "$branch" ]]; then
    printf '%s\n' "$branch"
    return 0
  fi
  return 1
}

_delete_branch_if_allowed() {
  local branch="$1" current_branch

  [[ -n "$branch" ]] || return 0
  [[ "$branch" == "$BASE_BRANCH" ]] && return 0
  [[ "$branch" == "${G8LDFISH_BRANCH:-g8ldfish}" ]] && return 0
  _branch_is_g8ldfish_integration_branch "$branch" && return 0
  [[ "$branch" == 'main' ]] && return 0
  current_branch="$(git -C "$PROJECT_ROOT" branch --show-current 2>/dev/null || true)"
  [[ -n "$current_branch" && "$branch" == "$current_branch" ]] && return 0
  [[ "$branch" == worker/* || "$branch" =~ ^[0-9]+$ ]] || return 0
  _branch_exists "$branch" || return 0
  git -C "$PROJECT_ROOT" branch -D "$branch" > /dev/null 2>&1 || true
}

_archive_worktree_snapshot() {
  local worktree="$1" branch="$2" run_id="$3" role="$4"
  local gitfile archive_gitfile metadata_file admin_dir='' admin_root

  [[ -d "$worktree" ]] || return 0
  gitfile="$worktree/.git"
  archive_gitfile="$worktree/.git.orchestrator-archived"
  metadata_file="$(_worktree_snapshot_metadata_file "$worktree")"

  if [[ -f "$gitfile" ]]; then
    admin_dir="$(_linked_worktree_admin_dir_from_path "$worktree" 2>/dev/null || true)"
    mv "$gitfile" "$archive_gitfile"
  fi

  jq -n \
    --arg archived_at "$(_timestamp)" \
    --arg cleanup_mode "archive" \
    --arg run_id "$run_id" \
    --arg role "$role" \
    --arg original_branch "$branch" \
    --arg original_worktree "$worktree" \
    --arg original_gitdir "$admin_dir" \
    '{
      archived_at:$archived_at,
      cleanup_mode:$cleanup_mode,
      run_id:(if $run_id == "" then null else $run_id end),
      role:$role,
      original_branch:(if $original_branch == "" then null else $original_branch end),
      original_worktree:$original_worktree,
      original_gitdir:(if $original_gitdir == "" then null else $original_gitdir end)
    }' > "$metadata_file"

  if [[ -n "$admin_dir" && -d "$admin_dir" ]]; then
    admin_root="$(_path_normalize_abs "$(_git_worktrees_admin_root)")"
    if _path_within_dir "$admin_dir" "$admin_root"; then
      _remove_directory_with_retries "$admin_dir" 'git worktree admin directory'
    fi
  fi
}

_worktree_snapshot_already_archived() {
  local worktree="$1"
  [[ -f "$(_worktree_snapshot_metadata_file "$worktree")" && ! -f "$worktree/.git" ]]
}

_delete_worktree_directory() {
  local worktree="$1"

  [[ -e "$worktree" ]] || return 0
  _path_within_dir "$worktree" "$(_worktrees_root_dir)" || _error "Refusing to remove worktree outside g8ldfish runtime state: $worktree"
  if git -C "$PROJECT_ROOT" worktree remove --force "$worktree" > /dev/null 2>&1; then
    return 0
  fi
  _remove_directory_with_retries "$worktree" 'worktree directory'
}

_cleanup_worktree_branch_pair() {
  local worktree="$1" branch="$2" keep_branch="$3" run_id="$4" role="$5"

  _delete_worktree_directory "$worktree"

  if [[ "$keep_branch" != 'true' ]]; then
    _delete_branch_if_allowed "$branch"
  fi
}

# ── Finalized Run Cleanup ─────────────────────────────────────────────────────
_finalized_run_ids() {
  local summary_file run_id

  [[ -d "$(_orchestrator_runs_root)" ]] || return 0

  for summary_file in "$(_orchestrator_runs_root)"/*/summary.json; do
    [[ -f "$summary_file" ]] || continue
    run_id="$(basename "$(dirname "$summary_file")")"
    [[ -n "$run_id" ]] || continue
    if jq -e '
      if has("backlog_complete") then
        .backlog_complete == true
      else
        (.status // "") == "completed"
      end
    ' "$summary_file" > /dev/null 2>&1; then
      printf '%s\n' "$run_id"
    fi
  done | sort
}

_cleanup_finalized_worker_git_state() {
  local run_id="$1" run_worktrees_dir worktree branch

  run_worktrees_dir="$(_orchestrator_worktrees_root)/$run_id"
  [[ -d "$run_worktrees_dir" ]] || return 0

  while IFS= read -r worktree; do
    [[ -n "$worktree" ]] || continue
    [[ "$(basename "$worktree")" == 'integration' ]] && continue
    branch="$(_worktree_branch_from_path "$worktree" 2>/dev/null || true)"
    _cleanup_worktree_branch_pair "$worktree" "$branch" 'false' "$run_id" 'worker'
  done < <(find "$run_worktrees_dir" -mindepth 1 -maxdepth 1 -type d | sort)
}

_cleanup_worker_result_git_state() {
  local result_file="$1" run_id="${2:-}"
  local worktree branch

  [[ -f "$result_file" ]] || return 0
  worktree="$(jq -r '.worktree // empty' "$result_file" 2>/dev/null || true)"
  branch="$(jq -r '.branch // empty' "$result_file" 2>/dev/null || true)"
  [[ -n "$worktree" || -n "$branch" ]] || return 0
  if [[ -n "$worktree" && -z "$branch" ]]; then
    branch="$(_worktree_branch_from_path "$worktree" 2>/dev/null || true)"
  fi
  if [[ -n "$worktree" ]]; then
    _cleanup_worktree_branch_pair "$worktree" "$branch" 'false' "$run_id" 'worker'
  else
    _delete_branch_if_allowed "$branch"
  fi
}

_run_integration_branch_for_id() {
  local run_id="$1" run_file summary_file

  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  summary_file="$(_orchestrator_runs_root)/$run_id/summary.json"
  if [[ -f "$run_file" ]]; then
    jq -r '.integration_branch // empty' "$run_file"
  elif [[ -f "$summary_file" ]]; then
    jq -r '.integration_branch // empty' "$summary_file"
  fi
}

_run_integration_dir_for_id() {
  local run_id="$1" run_file summary_file

  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  summary_file="$(_orchestrator_runs_root)/$run_id/summary.json"
  if [[ -f "$run_file" ]]; then
    jq -r '.integration_dir // empty' "$run_file"
  elif [[ -f "$summary_file" ]]; then
    jq -r '.integration_dir // empty' "$summary_file"
  fi
}

_cleanup_finalized_integration_git_state() {
  local run_id="$1" keep_branch="$2"
  local branch dir

  branch="$(_run_integration_branch_for_id "$run_id")"
  dir="$(_run_integration_dir_for_id "$run_id")"
  if [[ -n "$dir" && -d "$dir" ]]; then
    _cleanup_worktree_branch_pair "$dir" "$branch" "$keep_branch" "$run_id" 'integration'
  elif [[ "$keep_branch" != 'true' ]]; then
    _delete_branch_if_allowed "$branch"
  fi
}

_cleanup_finalized_git_state() {
  local run_id latest_run_id keep_branch
  local -a finalized_run_ids=()

  mapfile -t finalized_run_ids < <(_finalized_run_ids)
  [[ "${#finalized_run_ids[@]}" -gt 0 ]] || return 0
  latest_run_id="${finalized_run_ids[$((${#finalized_run_ids[@]} - 1))]}"

  for run_id in "${finalized_run_ids[@]}"; do
    _cleanup_finalized_worker_git_state "$run_id"
  done

  for run_id in "${finalized_run_ids[@]}"; do
    keep_branch='false'
    [[ "$run_id" == "$latest_run_id" ]] && keep_branch='true'
    _cleanup_finalized_integration_git_state "$run_id" "$keep_branch"
  done

  git -C "$PROJECT_ROOT" worktree prune > /dev/null 2>&1 || true
}

# ── Worktree Preparation ──────────────────────────────────────────────────────
_remove_existing_branch_worktree() {
  local branch="$1" target_dir="${2:-}"
  local existing_dir

  git -C "$PROJECT_ROOT" worktree prune > /dev/null 2>&1 || true
  existing_dir="$(_worktree_path_for_branch "$branch")"
  [[ -n "$existing_dir" ]] || return 0
  [[ "$existing_dir" == "$target_dir" ]] && return 0
  [[ "$existing_dir" == "$PROJECT_ROOT" ]] && return 0
  _path_within_dir "$existing_dir" "$(_worktrees_root_dir)" || return 0

  git -C "$PROJECT_ROOT" worktree remove --force "$existing_dir" > /dev/null 2>&1 || true
  git -C "$PROJECT_ROOT" worktree prune > /dev/null 2>&1 || true
}

_relativize_linked_worktree_metadata() {
  local worktree="$1"
  local admin_dir worktree_gitfile relative_admin_dir

  [[ -d "$worktree" ]] || return 0
  worktree_gitfile="$worktree/.git"
  [[ -f "$worktree_gitfile" ]] || return 0

  admin_dir="$(_linked_worktree_admin_dir_from_path "$worktree" 2>/dev/null || true)"
  [[ -n "$admin_dir" && -d "$admin_dir" ]] || return 0

  worktree="$(_path_normalize_abs "$worktree")"
  admin_dir="$(_path_normalize_abs "$admin_dir")"
  relative_admin_dir="$(_path_relative_to "$worktree" "$admin_dir")"

  printf 'gitdir: %s\n' "$relative_admin_dir" > "$worktree_gitfile"
}

_prepare_integration_worktree() {
  local run_id="$1" branch_override="${2:-}" base_override="${3:-}"
  local branch dir base_ref existing_dir current_branch output resolved_retry_commit
  branch="${branch_override:-$(_integration_branch_name "$run_id")}"
  git check-ref-format --branch "$branch" > /dev/null 2>&1 \
    || _error "Invalid integration branch '$branch' for run $run_id."
  dir="$(_orchestrator_worktrees_root)/$run_id/integration"
  mkdir -p "$(dirname "$dir")"
  existing_dir="$(_worktree_path_for_branch "$branch")"
  if [[ "${G8LDFISH_INTERNAL_RETRY_LAUNCH:-false}" == 'true' ]] && _branch_exists "$branch"; then
    _error "Retry target branch '$branch' already exists. Retry requires a new run id and will not reuse ambiguous integration state."
  fi
  if [[ -n "$base_override" ]] && _branch_exists "$branch"; then
    resolved_retry_commit="$(git -C "$PROJECT_ROOT" rev-parse --verify "$base_override^{commit}" 2>/dev/null || true)"
    [[ -n "$resolved_retry_commit" && "$resolved_retry_commit" == "$base_override" ]] \
      || _error "Recorded integration base commit '$base_override' is unavailable for run $run_id."
    git -C "$PROJECT_ROOT" merge-base --is-ancestor "$base_override" "refs/heads/$branch" \
      || _error "Integration branch '$branch' does not contain recorded base commit '$base_override' for run $run_id."
  fi
  if [[ "${G8LDFISH_INTERNAL_RETRY_LAUNCH:-false}" == 'true' && -n "$existing_dir" && "$existing_dir" != "$dir" ]] && _path_within_dir "$existing_dir" "$(_worktrees_root_dir)"; then
    git -C "$existing_dir" checkout --detach HEAD > /dev/null 2>&1 || true
    existing_dir="$(_worktree_path_for_branch "$branch")"
  fi
  if [[ "$existing_dir" == "$dir" && ( -d "$dir/.git" || -f "$dir/.git" ) ]]; then
    printf '%s\n%s\n' "$branch" "$dir"
    return 0
  fi
  _remove_existing_branch_worktree "$branch" "$dir"
  if [[ -d "$dir/.git" || -f "$dir/.git" ]]; then
    git -C "$PROJECT_ROOT" worktree remove --force "$dir" > /dev/null 2>&1 || true
  fi
  if [[ -d "$dir" && ! -e "$dir/.git" ]]; then
    _delete_worktree_directory "$dir"
  fi
  current_branch="$(git -C "$PROJECT_ROOT" branch --show-current 2>/dev/null || true)"
  if [[ "$current_branch" == "$branch" ]]; then
    _error "Integration branch '$branch' is checked out in the main project worktree. Switch to '$BASE_BRANCH' or another non-integration branch before running g8ldfish."
  fi
  if _branch_exists "$branch"; then
    if ! output="$(git -C "$PROJECT_ROOT" worktree add "$dir" "$branch" 2>&1)"; then
      _error "Could not prepare integration worktree for run $run_id on branch '$branch': $output"
    fi
  else
    if [[ "${G8LDFISH_INTERNAL_RETRY_LAUNCH:-false}" == 'true' ]]; then
      base_ref="${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT:-}"
      [[ -n "$base_ref" ]] \
        || _error "Retry launch for run $run_id is missing its source integration commit. Start retries with 'g8ldfish retry'."
      resolved_retry_commit="$(git -C "$PROJECT_ROOT" rev-parse --verify "$base_ref^{commit}" 2>/dev/null || true)"
      [[ -n "$resolved_retry_commit" && "$resolved_retry_commit" == "$base_ref" ]] \
        || _error "Retry source commit '$base_ref' is unavailable for run $run_id. Restore the selected source run branch before retrying."
    elif [[ -n "$base_override" ]]; then
      resolved_retry_commit="$(git -C "$PROJECT_ROOT" rev-parse --verify "$base_override^{commit}" 2>/dev/null || true)"
      [[ -n "$resolved_retry_commit" && "$resolved_retry_commit" == "$base_override" ]] \
        || _error "Recorded integration base commit '$base_override' is unavailable for run $run_id."
      base_ref="$base_override"
    else
      base_ref="$(_base_ref)"
    fi
    if ! output="$(git -C "$PROJECT_ROOT" worktree add -b "$branch" "$dir" "$base_ref" 2>&1)"; then
      _error "Could not prepare integration worktree for run $run_id from base '$base_ref' on branch '$branch': $output"
    fi
    if [[ "${G8LDFISH_INTERNAL_RETRY_LAUNCH:-false}" == 'true' ]]; then
      resolved_retry_commit="$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)"
      [[ "$resolved_retry_commit" == "$base_ref" ]] \
        || _error "Retry integration branch '$branch' did not start from source commit '$base_ref'."
    fi
  fi
  _relativize_linked_worktree_metadata "$dir"
  printf '%s\n%s\n' "$branch" "$dir"
}

_prepare_worker_worktree() {
  local run_id="$1" ticket_id="$2" title="$3" base_sha="$4" attempt="${5:-1}"
  local slug safe_ticket_id suffix branch dir existing_dir
  slug="$(_ticket_slug "$title")"
  safe_ticket_id="$(_ticket_require_safe_id "$ticket_id")"
  suffix=''
  if [[ "$attempt" -gt 1 ]]; then
    suffix="-r${attempt}"
  fi
  branch="worker/${safe_ticket_id}-${slug}${suffix}"
  dir="$(_orchestrator_worktrees_root)/$run_id/${safe_ticket_id}-${slug}${suffix}"
  existing_dir="$(_worktree_path_for_branch "$branch")"
  if [[ "${G8LDFISH_INTERNAL_RETRY_LAUNCH:-false}" == 'true' && -n "$existing_dir" && "$existing_dir" != "$dir" ]]; then
    suffix="${suffix}-run-${run_id}"
    branch="worker/${safe_ticket_id}-${slug}${suffix}"
    dir="$(_orchestrator_worktrees_root)/$run_id/${safe_ticket_id}-${slug}${suffix}"
  fi
  _remove_existing_branch_worktree "$branch" "$dir"
  if [[ -d "$dir/.git" || -f "$dir/.git" ]]; then
    git -C "$PROJECT_ROOT" worktree remove --force "$dir" > /dev/null 2>&1 || true
  fi
  if [[ -d "$dir" && ! -e "$dir/.git" ]]; then
    _delete_worktree_directory "$dir"
  fi
  git -C "$PROJECT_ROOT" worktree add -B "$branch" "$dir" "$base_sha" > /dev/null 2>&1
  _relativize_linked_worktree_metadata "$dir"
  printf '%s\n%s\n' "$branch" "$dir"
}

_prepare_verifier_worktree() {
  local run_id="$1" ticket_id="$2" title="$3" commit_sha="$4" attempt="${5:-1}"
  local slug safe_ticket_id suffix branch dir existing_dir
  slug="$(_ticket_slug "$title")"
  safe_ticket_id="$(_ticket_require_safe_id "$ticket_id")"
  suffix="-verify"
  if [[ "$attempt" -gt 1 ]]; then
    suffix="${suffix}-r${attempt}"
  fi
  branch="worker/${safe_ticket_id}-${slug}${suffix}"
  dir="$(_orchestrator_worktrees_root)/$run_id/${safe_ticket_id}-${slug}${suffix}"
  existing_dir="$(_worktree_path_for_branch "$branch")"
  if [[ "${G8LDFISH_INTERNAL_RETRY_LAUNCH:-false}" == 'true' && -n "$existing_dir" && "$existing_dir" != "$dir" ]]; then
    suffix="${suffix}-run-${run_id}"
    branch="worker/${safe_ticket_id}-${slug}${suffix}"
    dir="$(_orchestrator_worktrees_root)/$run_id/${safe_ticket_id}-${slug}${suffix}"
  fi
  _remove_existing_branch_worktree "$branch" "$dir"
  if [[ -d "$dir/.git" || -f "$dir/.git" ]]; then
    git -C "$PROJECT_ROOT" worktree remove --force "$dir" > /dev/null 2>&1 || true
  fi
  if [[ -d "$dir" && ! -e "$dir/.git" ]]; then
    _delete_worktree_directory "$dir"
  fi
  git -C "$PROJECT_ROOT" worktree add -B "$branch" "$dir" "$commit_sha" > /dev/null 2>&1
  _relativize_linked_worktree_metadata "$dir"
  printf '%s\n%s\n' "$branch" "$dir"
}

# ── Commit And Integration ────────────────────────────────────────────────────
_commit_worker_changes() {
  local worktree="$1" ticket_id="$2" title="$3" allow_empty="${4:-false}"
  local add_output
  if [[ -z "$(git -C "$worktree" status --short)" ]]; then
    if [[ "$allow_empty" == 'true' ]]; then
      git -C "$worktree" commit --allow-empty -m "worker: #${ticket_id} ${title}" > /dev/null 2>&1
      return $?
    fi
    return 2
  fi
  if ! add_output="$(git -C "$worktree" add -A 2>&1)"; then
    [[ -n "$add_output" ]] && printf '%s\n' "$add_output" >&2
    return 1
  fi
  [[ -n "$add_output" ]] && _run_verbose_log "$add_output"
  git -C "$worktree" commit -m "worker: #${ticket_id} ${title}" > /dev/null 2>&1
}

_commit_is_empty() {
  local repo_root="$1" commit_sha="$2"
  local parent_sha commit_tree parent_tree

  parent_sha="$(git -C "$repo_root" rev-parse "${commit_sha}^" 2>/dev/null)" || return 1
  commit_tree="$(git -C "$repo_root" rev-parse "${commit_sha}^{tree}" 2>/dev/null)" || return 1
  parent_tree="$(git -C "$repo_root" rev-parse "${parent_sha}^{tree}" 2>/dev/null)" || return 1
  [[ "$commit_tree" == "$parent_tree" ]]
}

_abort_in_progress_git_operation() {
  local worktree="$1"

  git -C "$worktree" cherry-pick --abort > /dev/null 2>&1 || true
  git -C "$worktree" merge --abort > /dev/null 2>&1 || true
  git -C "$worktree" rebase --abort > /dev/null 2>&1 || true
}

_integrate_worker_commit() {
  local worktree="$1" commit_sha="$2"
  local base_sha replay_commit

  # The integration worktree is g8ldfish-owned. Advisory agents and verification
  # helpers must not leave it dirty or mid-operation, but reset here as the
  # final safety boundary before cherry-picking a worker commit.
  _abort_in_progress_git_operation "$worktree"
  git -C "$worktree" reset --hard HEAD > /dev/null 2>&1 || return $?
  git -C "$worktree" clean -fd > /dev/null 2>&1 || return $?

  base_sha="$(git -C "$worktree" merge-base HEAD "$commit_sha" 2>/dev/null || true)"
  [[ -n "$base_sha" ]] || base_sha="$(git -C "$worktree" rev-parse "${commit_sha}^" 2>/dev/null || true)"

  if [[ -n "$base_sha" ]]; then
    while IFS= read -r replay_commit; do
      [[ -n "$replay_commit" ]] || continue
      if _commit_is_empty "$worktree" "$replay_commit"; then
        git -C "$worktree" cherry-pick --allow-empty -x "$replay_commit" > /dev/null 2>&1 || return $?
      else
        git -C "$worktree" cherry-pick -x "$replay_commit" > /dev/null 2>&1 || return $?
      fi
    done < <(git -C "$worktree" rev-list --reverse "${base_sha}..${commit_sha}")
    return 0
  fi

  git -C "$worktree" cherry-pick -x "$commit_sha" > /dev/null 2>&1
}

_reset_integration_worktree() {
  local worktree="$1" ref="$2"

  _abort_in_progress_git_operation "$worktree"
  git -C "$worktree" reset --hard "$ref" > /dev/null 2>&1 || return $?
  git -C "$worktree" clean -fd > /dev/null 2>&1
}
