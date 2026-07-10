#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  export RUN_ID=430
  export RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
  mkdir -p "$RUN_DIR"
}

teardown() {
  teardown_test_repo
}

run_git_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    RUN_ID="$RUN_ID" \
    RUN_DIR="$RUN_DIR" \
    COMMAND="$command" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export RUN_ID RUN_DIR
      eval "$COMMAND"
    '
}

@test "_integration_branch_name uses G8LDFISH_BRANCH" {
  run_git_helper '
    _integration_branch_name "$RUN_ID"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "g8ldfish_430" ]
}

@test "_path_normalize_abs collapses relative segments without GNU realpath" {
  run_git_helper '
    cd "$PROJECT_ROOT"
    expected="$(_path_normalize_abs "$PROJECT_ROOT/app.txt")"
    printf "relative=%s\n" "$(_path_normalize_abs "./nested/../app.txt")"
    printf "absolute=%s\n" "$(_path_normalize_abs "$PROJECT_ROOT/../$(basename "$PROJECT_ROOT")/./app.txt")"
    printf "expected=%s\n" "$expected"
  '
  [ "$status" -eq 0 ]
  local expected
  expected="$(printf '%s\n' "$output" | awk -F= '$1 == "expected" { print $2 }')"
  [[ "$output" == *"relative=$expected"* ]]
  [[ "$output" == *"absolute=$expected"* ]]
}

@test "_path_relative_to computes portable relative paths" {
  run_git_helper '
    mkdir -p "$PROJECT_ROOT/a/b" "$PROJECT_ROOT/a/c/d"
    printf "sibling=%s\n" "$(_path_relative_to "$PROJECT_ROOT/a/b" "$PROJECT_ROOT/a/c/d")"
    printf "same=%s\n" "$(_path_relative_to "$PROJECT_ROOT/a/b" "$PROJECT_ROOT/a/b")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"sibling=../c/d"* ]]
  [[ "$output" == *"same=."* ]]
}

@test "_path_within_dir handles normalized paths portably" {
  run_git_helper '
    mkdir -p "$TEST_ROOT/outside"
    if _path_within_dir "$PROJECT_ROOT/nested/../app.txt" "$PROJECT_ROOT"; then
      printf "inside=yes\n"
    fi
    if _path_within_dir "$TEST_ROOT/outside" "$PROJECT_ROOT"; then
      printf "outside=inside\n"
    else
      printf "outside=no\n"
    fi
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"inside=yes"* ]]
  [[ "$output" == *"outside=no"* ]]
}

@test "_prepare_worker_worktree creates relative linked-worktree metadata" {
  local head_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper "
    mapfile -t values < <(_prepare_worker_worktree \"$RUN_ID\" \"12\" \"State worker title\" \"$head_sha\")
    printf 'branch=%s\ndir=%s\n' \"\${values[0]}\" \"\${values[1]}\"
    cat \"\${values[1]}/.git\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"branch=worker/12-state-worker-title"* ]]
  [[ "$output" == *"/$RUN_ID/12-state-worker-title"* ]]
  [[ "$output" == *"gitdir: ../"* ]]
}

@test "_prepare_worker_worktree rejects path-unsafe ticket ids" {
  local head_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper "
    _prepare_worker_worktree \"$RUN_ID\" \"../bad\" \"Unsafe ticket\" \"$head_sha\"
  "
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unsafe ticket id for g8ldfish runtime paths"* ]]
}

@test "_prepare_integration_worktree creates a run-scoped branch from BASE_BRANCH" {
  local base_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse main)"

  run_git_helper '
    mapfile -t values < <(_prepare_integration_worktree "$RUN_ID")
    printf "branch=%s\n" "${values[0]}"
    printf "dir=%s\n" "${values[1]}"
    git -C "$PROJECT_ROOT" rev-parse "${values[0]}"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"branch=g8ldfish_430"* ]]
  [[ "$output" == *"/430/integration"* ]]
  [[ "$output" == *"$base_sha"* ]]
}

