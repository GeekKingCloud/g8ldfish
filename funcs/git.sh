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

# Git for Windows may report a path through its drive-letter form while Bash
# reaches the same directory through an MSYS mount such as /tmp. Convert both
# forms to one absolute mixed-style identity before security comparisons.
_path_identity_abs() {
  local path

  path="$(_path_normalize_abs "$1")" || return 1
  if command -v cygpath > /dev/null 2>&1; then
    cygpath -am "$path"
  else
    printf '%s\n' "$path"
  fi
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

  resolved_path="$(_path_identity_abs "$path")"
  resolved_parent="$(_path_identity_abs "$parent")"
  [[ "$resolved_path" == "$resolved_parent" || "$resolved_path" == "$resolved_parent"/* ]]
}

_path_has_symlink_component_below_project() {
  local target="$1" root current relative part
  local -a _path_parts=()

  root="$(_normalize_realpath_input "$PROJECT_ROOT")"
  target="$(_normalize_realpath_input "$target")"
  [[ "$target" == "$root" || "$target" == "$root"/* ]] || return 0
  current="$root"
  [[ ! -L "$current" ]] || return 0
  relative="${target#"$root"}"
  relative="${relative#/}"
  IFS='/' read -r -a _path_parts <<< "$relative"
  for part in "${_path_parts[@]}"; do
    [[ -n "$part" ]] || continue
    current="$current/$part"
    [[ ! -L "$current" ]] || return 0
  done
  return 1
}

_git_worktree_is_clean() {
  local worktree="$1" status

  status="$(git -C "$worktree" status --porcelain --untracked-files=all 2>/dev/null)" || return 1
  [[ -z "$status" ]]
}

_git_worktree_inventory_fingerprint() {
  local worktree="$1" temp_base temp_dir payload_file untracked_file ignored_file fingerprint link_target rc=0

  temp_base="${TMPDIR:-${TEMP:-/tmp}}"
  if _path_within_dir "$temp_base" "$worktree" 2>/dev/null; then
    temp_base='/tmp'
  fi
  temp_dir="$(mktemp -d "$temp_base/g8ldfish-inventory.XXXXXX" 2>/dev/null)" || return 1
  payload_file="$temp_dir/payload"
  untracked_file="$temp_dir/untracked"
  ignored_file="$temp_dir/ignored"

  (
    cd "$worktree" || exit 1
    git ls-files --others --exclude-standard -z > "$untracked_file" || exit 1
    git ls-files --others --ignored --exclude-standard -z > "$ignored_file" || exit 1
    {
      printf 'head\0'
      git rev-parse --verify 'HEAD^{commit}' || exit 1
      printf 'tracked\0'
      git diff --binary HEAD -- || exit 1
      printf 'untracked\0'
      while IFS= read -r -d '' path; do
        [[ -e "$path" || -L "$path" ]] || exit 1
        printf '%s\0' "$path"
        if [[ -L "$path" ]]; then
          link_target="$(readlink "$path")" || exit 1
          printf 'symlink\0%s\0' "$link_target" || exit 1
        elif [[ -f "$path" ]]; then
          git hash-object --no-filters -- "$path" || exit 1
        else
          printf 'nonregular\0'
        fi
      done < "$untracked_file"
      printf 'ignored\0'
      while IFS= read -r -d '' path; do
        [[ -e "$path" || -L "$path" ]] || exit 1
        printf '%s\0' "$path"
        if [[ -L "$path" ]]; then
          link_target="$(readlink "$path")" || exit 1
          printf 'symlink\0%s\0' "$link_target" || exit 1
        elif [[ -f "$path" ]]; then
          git hash-object --no-filters -- "$path" || exit 1
        else
          printf 'nonregular\0'
        fi
      done < "$ignored_file"
    } > "$payload_file"
  ) || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    fingerprint="$(git hash-object --stdin < "$payload_file")" || rc=$?
  fi
  rm -rf "$temp_dir"
  [[ "$rc" -eq 0 && -n "${fingerprint:-}" ]] || return 1
  printf '%s\n' "$fingerprint"
}

_path_mode_bits() {
  local path="$1" mode

  mode="$(stat -c '%a' "$path" 2>/dev/null)" \
    || mode="$(stat -f '%Lp' "$path" 2>/dev/null)" \
    || return 1
  printf '%s\n' "$mode"
}

# Hash every path, regular-file content, symlink target, and mode below a
# boundary while pruning only explicitly disposable paths. This is detection,
# not process containment; a mismatch is never repaired as authoritative state.
_filesystem_boundary_fingerprint() {
  local root="$1" exclusion relative path quoted_path mode content_hash link_target fingerprint rc=0
  local temp_base temp_dir paths_file records_file sorted_file
  local -a exclusions=("${@:2}") find_args=()

  [[ -d "$root" && ! -L "$root" ]] || return 1
  root="$(_path_normalize_abs "$root")" || return 1
  temp_base="${TMPDIR:-${TEMP:-/tmp}}"
  if _path_within_dir "$temp_base" "$root" 2>/dev/null; then
    temp_base='/tmp'
  fi
  temp_dir="$(mktemp -d "$temp_base/g8ldfish-boundary.XXXXXX" 2>/dev/null)" || return 1
  paths_file="$temp_dir/paths"
  records_file="$temp_dir/records"
  sorted_file="$temp_dir/sorted"

  find_args=(. -xdev)
  if [[ "${#exclusions[@]}" -gt 0 ]]; then
    find_args+=( '(' )
    for exclusion in "${exclusions[@]}"; do
      _path_within_dir "$exclusion" "$root" || { rm -rf "$temp_dir"; return 1; }
      relative="$(_path_relative_to "$root" "$exclusion")" || { rm -rf "$temp_dir"; return 1; }
      [[ "$relative" != '.' ]] || { rm -rf "$temp_dir"; return 1; }
      find_args+=( -path "./$relative" -o -path "./$relative/*" -o )
    done
    unset "find_args[$((${#find_args[@]} - 1))]"
    find_args+=( ')' -prune -o )
  fi
  find_args+=( -mindepth 1 -print0 )

  (cd "$root" && find "${find_args[@]}") > "$paths_file" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    : > "$records_file"
    while IFS= read -r -d '' relative; do
      path="$root/${relative#./}"
      [[ -e "$path" || -L "$path" ]] || { rc=1; break; }
      printf -v quoted_path '%q' "${relative#./}"
      mode="$(_path_mode_bits "$path")" || { rc=1; break; }
      if [[ -L "$path" ]]; then
        link_target="$(readlink "$path")" || { rc=1; break; }
        printf 'l %s %s %q\n' "$mode" "$quoted_path" "$link_target" >> "$records_file" || { rc=1; break; }
      elif [[ -d "$path" ]]; then
        printf 'd %s %s\n' "$mode" "$quoted_path" >> "$records_file" || { rc=1; break; }
      elif [[ -f "$path" ]]; then
        content_hash="$(git hash-object --no-filters -- "$path")" || { rc=1; break; }
        printf 'f %s %s %s\n' "$mode" "$content_hash" "$quoted_path" >> "$records_file" || { rc=1; break; }
      else
        printf 'o %s %s\n' "$mode" "$quoted_path" >> "$records_file" || { rc=1; break; }
      fi
    done < "$paths_file"
  fi
  if [[ "$rc" -eq 0 ]]; then
    LC_ALL=C sort "$records_file" > "$sorted_file" || rc=$?
  fi
  if [[ "$rc" -eq 0 ]]; then
    fingerprint="$(git hash-object --stdin < "$sorted_file")" || rc=$?
  fi
  rm -rf "$temp_dir"
  [[ "$rc" -eq 0 && -n "${fingerprint:-}" ]] || return 1
  printf '%s\n' "$fingerprint"
}

_final_review_repository_metadata_fingerprint() {
  {
    printf 'head\0'
    git -C "$PROJECT_ROOT" rev-parse --verify 'HEAD^{commit}' || return 1
    printf 'refs\0'
    git -C "$PROJECT_ROOT" for-each-ref --format='%(refname)%00%(objectname)' || return 1
    printf 'config\0'
    git -C "$PROJECT_ROOT" config --local --null --list || return 1
    printf 'worktrees\0'
    git -C "$PROJECT_ROOT" worktree list --porcelain || return 1
    printf 'shallow\0'
    git -C "$PROJECT_ROOT" rev-parse --is-shallow-repository || return 1
  } | git hash-object --stdin
}

_final_review_project_boundary_fingerprint() {
  local candidate
  local -a exclusions=()

  # The exact integration checkout, canonical review inputs, and repository
  # metadata are sealed separately. Excluding their storage roots keeps this
  # project-file boundary stable when old runtime scratch or Git object files
  # are large, transient, or concurrently maintained by Goldfish itself.
  for candidate in "$PROJECT_ROOT/.git" "${CONFIG_ROOT:-}"; do
    [[ -n "$candidate" && ( -e "$candidate" || -L "$candidate" ) ]] || continue
    _path_within_dir "$candidate" "$PROJECT_ROOT" || return 1
    exclusions+=("$candidate")
  done

  _filesystem_boundary_fingerprint "$PROJECT_ROOT" "${exclusions[@]}"
}

# ── Worktree Archive And Cleanup ──────────────────────────────────────────────
# Generic worktree cleanup may delete disposable worker branches, but it never
# deletes run integration branches. Clean closeout uses a separate run-owned
# helper only after the selected run evidence has been archived successfully.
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

_worktree_matches_assignment() {
  local run_id="$1" worktree="$2" expected_branch="$3"
  local actual_branch common_dir git_dir

  [[ -n "$run_id" && -n "$worktree" && -n "$expected_branch" ]] || return 1
  [[ -d "$worktree" ]] || return 1
  _path_within_dir "$worktree" "$(_orchestrator_worktrees_root)/$run_id" || return 1
  actual_branch="$(git -C "$worktree" branch --show-current 2>/dev/null || true)"
  [[ "$actual_branch" == "$expected_branch" ]] || return 1
  common_dir="$(git -C "$worktree" rev-parse --git-common-dir 2>/dev/null || true)"
  git_dir="$(git -C "$worktree" rev-parse --absolute-git-dir 2>/dev/null || true)"
  [[ -n "$common_dir" && -n "$git_dir" ]] || return 1
  if [[ "$common_dir" != /* ]]; then
    common_dir="$(cd "$worktree" && _path_normalize_abs "$common_dir")"
  else
    common_dir="$(_path_normalize_abs "$common_dir")"
  fi
  [[ "$(_path_identity_abs "$common_dir")" == "$(_path_identity_abs "$git_dir")" ]]
}

_canonical_run_integration_worktree_path() {
  local run_id="$1"
  local lexical root canonical

  lexical="$(_orchestrator_worktrees_root)/$run_id/integration"
  _path_has_symlink_component_below_project "$lexical" && return 1
  root="$(_path_normalize_abs "$(_orchestrator_worktrees_root)")"
  canonical="$(_path_normalize_abs "$lexical")"
  _path_within_dir "$canonical" "$root" || return 1
  printf '%s\n' "$canonical"
}

_canonical_integration_worktree_invalid() {
  CANONICAL_INTEGRATION_WORKTREE_ERROR="$1"
  return 1
}

_canonical_integration_worktree_is_valid() {
  local run_id="$1" branch="$2" expected_head="$3" worktree="$4"
  local canonical actual_path actual_branch actual_head actual_root common_dir project_git_dir

  CANONICAL_INTEGRATION_WORKTREE_ERROR=''
  canonical="$(_canonical_run_integration_worktree_path "$run_id")" || {
    _canonical_integration_worktree_invalid 'The canonical integration path was unsafe.'
    return 1
  }
  [[ -n "$worktree" ]] || {
    _canonical_integration_worktree_invalid 'Git did not assign the integration branch to a worktree.'
    return 1
  }
  actual_path="$(_path_normalize_abs "$worktree")"
  [[ "$(_path_identity_abs "$actual_path")" == "$(_path_identity_abs "$canonical")" ]] || {
    _canonical_integration_worktree_invalid 'Git assigned the integration branch to a different path.'
    return 1
  }
  actual_branch="$(_linked_worktree_branch_from_path "$actual_path" 2>/dev/null || true)"
  [[ "$actual_branch" == "$branch" ]] || {
    _canonical_integration_worktree_invalid 'The canonical worktree Git metadata named a different branch.'
    return 1
  }
  actual_head="$(git -C "$actual_path" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)"
  [[ "$actual_head" == "$expected_head" ]] || {
    _canonical_integration_worktree_invalid 'The canonical worktree HEAD did not match the trusted integration commit.'
    return 1
  }
  actual_root="$(git -C "$actual_path" rev-parse --show-toplevel 2>/dev/null || true)"
  [[ -n "$actual_root" \
    && "$(_path_identity_abs "$actual_root")" == "$(_path_identity_abs "$canonical")" ]] || {
    _canonical_integration_worktree_invalid 'Git reported a different root for the canonical integration worktree.'
    return 1
  }
  _git_worktree_is_clean "$actual_path" || {
    _canonical_integration_worktree_invalid 'The canonical integration worktree contained uncommitted files.'
    return 1
  }
  common_dir="$(git -C "$actual_path" rev-parse --git-common-dir 2>/dev/null || true)"
  [[ -n "$common_dir" ]] || {
    _canonical_integration_worktree_invalid 'The canonical worktree common Git directory could not be read.'
    return 1
  }
  if [[ "$common_dir" != /* ]]; then
    common_dir="$(cd "$actual_path" && _path_normalize_abs "$common_dir")"
  else
    common_dir="$(_path_normalize_abs "$common_dir")"
  fi
  project_git_dir="$(_path_normalize_abs "$(git -C "$PROJECT_ROOT" rev-parse --absolute-git-dir)")"
  [[ "$(_path_identity_abs "$common_dir")" == "$(_path_identity_abs "$project_git_dir")" ]] || {
    _canonical_integration_worktree_invalid 'The canonical worktree did not share the project Git directory.'
    return 1
  }
}

# Final review may create its missing canonical worktree, but it never removes or
# reassigns an ambiguous checkout. Serialized runtime paths are not inputs here.
_prepare_existing_integration_worktree_canonical() {
  local run_id="$1" branch="$2" expected_head="$3"
  local canonical assigned current_branch output

  canonical="$(_canonical_run_integration_worktree_path "$run_id")" \
    || _error 'The canonical integration worktree path is outside its owned root or crosses a symbolic link.'
  current_branch="$(git -C "$PROJECT_ROOT" branch --show-current 2>/dev/null || true)"
  [[ "$current_branch" != "$branch" ]] \
    || _error "Integration branch '$branch' is checked out in the main project worktree."
  assigned="$(_worktree_path_for_branch "$branch" 2>/dev/null || true)"
  if [[ -n "$assigned" ]]; then
    _canonical_integration_worktree_is_valid "$run_id" "$branch" "$expected_head" "$assigned" \
      || _error 'The integration branch is assigned to a noncanonical or invalid worktree.'
  else
    [[ ! -e "$canonical" ]] \
      || _error "The canonical integration worktree path already exists without a valid Git assignment: $canonical"
    mkdir -p "$(dirname "$canonical")"
    if ! output="$(git -C "$PROJECT_ROOT" worktree add "$canonical" "$branch" 2>&1)"; then
      _error "Could not create the canonical integration worktree for run $run_id: $output"
    fi
    _relativize_linked_worktree_metadata "$canonical"
    assigned="$(_worktree_path_for_branch "$branch" 2>/dev/null || true)"
    _canonical_integration_worktree_is_valid "$run_id" "$branch" "$expected_head" "$assigned" \
      || _error 'The newly created canonical integration worktree failed Git assignment validation.'
  fi

  printf '%s\n' "$canonical"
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
  if [[ -d "$worktree/.git" ]]; then
    branch="$(git -C "$worktree" branch --show-current 2>/dev/null || true)"
    if [[ -n "$branch" ]]; then
      printf '%s\n' "$branch"
      return 0
    fi
  fi
  if branch="$(_archived_worktree_branch_from_path "$worktree" 2>/dev/null)" && [[ -n "$branch" ]]; then
    printf '%s\n' "$branch"
    return 0
  fi
  return 1
}

_delete_branch_if_allowed() {
  local branch="$1" expected_sha="${2:-}" current_branch current_sha

  [[ -n "$branch" && -n "$expected_sha" ]] || return 0
  [[ "$branch" == "$BASE_BRANCH" ]] && return 0
  [[ "$branch" == "${G8LDFISH_BRANCH:-g8ldfish}" ]] && return 0
  _branch_is_g8ldfish_integration_branch "$branch" && return 0
  [[ "$branch" == 'main' ]] && return 0
  current_branch="$(git -C "$PROJECT_ROOT" branch --show-current 2>/dev/null || true)"
  [[ -n "$current_branch" && "$branch" == "$current_branch" ]] && return 0
  [[ "$branch" == worker/* || "$branch" =~ ^[0-9]+$ ]] || return 0
  _branch_exists "$branch" || return 0
  current_sha="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$branch^{commit}" 2>/dev/null || true)"
  [[ "$current_sha" == "$expected_sha" ]] || return 0
  git -C "$PROJECT_ROOT" update-ref -d "refs/heads/$branch" "$expected_sha" > /dev/null 2>&1 || true
}

_delete_abandoned_run_integration_branch() {
  local run_id="$1" branch="${2:-}" ownership_verified="${3:-false}" expected_sha="${4:-}" current_branch branch_prefix

  [[ "$ownership_verified" == 'true' ]] || return 1
  [[ "$expected_sha" =~ ^[0-9a-fA-F]{40,64}$ ]] || return 1
  [[ "$run_id" =~ ^[0-9]+$ ]] || return 0
  [[ -n "$branch" ]] || branch="$(_integration_branch_name "$run_id")"
  git check-ref-format --branch "$branch" > /dev/null 2>&1 || return 0
  [[ "$branch" == *"_${run_id}" ]] || return 0
  branch_prefix="${branch%"_${run_id}"}"
  [[ -n "$branch_prefix" && "$branch_prefix" != worker/* ]] || return 0
  [[ "$branch" == "$BASE_BRANCH" || "$branch" == 'main' || "$branch" == "${G8LDFISH_BRANCH:-g8ldfish}" ]] && return 0
  current_branch="$(git -C "$PROJECT_ROOT" branch --show-current 2>/dev/null || true)"
  [[ -n "$current_branch" && "$branch" == "$current_branch" ]] && return 0
  _branch_exists "$branch" || return 0
  git -C "$PROJECT_ROOT" update-ref -d "refs/heads/$branch" "$expected_sha"
}

_run_integration_branch_ownership_is_valid() {
  local run_id="$1" branch="$2" run_file recorded_branch established base_commit result_file integrated_commit branch_head worktree_path
  local integrated_commits_json='[]'

  _RUN_INTEGRATION_BRANCH_OWNED_SHA=''
  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  [[ -f "$run_file" ]] || return 1
  jq -e 'type == "object"' "$run_file" > /dev/null 2>&1 || return 1
  recorded_branch="$(_jq_text '.integration_branch // empty' "$run_file")"
  established="$(_jq_text 'if has("integration_branch_established") then .integration_branch_established else ((.integration_branch // "") != "") end' "$run_file")"
  [[ "$recorded_branch" == "$branch" && "$established" == 'true' ]] || return 1
  base_commit="$(_jq_text '.base.commit // .retry.source_commit // empty' "$run_file")"
  [[ "$base_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] || return 1
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$base_commit" "$branch" > /dev/null 2>&1 || return 1
  branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$branch^{commit}" 2>/dev/null || true)"
  [[ "$branch_head" =~ ^[0-9a-fA-F]{40,64}$ ]] || return 1

  worktree_path="$(_worktree_path_for_branch "$branch" 2>/dev/null || true)"
  if [[ -n "$worktree_path" ]] && _path_within_dir "$worktree_path" "$(_orchestrator_worktrees_root)/$run_id"; then
    _RUN_INTEGRATION_BRANCH_OWNED_SHA="$branch_head"
    return 0
  fi

  for result_file in "$(_orchestrator_runs_root)/$run_id"/results/*.json; do
    [[ -f "$result_file" ]] || continue
    integrated_commit="$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)"
    [[ -n "$integrated_commit" ]] || continue
    git -C "$PROJECT_ROOT" merge-base --is-ancestor "$integrated_commit" "$branch" > /dev/null 2>&1 || return 1
    integrated_commits_json="$(printf '%s\n' "$integrated_commits_json" | jq -c --arg commit "$integrated_commit" 'if index($commit) then . else . + [$commit] end')"
  done
  [[ "$(printf '%s\n' "$integrated_commits_json" | jq 'length')" -gt 0 ]] || return 1
  printf '%s\n' "$integrated_commits_json" | jq -e --arg head "$branch_head" 'index($head) != null' > /dev/null || return 1
  _RUN_INTEGRATION_BRANCH_OWNED_SHA="$branch_head"
}

_run_finalization_state() {
  local run_id="$1" summary_file run_file

  summary_file="$(_run_summary_file_for_id "$run_id")"
  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  if [[ -f "$summary_file" ]]; then
    jq -e 'type == "object"' "$summary_file" > /dev/null 2>&1 || { printf 'unknown\n'; return 0; }
    jq -r '
      if has("backlog_complete") and (.backlog_complete | type) == "boolean" then
        if .backlog_complete then "finalized" else "unfinished" end
      elif (.status | type) == "string" then
        .status as $status
        | if $status == "completed" then "finalized"
        elif (["active","blocked","partial_failure","failed"] | index($status)) != null then "unfinished"
        else "unknown" end
      else "unknown" end
    ' "$summary_file"
    return 0
  fi
  if [[ -f "$run_file" ]] && jq -e 'type == "object"' "$run_file" > /dev/null 2>&1; then
    printf 'unfinished\n'
  else
    printf 'unknown\n'
  fi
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
  local expected_sha=''

  if [[ -d "$worktree" ]]; then
    expected_sha="$(git -C "$worktree" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)"
  fi

  _delete_worktree_directory "$worktree"

  if [[ "$keep_branch" != 'true' && -n "$expected_sha" ]]; then
    _delete_branch_if_allowed "$branch" "$expected_sha"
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
  local result_file="$1" run_id="${2:-}" keep_implementation="${3:-false}"
  local worktree branch canonical role

  [[ -f "$result_file" ]] || return 0
  [[ "$run_id" =~ ^[0-9]+$ ]] || return 0
  canonical="$(_canonical_run_integration_worktree_path "$run_id")" || return 1
  while IFS=$'\t' read -r role worktree branch; do
    [[ -n "$worktree" ]] || continue
    [[ "$role" != 'implementation' || "$keep_implementation" != 'true' ]] || continue
    [[ "$(_path_identity_abs "$worktree")" != "$(_path_identity_abs "$canonical")" ]] || continue
    _path_within_dir "$worktree" "$(_orchestrator_worktrees_root)/$run_id" || continue
    if [[ -z "$branch" ]]; then
      branch="$(_worktree_branch_from_path "$worktree" 2>/dev/null || true)"
    fi
    _worktree_matches_assignment "$run_id" "$worktree" "$branch" || continue
    _cleanup_worktree_branch_pair "$worktree" "$branch" 'false' "$run_id" 'worker'
  done < <(_jq_text '
    [
      {role:"implementation", worktree:(.worktree // ""), branch:(.branch // "")},
      {role:"verification", worktree:(.evidence.independent_verify_checkout.worktree // ""), branch:(.evidence.independent_verify_checkout.branch // "")},
      {role:"proof", worktree:(.evidence.independent_verify_checkout.proof_worktree // ""), branch:(.evidence.independent_verify_checkout.proof_branch // "")}
    ]
    | map(select(.worktree != ""))
    | unique_by(.worktree)
    | .[]
    | [.role, .worktree, .branch]
    | @tsv
  ' "$result_file" 2>/dev/null)
}

_cleanup_worker_result_unless_continuing() {
  local result_file="$1" run_id="$2" next_step

  next_step="$(_jq_text '.recommended_next_step // empty' "$result_file" 2>/dev/null || true)"
  case "$next_step" in
    retry_continue|await_approval|await_target_runtime|await_bootstrap|await_runtime)
      _cleanup_worker_result_git_state "$result_file" "$run_id" 'true'
      return 0
      ;;
  esac
  _cleanup_worker_result_git_state "$result_file" "$run_id"
}

_run_integration_branch_for_id() {
  local run_id="$1" run_file summary_file run_branch='' summary_branch=''

  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  summary_file="$(_orchestrator_runs_root)/$run_id/summary.json"
  if [[ -f "$run_file" ]]; then
    run_branch="$(jq -r '.integration_branch // empty' "$run_file")"
  fi
  if [[ -f "$summary_file" ]]; then
    summary_branch="$(jq -r '.integration_branch // empty' "$summary_file")"
  fi
  if [[ -n "$run_branch" && -n "$summary_branch" && "$run_branch" != "$summary_branch" ]]; then
    _error "Run $run_id records conflicting integration branches in run.json and summary.json."
  fi
  printf '%s\n' "${run_branch:-$summary_branch}"
}

_cleanup_finalized_integration_git_state() {
  local run_id="$1" keep_branch="$2"
  local branch canonical assigned branch_head

  branch="$(_run_integration_branch_for_id "$run_id")"
  canonical="$(_canonical_run_integration_worktree_path "$run_id")" \
    || _error "Refusing to clean an unsafe canonical integration path for run $run_id."
  assigned="$(_worktree_path_for_branch "$branch" 2>/dev/null || true)"
  if [[ -n "$assigned" ]]; then
    branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$branch^{commit}" 2>/dev/null || true)"
    [[ -n "$branch_head" ]] \
      || _error "Refusing to clean run $run_id because its integration branch head could not be proven."
    _canonical_integration_worktree_is_valid "$run_id" "$branch" "$branch_head" "$assigned" \
      || _error "Refusing to clean run $run_id because its integration worktree was not the canonical run-owned checkout. ${CANONICAL_INTEGRATION_WORKTREE_ERROR:-}"
    _cleanup_worktree_branch_pair "$canonical" "$branch" "$keep_branch" "$run_id" 'integration'
  elif [[ -e "$canonical" || -L "$canonical" ]]; then
    _error "Refusing to clean run $run_id because its canonical integration path exists without a proven Git assignment."
  elif [[ "$keep_branch" != 'true' ]]; then
    branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$branch^{commit}" 2>/dev/null || true)"
    [[ -n "$branch_head" ]] \
      || _error "Refusing to clean run $run_id because its integration branch head could not be proven."
    _delete_branch_if_allowed "$branch" "$branch_head"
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

_prepare_isolated_agent_repository() {
  local source_repo="$1" commit_sha="$2" dir="$3" branch="$4"
  local fetched_sha source_name source_email output empty_template

  [[ -d "$source_repo" ]] || _error "Agent repository source does not exist: $source_repo"
  [[ "$commit_sha" =~ ^[0-9a-fA-F]{40,64}$ ]] || _error "Agent repository source commit is invalid: $commit_sha"
  git check-ref-format --branch "$branch" > /dev/null 2>&1 || _error "Agent repository branch is invalid: $branch"
  _path_within_dir "$dir" "$(_orchestrator_worktrees_root)" \
    || _error "Refusing to prepare an agent repository outside g8ldfish worktrees: $dir"
  git -C "$source_repo" cat-file -e "$commit_sha^{commit}" 2>/dev/null \
    || _error "Agent repository source commit '$commit_sha' is unavailable."

  if [[ -e "$dir" || -L "$dir" ]]; then
    _delete_worktree_directory "$dir"
  fi
  mkdir -p "$dir"
  empty_template="$dir/.git-template-empty"
  mkdir -p "$empty_template"
  git -C "$dir" init -q --template="$empty_template"
  rmdir "$empty_template"
  source_name="$(git -C "$source_repo" config user.name 2>/dev/null || true)"
  source_email="$(git -C "$source_repo" config user.email 2>/dev/null || true)"
  git -C "$dir" config user.name "${source_name:-g8ldfish}"
  git -C "$dir" config user.email "${source_email:-g8ldfish@local.invalid}"
  if ! output="$(git -C "$dir" -c protocol.file.allow=always fetch --quiet --depth=1 --no-tags "$source_repo" "$commit_sha" 2>&1)"; then
    _delete_worktree_directory "$dir"
    _error "Could not prepare isolated agent repository from commit '$commit_sha': $output"
  fi
  fetched_sha="$(git -C "$dir" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null || true)"
  if [[ "$fetched_sha" != "$commit_sha" ]] \
    || ! git -C "$dir" checkout -q -b "$branch" "$commit_sha" \
    || [[ -n "$(git -C "$dir" remote 2>/dev/null)" ]] \
    || [[ -e "$dir/.git/objects/info/alternates" ]]; then
    _delete_worktree_directory "$dir"
    _error "Isolated agent repository did not resolve to the authorized commit '$commit_sha'."
  fi
  rm -f "$dir/.git/FETCH_HEAD" "$dir/.git/ORIG_HEAD"
}

_prepare_worker_worktree() {
  local run_id="$1" ticket_id="$2" title="$3" base_sha="$4" attempt="${5:-1}"
  local slug safe_ticket_id suffix branch dir source_repo
  slug="$(_ticket_slug "$title")"
  safe_ticket_id="$(_ticket_require_safe_id "$ticket_id")"
  suffix=''
  if [[ "$attempt" -gt 1 ]]; then
    suffix="-r${attempt}"
  fi
  branch="worker/${safe_ticket_id}-${slug}${suffix}"
  dir="$(_orchestrator_worktrees_root)/$run_id/${safe_ticket_id}-${slug}${suffix}"
  source_repo="${INTEGRATION_DIR:-$PROJECT_ROOT}"
  _prepare_isolated_agent_repository "$source_repo" "$base_sha" "$dir" "$branch"
  printf '%s\n%s\n' "$branch" "$dir"
}

_prepare_verifier_worktree() {
  local run_id="$1" ticket_id="$2" title="$3" commit_sha="$4" attempt="${5:-1}" purpose="${6:-verify}" source_repo="${7:-}"
  local slug safe_ticket_id suffix branch dir
  slug="$(_ticket_slug "$title")"
  safe_ticket_id="$(_ticket_require_safe_id "$ticket_id")"
  suffix="-${purpose}"
  if [[ "$attempt" -gt 1 ]]; then
    suffix="${suffix}-r${attempt}"
  fi
  branch="worker/${safe_ticket_id}-${slug}${suffix}"
  dir="$(_orchestrator_worktrees_root)/$run_id/${safe_ticket_id}-${slug}${suffix}"
  [[ -n "$source_repo" ]] || source_repo="${INTEGRATION_DIR:-$PROJECT_ROOT}"
  _prepare_isolated_agent_repository "$source_repo" "$commit_sha" "$dir" "$branch"
  printf '%s\n%s\n' "$branch" "$dir"
}

_final_review_checkout_path() {
  local run_id="$1" attempt="$2"
  [[ "$run_id" =~ ^[0-9]+$ && "$attempt" =~ ^[1-9][0-9]*$ ]] || return 1
  printf '%s/%s/final-review-attempt-%s\n' "$(_orchestrator_worktrees_root)" "$run_id" "$attempt"
}

_final_review_git() {
  local isolated_home="$1" git_exec_dir git_binary
  shift

  mkdir -p "$isolated_home" || return 1
  git_exec_dir="$(git --exec-path 2>/dev/null)" || return 1
  git_binary="$git_exec_dir/git"
  [[ -x "$git_binary" ]] || return 1
  env -i \
    PATH="$PATH" \
    SYSTEMROOT="${SYSTEMROOT:-}" \
    WINDIR="${WINDIR:-${SYSTEMROOT:-}}" \
    TMPDIR="${TMPDIR:-${TEMP:-/tmp}}" \
    TMP="${TMP:-${TEMP:-/tmp}}" \
    TEMP="${TEMP:-${TMPDIR:-/tmp}}" \
    HOME="$isolated_home" \
    USERPROFILE="$isolated_home" \
    XDG_CONFIG_HOME="$isolated_home/xdg" \
    GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_SYSTEM=/dev/null \
    GIT_CONFIG_GLOBAL=/dev/null \
    LC_ALL=C \
    "$git_binary" \
      -c core.hooksPath=/dev/null \
      -c init.templateDir= \
      -c core.attributesFile=/dev/null \
      "$@"
}

_final_review_tree_is_checkout_safe() {
  local commit_sha="$1" temp_base temp_dir tree_file record metadata tree_mode object_type path rc=0

  temp_base="${TMPDIR:-${TEMP:-/tmp}}"
  temp_dir="$(mktemp -d "$temp_base/g8ldfish-final-review-tree-check.XXXXXX" 2>/dev/null)" || return 1
  tree_file="$temp_dir/tree"
  git -C "$PROJECT_ROOT" ls-tree -r -z --full-tree "$commit_sha" > "$tree_file" 2>/dev/null || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    while IFS= read -r -d '' record; do
      [[ "$record" == *$'\t'* ]] || { rc=1; break; }
      metadata="${record%%$'\t'*}"
      path="${record#*$'\t'}"
      IFS=' ' read -r tree_mode object_type _ <<< "$metadata"
      if [[ "$tree_mode" == '120000' || "$tree_mode" == '160000' || "$object_type" != 'blob' ]]; then
        printf 'Final review cannot inspect tracked symbolic links or gitlinks safely: %s\n' "$path" >&2
        rc=1
        break
      fi
    done < "$tree_file"
  fi
  rm -rf "$temp_dir"
  [[ "$rc" -eq 0 ]]
}

# Final review receives a standalone clone rather than a linked Git worktree.
# Commits and ref updates in the review checkout therefore cannot move the
# authoritative integration branch or expose other project worktree paths.
_prepare_final_review_checkout() {
  local run_id="$1" attempt="$2" commit_sha="$3"
  local dir parent resolved_commit actual_head actual_root git_dir common_dir git_env_root

  dir="$(_final_review_checkout_path "$run_id" "$attempt")" || {
    printf 'Final review checkout selector was invalid.\n' >&2
    return 1
  }
  parent="$(dirname "$dir")"
  if _path_has_symlink_component_below_project "$dir"; then
    printf 'Final review checkout path was outside the project or crossed a symbolic link.\n' >&2
    return 1
  fi
  if [[ -e "$dir" || -L "$dir" ]]; then
    printf 'Final review checkout path already existed.\n' >&2
    return 1
  fi
  mkdir -p "$parent" 2>/dev/null || {
    printf 'Final review checkout parent could not be created.\n' >&2
    return 1
  }
  if _path_has_symlink_component_below_project "$dir"; then
    printf 'Final review checkout parent changed during preparation.\n' >&2
    return 1
  fi
  resolved_commit="$(git -C "$PROJECT_ROOT" rev-parse --verify "${commit_sha}^{commit}" 2>/dev/null)" || {
    printf 'Final review commit could not be resolved.\n' >&2
    return 1
  }
  if [[ "$resolved_commit" != "$commit_sha" ]]; then
    printf 'Final review commit did not resolve to the requested revision.\n' >&2
    return 1
  fi
  _final_review_tree_is_checkout_safe "$resolved_commit" || return 1

  git_env_root="$(mktemp -d "${TMPDIR:-${TEMP:-/tmp}}/g8ldfish-final-review-git.XXXXXX" 2>/dev/null)" || {
    printf 'Final review isolated Git environment could not be created.\n' >&2
    return 1
  }

  if ! _final_review_git "$git_env_root/home" clone --quiet --local --no-hardlinks --no-checkout -- "$PROJECT_ROOT" "$dir" >/dev/null 2>&1; then
    [[ ! -L "$dir" ]] && rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review standalone clone could not be created.\n' >&2
    return 1
  fi
  if ! _final_review_git "$git_env_root/home" -C "$dir" remote remove origin >/dev/null 2>&1 \
    || ! _final_review_git "$git_env_root/home" -C "$dir" checkout --quiet --detach "$resolved_commit"; then
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review standalone clone could not detach at the requested revision.\n' >&2
    return 1
  fi

  actual_head="$(_final_review_git "$git_env_root/home" -C "$dir" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" || {
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout HEAD could not be read after cloning.\n' >&2
    return 1
  }
  actual_root="$(_final_review_git "$git_env_root/home" -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || {
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout root could not be read after cloning.\n' >&2
    return 1
  }
  git_dir="$(_final_review_git "$git_env_root/home" -C "$dir" rev-parse --git-dir 2>/dev/null)" || {
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout Git directory could not be read after cloning.\n' >&2
    return 1
  }
  common_dir="$(_final_review_git "$git_env_root/home" -C "$dir" rev-parse --git-common-dir 2>/dev/null)" || {
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout common Git directory could not be read after cloning.\n' >&2
    return 1
  }
  if [[ "$actual_head" != "$resolved_commit" ]]; then
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout HEAD changed during preparation.\n' >&2
    return 1
  fi
  if [[ ! "$actual_root" -ef "$dir" ]]; then
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout root did not match its isolated destination.\n' >&2
    return 1
  fi
  if [[ ! -d "$dir/.git" || -L "$dir/.git" || "$git_dir" != '.git' || "$common_dir" != '.git' ]]; then
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout shared Git metadata with another worktree.\n' >&2
    return 1
  fi
  if [[ -n "$(_final_review_git "$git_env_root/home" -C "$dir" status --porcelain --untracked-files=all --ignored=matching 2>/dev/null)" ]]; then
    rm -rf "$dir" 2>/dev/null
    rm -rf "$git_env_root"
    printf 'Final review checkout was not clean immediately after cloning.\n' >&2
    return 1
  fi
  rm -rf "$git_env_root"

  printf '%s\n' "$dir"
}

_final_review_tracked_checkout_fingerprint() {
  local checkout="$1" expected_head="$2" temp_base temp_dir tree_file records_file
  local record metadata path tree_mode object_type expected_oid actual_path actual_mode actual_oid fingerprint rc=0

  temp_base="${TMPDIR:-${TEMP:-/tmp}}"
  if _path_within_dir "$temp_base" "$checkout" 2>/dev/null; then
    temp_base='/tmp'
  fi
  temp_dir="$(mktemp -d "$temp_base/g8ldfish-final-review-tree.XXXXXX" 2>/dev/null)" || return 1
  tree_file="$temp_dir/tree"
  records_file="$temp_dir/records"
  git -C "$checkout" ls-tree -r -z --full-tree "$expected_head" > "$tree_file" 2>/dev/null || rc=$?
  : > "$records_file"

  if [[ "$rc" -eq 0 ]]; then
    while IFS= read -r -d '' record; do
      [[ "$record" == *$'\t'* ]] || { rc=1; break; }
      metadata="${record%%$'\t'*}"
      path="${record#*$'\t'}"
      IFS=' ' read -r tree_mode object_type expected_oid <<< "$metadata"
      [[ -n "$path" && "$path" != /* && "$path" != '..' && "$path" != ../* && "$path" != */../* ]] || { rc=1; break; }
      actual_path="$checkout/$path"
      actual_mode='absent'
      actual_oid=''

      case "$tree_mode:$object_type" in
        100*:blob)
          [[ -f "$actual_path" && ! -L "$actual_path" ]] || { rc=1; break; }
          actual_oid="$(git hash-object --no-filters -- "$actual_path")" || { rc=1; break; }
          actual_mode="$(_path_mode_bits "$actual_path")" || { rc=1; break; }
          ;;
        *)
          rc=1
          break
          ;;
      esac
      # The trusted tree supplies path, type, mode, and blob identity. Record the
      # checkout's raw bytes separately because checkout filters such as
      # core.autocrlf may legitimately differ from the committed blob bytes.
      # Comparing this combined baseline after review still detects mutations
      # hidden from the index (for example, skip-worktree changes).
      printf '%s\0%s\0%s\0%s\0%s\0%s\0' "$path" "$tree_mode" "$object_type" "$expected_oid" "$actual_mode" "$actual_oid" >> "$records_file" || { rc=1; break; }
    done < "$tree_file"
  fi
  if [[ "$rc" -eq 0 ]]; then
    fingerprint="$(git hash-object --stdin < "$records_file")" || rc=$?
  fi
  rm -rf "$temp_dir"
  [[ "$rc" -eq 0 && -n "${fingerprint:-}" ]] || return 1
  printf '%s\n' "$fingerprint"
}

_final_review_checkout_integrity_error() {
  local checkout="$1" expected_head="$2" expected_metadata_fingerprint="${3:-}" expected_tracked_fingerprint="${4:-}" expected_filesystem_fingerprint="${5:-}"
  local actual_head status_output topology_error metadata_fingerprint tracked_fingerprint filesystem_fingerprint

  topology_error="$(_final_review_checkout_topology_error "$checkout")"
  if [[ -n "$topology_error" ]]; then
    printf '%s' "$topology_error"
    return 0
  fi
  metadata_fingerprint="$(_final_review_checkout_metadata_fingerprint "$checkout" 2>/dev/null || true)"
  if [[ -z "$expected_metadata_fingerprint" || -z "$metadata_fingerprint" || "$metadata_fingerprint" != "$expected_metadata_fingerprint" ]]; then
    printf 'Final reviewer changed or obscured standalone checkout Git metadata.'
    return 0
  fi

  actual_head="$(git -C "$checkout" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" || {
    printf 'Final review checkout HEAD could not be read.'
    return 0
  }
  if [[ "$actual_head" != "$expected_head" ]]; then
    printf 'Final reviewer committed or checked out a different revision.'
    return 0
  fi
  tracked_fingerprint="$(_final_review_tracked_checkout_fingerprint "$checkout" "$expected_head" 2>/dev/null || true)"
  if [[ -z "$expected_tracked_fingerprint" || -z "$tracked_fingerprint" || "$tracked_fingerprint" != "$expected_tracked_fingerprint" ]]; then
    printf 'Final reviewer changed tracked checkout bytes, paths, or modes relative to the reviewed commit.'
    return 0
  fi
  filesystem_fingerprint="$(_filesystem_boundary_fingerprint "$checkout" "$checkout/.git" 2>/dev/null || true)"
  if [[ -z "$expected_filesystem_fingerprint" || -z "$filesystem_fingerprint" || "$filesystem_fingerprint" != "$expected_filesystem_fingerprint" ]]; then
    printf 'Final reviewer changed standalone checkout filesystem state.'
    return 0
  fi
  status_output="$(git -C "$checkout" status --porcelain --untracked-files=all --ignored=matching 2>/dev/null)" || {
    printf 'Final review checkout inventory could not be inspected.'
    return 0
  }
  if [[ -n "$status_output" ]]; then
    printf 'Final reviewer created tracked, staged, untracked, or ignored worktree state.'
    return 0
  fi
  printf ''
}

_final_review_checkout_topology_error() {
  local checkout="$1" actual_root git_dir common_dir inside bare worktree_output worktree_count worktree_path

  [[ -d "$checkout" && ! -L "$checkout" && -d "$checkout/.git" && ! -L "$checkout/.git" ]] || {
    printf 'Final review checkout or its private Git directory was replaced.'
    return 0
  }
  _path_has_symlink_component_below_project "$checkout" && {
    printf 'Final review checkout path crossed a symbolic link.'
    return 0
  }
  actual_root="$(git -C "$checkout" rev-parse --show-toplevel 2>/dev/null)" || {
    printf 'Final review checkout root could not be read.'
    return 0
  }
  git_dir="$(git -C "$checkout" rev-parse --absolute-git-dir 2>/dev/null)" || {
    printf 'Final review checkout Git directory could not be read.'
    return 0
  }
  common_dir="$(git -C "$checkout" rev-parse --git-common-dir 2>/dev/null)" || {
    printf 'Final review checkout common Git directory could not be read.'
    return 0
  }
  [[ "$common_dir" == /* ]] || common_dir="$checkout/$common_dir"
  inside="$(git -C "$checkout" rev-parse --is-inside-work-tree 2>/dev/null)" || inside='false'
  bare="$(git -C "$checkout" rev-parse --is-bare-repository 2>/dev/null)" || bare='true'
  if [[ "$(_path_identity_abs "$actual_root")" != "$(_path_identity_abs "$checkout")" \
    || "$(_path_identity_abs "$git_dir")" != "$(_path_identity_abs "$checkout/.git")" \
    || "$(_path_identity_abs "$common_dir")" != "$(_path_identity_abs "$checkout/.git")" \
    || "$inside" != 'true' || "$bare" != 'false' ]]; then
    printf 'Final review checkout no longer had standalone repository topology.'
    return 0
  fi
  if git -C "$checkout" symbolic-ref -q HEAD >/dev/null 2>&1; then
    printf 'Final reviewer attached the checkout to a branch.'
    return 0
  fi
  worktree_output="$(git -C "$checkout" worktree list --porcelain 2>/dev/null)" || {
    printf 'Final review checkout worktree topology could not be read.'
    return 0
  }
  worktree_count="$(printf '%s\n' "$worktree_output" | awk '$1 == "worktree" { count++ } END { print count + 0 }')"
  worktree_path="$(printf '%s\n' "$worktree_output" | awk '$1 == "worktree" { sub(/^worktree /, ""); print; exit }')"
  if [[ "$worktree_count" != '1' || "$(_path_identity_abs "$worktree_path")" != "$(_path_identity_abs "$checkout")" ]]; then
    printf 'Final reviewer changed standalone checkout worktree topology.'
    return 0
  fi
  printf ''
}

_final_review_checkout_metadata_fingerprint() {
  local checkout="$1" topology_error git_files_fingerprint

  topology_error="$(_final_review_checkout_topology_error "$checkout")"
  [[ -z "$topology_error" ]] || return 1
  git_files_fingerprint="$(_filesystem_boundary_fingerprint "$checkout/.git" "$checkout/.git/index")" || return 1
  {
    printf 'git-files\0%s\0' "$git_files_fingerprint"
    printf 'head\0'
    git -C "$checkout" rev-parse --verify 'HEAD^{commit}' || return 1
    printf 'refs\0'
    git -C "$checkout" for-each-ref --format='%(refname)%00%(objectname)' || return 1
    printf 'config\0'
    git -C "$checkout" config --local --null --list || return 1
    printf 'worktrees\0'
    git -C "$checkout" worktree list --porcelain || return 1
    printf 'remotes\0'
    git -C "$checkout" remote || return 1
    printf 'shallow\0'
    git -C "$checkout" rev-parse --is-shallow-repository || return 1
  } | git hash-object --stdin
}

_remove_final_review_checkout() {
  local run_id="$1" attempt="$2" checkout="$3" expected

  expected="$(_final_review_checkout_path "$run_id" "$attempt")" || return 1
  [[ "$(_path_identity_abs "$checkout")" == "$(_path_identity_abs "$expected")" ]] || return 1
  _path_has_symlink_component_below_project "$checkout" && return 1
  [[ ! -L "$checkout" ]] || return 1
  rm -rf "$checkout" >/dev/null 2>&1 || return 1
  [[ ! -e "$checkout" && ! -L "$checkout" ]]
}

# ── Commit And Integration ────────────────────────────────────────────────────
_commit_worker_changes() {
  local worktree="$1" ticket_id="$2" title="$3" allow_empty="${4:-false}"
  local add_output status_output
  if ! status_output="$(git -C "$worktree" status --short)"; then
    printf 'Could not inspect worker worktree status.\n' >&2
    return 1
  fi
  if [[ -z "$status_output" ]]; then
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

# A worker may commit its own changes before returning. Finalization therefore
# validates branch lineage and returns the existing descendant HEAD instead of
# treating a clean worktree as proof that the integration base already suffices.
# Return 2 only for an unchanged exact base and 3 for unsafe worker history.
_finalize_worker_commit_sha() {
  local worktree="$1" ticket_id="$2" title="$3" base_sha="$4" allow_empty="${5:-false}"
  local head_sha base_tree head_tree merge_commits status_output

  base_sha="$(git -C "$worktree" rev-parse --verify "${base_sha}^{commit}" 2>/dev/null)" || {
    printf 'Worker ticket #%s has an unavailable assigned base commit.\n' "$ticket_id" >&2
    return 3
  }
  head_sha="$(git -C "$worktree" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" || {
    printf 'Worker ticket #%s has no readable HEAD commit.\n' "$ticket_id" >&2
    return 3
  }
  git -C "$worktree" merge-base --is-ancestor "$base_sha" "$head_sha" >/dev/null 2>&1 || {
    printf 'Worker ticket #%s HEAD does not descend from its assigned base.\n' "$ticket_id" >&2
    return 3
  }
  merge_commits="$(git -C "$worktree" rev-list --min-parents=2 "${base_sha}..${head_sha}" 2>/dev/null)" || return 1
  if [[ -n "$merge_commits" ]]; then
    printf 'Worker ticket #%s created merge history that cannot be replayed safely.\n' "$ticket_id" >&2
    return 3
  fi

  if ! status_output="$(git -C "$worktree" status --short)"; then
    printf 'Could not inspect worker worktree status.\n' >&2
    return 1
  fi
  if [[ -n "$status_output" ]]; then
    _commit_worker_changes "$worktree" "$ticket_id" "$title" 'false' || return 1
  elif [[ "$head_sha" == "$base_sha" ]]; then
    if [[ "$allow_empty" != 'true' ]]; then
      return 2
    fi
    _commit_worker_changes "$worktree" "$ticket_id" "$title" 'true' || return 1
  fi

  head_sha="$(git -C "$worktree" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" || return 1
  git -C "$worktree" merge-base --is-ancestor "$base_sha" "$head_sha" >/dev/null 2>&1 || {
    printf 'Worker ticket #%s finalized HEAD does not descend from its assigned base.\n' "$ticket_id" >&2
    return 3
  }
  merge_commits="$(git -C "$worktree" rev-list --min-parents=2 "${base_sha}..${head_sha}" 2>/dev/null)" || return 1
  if [[ -n "$merge_commits" ]]; then
    printf 'Worker ticket #%s finalized merge history cannot be replayed safely.\n' "$ticket_id" >&2
    return 3
  fi
  [[ "$head_sha" != "$base_sha" ]] || return 2

  if [[ "$allow_empty" != 'true' ]]; then
    base_tree="$(git -C "$worktree" rev-parse "${base_sha}^{tree}" 2>/dev/null)" || return 1
    head_tree="$(git -C "$worktree" rev-parse "${head_sha}^{tree}" 2>/dev/null)" || return 1
    if [[ "$head_tree" == "$base_tree" ]]; then
      printf 'Worker ticket #%s created commits with no net tree change from its assigned base.\n' "$ticket_id" >&2
      return 3
    fi
  fi

  printf '%s\n' "$head_sha"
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

_remove_integration_candidate_worktree() {
  local repo="$1" candidate_worktree="$2"
  [[ -n "$candidate_worktree" ]] || return 0
  _abort_in_progress_git_operation "$candidate_worktree"
  git -C "$repo" worktree remove --force "$candidate_worktree" > /dev/null 2>&1 || true
  rm -rf "$candidate_worktree"
  git -C "$repo" worktree prune > /dev/null 2>&1 || true
}

_worker_integration_transaction_file() {
  local run_dir="$1" ticket_id="$2" attempt="$3"
  printf '%s/tmp/integration-transactions/%s.attempt-%s.json\n' "$run_dir" "$ticket_id" "$attempt"
}

_import_agent_commit() {
  local integration_worktree="$1" agent_worktree="$2" commit_sha="$3" run_id="$4" branch="$5"
  local fetched_sha

  [[ -n "$run_id" && -n "$agent_worktree" && -n "$branch" ]] || return 1
  _path_within_dir "$agent_worktree" "$(_orchestrator_worktrees_root)/$run_id" || return 1
  _worktree_matches_assignment "$run_id" "$agent_worktree" "$branch" || return 1
  [[ "$(git -C "$agent_worktree" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)" == "$commit_sha" ]] || return 1
  if git -C "$integration_worktree" cat-file -e "$commit_sha^{commit}" 2>/dev/null; then
    return 0
  fi
  git -C "$integration_worktree" -c protocol.file.allow=always fetch --quiet --no-tags "$agent_worktree" "$commit_sha" || return 1
  fetched_sha="$(git -C "$integration_worktree" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null || true)"
  [[ "$fetched_sha" == "$commit_sha" ]]
}

_integrate_worker_commit() {
  local worktree="$1" commit_sha="$2" expected_base_sha="$3" transaction_file="${4:-}"
  local transaction_run_id="${5:-}" transaction_ticket_id="${6:-}" transaction_attempt="${7:-}" transaction_worker_branch="${8:-}" transaction_worker_worktree="${9:-}"
  local candidate_worktree candidate_head merge_commits replay_output replay_commit pre_integration_sha transaction_tmp
  local replay_commits=()

  # The integration worktree is g8ldfish-owned. Advisory agents and verification
  # helpers must not leave it dirty or mid-operation, but reset here as the
  # final safety boundary before cherry-picking a worker commit.
  _abort_in_progress_git_operation "$worktree"
  git -C "$worktree" reset --hard HEAD > /dev/null 2>&1 || return $?
  git -C "$worktree" clean -fd > /dev/null 2>&1 || return $?
  pre_integration_sha="$(git -C "$worktree" rev-parse HEAD 2>/dev/null)" || return 1

  expected_base_sha="$(git -C "$worktree" rev-parse --verify "${expected_base_sha}^{commit}" 2>/dev/null)" || return 1
  if [[ -n "$transaction_run_id" || -n "$transaction_worker_branch" || -n "$transaction_worker_worktree" ]]; then
    _import_agent_commit "$worktree" "$transaction_worker_worktree" "$commit_sha" "$transaction_run_id" "$transaction_worker_branch" || return 1
  elif ! git -C "$worktree" cat-file -e "${commit_sha}^{commit}" 2>/dev/null; then
    return 1
  fi
  commit_sha="$(git -C "$worktree" rev-parse --verify "${commit_sha}^{commit}" 2>/dev/null)" || return 1
  git -C "$worktree" merge-base --is-ancestor "$expected_base_sha" HEAD >/dev/null 2>&1 || return 1
  git -C "$worktree" merge-base --is-ancestor "$expected_base_sha" "$commit_sha" >/dev/null 2>&1 || return 1
  merge_commits="$(git -C "$worktree" rev-list --min-parents=2 "${expected_base_sha}..${commit_sha}" 2>/dev/null)" || return 1
  [[ -z "$merge_commits" ]] || return 1
  replay_output="$(git -C "$worktree" rev-list --reverse "${expected_base_sha}..${commit_sha}" 2>/dev/null)" || return 1
  [[ -n "$replay_output" ]] || return 1
  mapfile -t replay_commits <<< "$replay_output"

  candidate_worktree="${worktree}.candidate.$$.$RANDOM"
  rm -rf "$candidate_worktree"
  git -C "$worktree" worktree add --detach "$candidate_worktree" HEAD > /dev/null 2>&1 || return 1
  for replay_commit in "${replay_commits[@]}"; do
    if _commit_is_empty "$candidate_worktree" "$replay_commit"; then
      if ! git -C "$candidate_worktree" cherry-pick --allow-empty -x "$replay_commit" > /dev/null 2>&1; then
        _remove_integration_candidate_worktree "$worktree" "$candidate_worktree"
        return 1
      fi
    elif ! git -C "$candidate_worktree" cherry-pick -x "$replay_commit" > /dev/null 2>&1; then
      _remove_integration_candidate_worktree "$worktree" "$candidate_worktree"
      return 1
    fi
  done

  candidate_head="$(git -C "$candidate_worktree" rev-parse HEAD 2>/dev/null)" || {
    _remove_integration_candidate_worktree "$worktree" "$candidate_worktree"
    return 1
  }
  if [[ -n "$transaction_file" ]]; then
    mkdir -p "$(dirname "$transaction_file")"
    transaction_tmp="$transaction_file.tmp.$$"
    jq -n \
      --arg status 'prepared' \
      --arg pre_integration_sha "$pre_integration_sha" \
      --arg candidate_sha "$candidate_head" \
      --arg worker_commit_sha "$commit_sha" \
      --arg assigned_base_sha "$expected_base_sha" \
      --arg run_id "$transaction_run_id" \
      --arg ticket_id "$transaction_ticket_id" \
      --arg attempt "$transaction_attempt" \
      --arg worker_branch "$transaction_worker_branch" \
      --arg worker_worktree "$transaction_worker_worktree" \
      '{
        status:$status,
        run_id:$run_id,
        ticket_id:$ticket_id,
        attempt:(if ($attempt | test("^[0-9]+$")) then ($attempt | tonumber) else null end),
        worker_branch:$worker_branch,
        worker_worktree:$worker_worktree,
        pre_integration_sha:$pre_integration_sha,
        candidate_sha:$candidate_sha,
        worker_commit_sha:$worker_commit_sha,
        assigned_base_sha:$assigned_base_sha
      }' > "$transaction_tmp"
    mv "$transaction_tmp" "$transaction_file"
  fi
  if ! git -C "$worktree" reset --hard "$candidate_head" > /dev/null 2>&1; then
    _remove_integration_candidate_worktree "$worktree" "$candidate_worktree"
    return 1
  fi
  if [[ -n "$transaction_file" ]]; then
    transaction_tmp="$transaction_file.tmp.$$"
    jq '.status = "published"' "$transaction_file" > "$transaction_tmp"
    mv "$transaction_tmp" "$transaction_file"
  fi
  _remove_integration_candidate_worktree "$worktree" "$candidate_worktree"
}

_reset_integration_worktree() {
  local worktree="$1" ref="$2"

  _abort_in_progress_git_operation "$worktree"
  git -C "$worktree" reset --hard "$ref" > /dev/null 2>&1 || return $?
  git -C "$worktree" clean -fd > /dev/null 2>&1
}