@test "_prepare_integration_worktree creates retry branches from the exact source commit" {
  local source_worktree="$TEST_ROOT/source-integration" source_sha
  git -C "$PROJECT_ROOT" worktree add -b g8ldfish_429 "$source_worktree" main > /dev/null
  printf 'integrated source work\n' > "$source_worktree/source.txt"
  git -C "$source_worktree" add source.txt
  git -C "$source_worktree" commit -m 'source integration' > /dev/null
  source_sha="$(git -C "$source_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null

  run_git_helper "
    export G8LDFISH_INTERNAL_RETRY_LAUNCH=true
    export G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT=$source_sha
    mapfile -t values < <(_prepare_integration_worktree \"\$RUN_ID\")
    printf 'branch=%s\\n' \"\${values[0]}\"
    git -C \"\${values[1]}\" rev-parse HEAD
    cat \"\${values[1]}/source.txt\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"branch=g8ldfish_430"* ]]
  [[ "$output" == *"$source_sha"* ]]
  [[ "$output" == *"integrated source work"* ]]
}

@test "_prepare_integration_worktree rejects an existing retry target branch" {
  local source_sha
  source_sha="$(git -C "$PROJECT_ROOT" rev-parse main)"
  git -C "$PROJECT_ROOT" branch g8ldfish_430 main

  run_git_helper "
    export G8LDFISH_INTERNAL_RETRY_LAUNCH=true
    export G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT=$source_sha
    _prepare_integration_worktree \"\$RUN_ID\"
  "
  [ "$status" -ne 0 ]
  [[ "$output" == *"Retry target branch 'g8ldfish_430' already exists"* ]]
}

@test "_prepare_integration_worktree explains checked-out integration branch conflicts" {
  run_git_helper '
    git -C "$PROJECT_ROOT" checkout -b g8ldfish_430 >/dev/null
    _prepare_integration_worktree "$RUN_ID"
  '
  [ "$status" -ne 0 ]
  [[ "$output" == *"Integration branch 'g8ldfish_430' is checked out in the main project worktree."* ]]
  [[ "$output" == *"Switch to 'main' or another non-integration branch"* ]]
}

@test "_archive_worktree_snapshot writes archive metadata and records the original branch" {
  run_git_helper '
    mapfile -t values < <(_prepare_integration_worktree "$RUN_ID")
    worktree="${values[1]}"
    _archive_worktree_snapshot "$worktree" "${values[0]}" "$RUN_ID" "integration"
    printf "branch=%s\n" "$(_archived_worktree_branch_from_path "$worktree")"
    if _worktree_snapshot_already_archived "$worktree"; then
      printf "archived=yes\n"
    fi
    if [[ -f "$worktree/.git.orchestrator-archived" ]]; then
      printf "gitfile=yes\n"
    fi
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"branch=g8ldfish_430"* ]]
  [[ "$output" == *"archived=yes"* ]]
  [[ "$output" == *"gitfile=yes"* ]]
}

@test "_cleanup_worktree_branch_pair deletes finalized worktrees and branches" {
  local head_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    git -C "$PROJECT_ROOT" worktree add -b worker/delete-me "$ORCHESTRATOR_ROOT/worktrees/delete-me" '"$head_sha"' >/dev/null
    _cleanup_worktree_branch_pair "$ORCHESTRATOR_ROOT/worktrees/delete-me" "worker/delete-me" "false" "$RUN_ID" "worker"
    if [[ ! -d "$ORCHESTRATOR_ROOT/worktrees/delete-me" ]]; then
      printf "worktree=deleted\n"
    fi
    if ! git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/worker/delete-me >/dev/null 2>&1; then
      printf "branch=deleted\n"
    fi
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"worktree=deleted"* ]]
  [[ "$output" == *"branch=deleted"* ]]
}

@test "_integrate_worker_commit replays stacked worker commits from the merge base" {
  local head_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    integration="$ORCHESTRATOR_ROOT/worktrees/integration-stack"
    worker="$ORCHESTRATOR_ROOT/worktrees/worker-stack"
    git -C "$PROJECT_ROOT" worktree add "$integration" '"$head_sha"' >/dev/null
    git -C "$PROJECT_ROOT" worktree add -b worker/stacked "$worker" '"$head_sha"' >/dev/null
    printf "first\n" > "$worker/stacked.txt"
    git -C "$worker" add stacked.txt
    git -C "$worker" commit -m "worker: first stacked commit" >/dev/null
    printf "second\n" >> "$worker/stacked.txt"
    git -C "$worker" add stacked.txt
    git -C "$worker" commit -m "worker: second stacked commit" >/dev/null
    commit_sha="$(git -C "$worker" rev-parse HEAD)"
    _integrate_worker_commit "$integration" "$commit_sha"
    printf "content=%s\n" "$(tr "\n" "," < "$integration/stacked.txt")"
    printf "commits=%s\n" "$(git -C "$integration" log --oneline --format=%s '"$head_sha"'..HEAD | wc -l | tr -d " ")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"content=first,second,"* ]]
  [[ "$output" == *"commits=2"* ]]
}

@test "_integrate_worker_commit recovers from stale cherry-pick state" {
  local head_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    integration="$ORCHESTRATOR_ROOT/worktrees/integration-stale-operation"
    conflict_worker="$ORCHESTRATOR_ROOT/worktrees/worker-conflict"
    recovered_worker="$ORCHESTRATOR_ROOT/worktrees/worker-recovered"
    git -C "$PROJECT_ROOT" worktree add "$integration" '"$head_sha"' >/dev/null
    git -C "$PROJECT_ROOT" worktree add -b worker/conflict "$conflict_worker" '"$head_sha"' >/dev/null

    printf "worker-conflict\n" > "$conflict_worker/app.txt"
    git -C "$conflict_worker" add app.txt
    git -C "$conflict_worker" commit -m "worker: conflicting change" >/dev/null
    conflict_commit="$(git -C "$conflict_worker" rev-parse HEAD)"

    printf "integration-conflict\n" > "$integration/app.txt"
    git -C "$integration" add app.txt
    git -C "$integration" commit -m "integration: conflicting change" >/dev/null
    integration_good_sha="$(git -C "$integration" rev-parse HEAD)"

    if _integrate_worker_commit "$integration" "$conflict_commit"; then
      printf "unexpected=conflict-applied\n"
      exit 1
    fi

    git -C "$PROJECT_ROOT" worktree add -b worker/recovered "$recovered_worker" "$integration_good_sha" >/dev/null
    printf "recovered\n" > "$recovered_worker/recovered.txt"
    git -C "$recovered_worker" add recovered.txt
    git -C "$recovered_worker" commit -m "worker: recovered change" >/dev/null
    recovered_commit="$(git -C "$recovered_worker" rev-parse HEAD)"

    _integrate_worker_commit "$integration" "$recovered_commit"
    if git -C "$integration" rev-parse --verify CHERRY_PICK_HEAD >/dev/null 2>&1; then
      printf "cherry_pick=stale\n"
      exit 1
    fi
    printf "content=%s\n" "$(cat "$integration/recovered.txt")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"content=recovered"* ]]
}

@test "_delete_worktree_directory retries transient filesystem removal failures" {
  run_git_helper '
    worktree="$ORCHESTRATOR_ROOT/worktrees/transient-busy"
    counter="$TEST_ROOT/rm-count"
    mkdir -p "$worktree"
    rm() {
      local count
      count="$(cat "$counter" 2>/dev/null || printf "0")"
      count="$((count + 1))"
      printf "%s\n" "$count" > "$counter"
      if [[ "$count" -eq 1 ]]; then
        return 1
      fi
      command rm "$@"
    }
    _delete_worktree_directory "$worktree"
    printf "rm_count=%s\n" "$(cat "$counter")"
    if [[ ! -e "$worktree" ]]; then
      printf "worktree=deleted\n"
    fi
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"rm_count=2"* ]]
  [[ "$output" == *"worktree=deleted"* ]]
}

@test "_delete_worktree_directory refuses paths outside g8ldfish worktrees" {
  mkdir -p "$TEST_ROOT/external-worktree"

  run_git_helper '
    _delete_worktree_directory "$TEST_ROOT/external-worktree"
  '

  [ "$status" -ne 0 ]
  [[ "$output" == *"Refusing to remove worktree outside g8ldfish runtime state"* ]]
  [ -d "$TEST_ROOT/external-worktree" ]
}

@test "_delete_branch_if_allowed only removes g8ldfish worker branches" {
  git -C "$PROJECT_ROOT" branch feature/keep main
  git -C "$PROJECT_ROOT" branch g8ldfish_430 main
  git -C "$PROJECT_ROOT" branch worker/delete-me main

  run_git_helper '
    _delete_branch_if_allowed "feature/keep"
    _delete_branch_if_allowed "g8ldfish_430"
    _delete_branch_if_allowed "worker/delete-me"
    if git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/feature/keep >/dev/null 2>&1; then
      printf "feature=kept\n"
    fi
    if git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/g8ldfish_430 >/dev/null 2>&1; then
      printf "integration=kept\n"
    fi
    if ! git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/worker/delete-me >/dev/null 2>&1; then
      printf "worker=deleted\n"
    fi
  '

  [ "$status" -eq 0 ]
  [[ "$output" == *"feature=kept"* ]]
  [[ "$output" == *"integration=kept"* ]]
  [[ "$output" == *"worker=deleted"* ]]
}
