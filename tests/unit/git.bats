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

@test "_prepare_worker_worktree exposes only the authorized commit in a standalone repository" {
  local head_sha historical_worktree historical_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  historical_worktree="$TEST_ROOT/historical-worktree"
  git -C "$PROJECT_ROOT" worktree add -b historical-copy "$historical_worktree" HEAD >/dev/null
  printf 'historical implementation\n' > "$historical_worktree/historical.txt"
  git -C "$historical_worktree" add historical.txt
  git -C "$historical_worktree" commit -m 'historical implementation' >/dev/null
  historical_sha="$(git -C "$historical_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$historical_worktree" >/dev/null

  run_git_helper "
    mapfile -t values < <(_prepare_worker_worktree \"$RUN_ID\" \"12\" \"State worker title\" \"$head_sha\")
    printf 'branch=%s\ndir=%s\n' \"\${values[0]}\" \"\${values[1]}\"
    printf 'common=%s\n' \"\$(git -C \"\${values[1]}\" rev-parse --git-common-dir)\"
    printf 'remotes=%s\n' \"\$(git -C \"\${values[1]}\" remote | tr '\\n' ',')\"
    printf 'refs=%s\n' \"\$(git -C \"\${values[1]}\" for-each-ref --format='%(refname:short)' | tr '\\n' ',')\"
    if [[ -e \"\${values[1]}/.git/FETCH_HEAD\" ]] || grep -R -F -- \"$PROJECT_ROOT\" \"\${values[1]}/.git/config\" \"\${values[1]}/.git/logs\" >/dev/null 2>&1; then
      printf 'source=visible\n'
    fi
    if git -C \"\${values[1]}\" cat-file -e \"$historical_sha^{commit}\" 2>/dev/null; then
      printf 'historical=visible\n'
    fi
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"branch=worker/12-state-worker-title"* ]]
  [[ "$output" == *"/$RUN_ID/12-state-worker-title"* ]]
  [[ "$output" == *"common=.git"* ]]
  [[ "$output" == *"remotes="* ]]
  [[ "$output" == *"refs=worker/12-state-worker-title,"* ]]
  [[ "$output" != *"source=visible"* ]]
  [[ "$output" != *"historical=visible"* ]]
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

@test "_finalize_worker_commit_sha returns stacked agent-created commits from a clean descendant branch" {
  local base_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    mapfile -t values < <(_prepare_worker_worktree "$RUN_ID" "12" "Agent committed worker" "'"$base_sha"'")
    worktree="${values[1]}"
    printf "first\n" > "$worktree/agent-committed.txt"
    git -C "$worktree" add agent-committed.txt
    git -C "$worktree" commit -m "agent: first commit" >/dev/null
    printf "second\n" >> "$worktree/agent-committed.txt"
    git -C "$worktree" add agent-committed.txt
    git -C "$worktree" commit -m "agent: second commit" >/dev/null
    expected="$(git -C "$worktree" rev-parse HEAD)"
    actual="$(_finalize_worker_commit_sha "$worktree" "12" "Agent committed worker" "'"$base_sha"'" "false")"
    printf "expected=%s\nactual=%s\n" "$expected" "$actual"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"expected="* ]]
  [ "$(printf '%s\n' "$output" | awk -F= '$1 == "expected" {print $2}')" = "$(printf '%s\n' "$output" | awk -F= '$1 == "actual" {print $2}')" ]
}

@test "_finalize_worker_commit_sha reports no candidate for an unchanged exact base" {
  local base_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    mapfile -t values < <(_prepare_worker_worktree "$RUN_ID" "12" "Unchanged worker" "'"$base_sha"'")
    _finalize_worker_commit_sha "${values[1]}" "12" "Unchanged worker" "'"$base_sha"'" "false"
  '
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "_finalize_worker_commit_sha commits dirty work on top of an agent-created commit" {
  local base_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    mapfile -t values < <(_prepare_worker_worktree "$RUN_ID" "12" "Mixed worker" "'"$base_sha"'")
    worktree="${values[1]}"
    printf "committed\n" > "$worktree/mixed-worker.txt"
    git -C "$worktree" add mixed-worker.txt
    git -C "$worktree" commit -m "agent: committed work" >/dev/null
    agent_sha="$(git -C "$worktree" rev-parse HEAD)"
    printf "dirty\n" >> "$worktree/mixed-worker.txt"
    actual="$(_finalize_worker_commit_sha "$worktree" "12" "Mixed worker" "'"$base_sha"'" "false")"
    printf "agent=%s\nactual=%s\ncommits=%s\n" "$agent_sha" "$actual" "$(git -C "$worktree" rev-list --count "'"$base_sha"'..$actual")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"commits=2"* ]]
  [ "$(printf '%s\n' "$output" | awk -F= '$1 == "agent" {print $2}')" != "$(printf '%s\n' "$output" | awk -F= '$1 == "actual" {print $2}')" ]
}

@test "_finalize_worker_commit_sha creates an allowed empty commit only at the exact base" {
  local base_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    mapfile -t values < <(_prepare_worker_worktree "$RUN_ID" "12" "Empty worker" "'"$base_sha"'")
    worktree="${values[1]}"
    first="$(_finalize_worker_commit_sha "$worktree" "12" "Empty worker" "'"$base_sha"'" "true")"
    second="$(_finalize_worker_commit_sha "$worktree" "12" "Empty worker" "'"$base_sha"'" "true")"
    printf "first=%s\nsecond=%s\ncommits=%s\n" "$first" "$second" "$(git -C "$worktree" rev-list --count "'"$base_sha"'..$second")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"commits=1"* ]]
  [ "$(printf '%s\n' "$output" | awk -F= '$1 == "first" {print $2}')" = "$(printf '%s\n' "$output" | awk -F= '$1 == "second" {print $2}')" ]
}

@test "_finalize_worker_commit_sha rejects merge commits in worker history" {
  local base_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    mapfile -t values < <(_prepare_worker_worktree "$RUN_ID" "12" "Merged worker" "'"$base_sha"'")
    worktree="${values[1]}"
    git -C "$worktree" switch -c worker-side >/dev/null
    printf "side\n" > "$worktree/side.txt"
    git -C "$worktree" add side.txt
    git -C "$worktree" commit -m "agent: side" >/dev/null
    git -C "$worktree" switch "${values[0]}" >/dev/null
    printf "main\n" > "$worktree/main.txt"
    git -C "$worktree" add main.txt
    git -C "$worktree" commit -m "agent: main" >/dev/null
    git -C "$worktree" merge --no-ff worker-side -m "agent: merge" >/dev/null
    _finalize_worker_commit_sha "$worktree" "12" "Merged worker" "'"$base_sha"'" "false"
  '
  [ "$status" -eq 3 ]
  [[ "$output" == *"merge history"* ]]
}

@test "_finalize_worker_commit_sha rejects worker history that does not descend from its base" {
  local base_sha unrelated_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" checkout --orphan unrelated-worker-history >/dev/null
  git -C "$PROJECT_ROOT" rm -rf . >/dev/null
  printf 'unrelated\n' > "$PROJECT_ROOT/unrelated.txt"
  git -C "$PROJECT_ROOT" add unrelated.txt
  git -C "$PROJECT_ROOT" commit -m 'unrelated worker history' >/dev/null
  unrelated_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" checkout main >/dev/null

  run_git_helper '
    worktree="$ORCHESTRATOR_ROOT/worktrees/divergent-worker"
    git -C "$PROJECT_ROOT" worktree add --detach "$worktree" "'"$unrelated_sha"'" >/dev/null
    _finalize_worker_commit_sha "$worktree" "12" "Divergent worker" "'"$base_sha"'" "false"
  '
  [ "$status" -eq 3 ]
  [[ "$output" == *"does not descend from its assigned base"* ]]
}

@test "_finalize_worker_commit_sha fails when Git cannot inspect worktree status" {
  local base_sha
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    mapfile -t values < <(_prepare_worker_worktree "$RUN_ID" "12" "Unreadable worker" "'"$base_sha"'")
    worktree="${values[1]}"
    printf "not a directory\n" > "$worktree/bad-index-parent"
    export GIT_INDEX_FILE="$worktree/bad-index-parent/index"
    _finalize_worker_commit_sha "$worktree" "12" "Unreadable worker" "'"$base_sha"'" "false"
  '
  [ "$status" -eq 1 ]
  [[ "$output" != *"already_satisfied"* ]]
}

@test "_worktree_matches_assignment rejects external repositories and branch mismatches" {
  local base_sha external_repo
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  external_repo="$TEST_ROOT/external-repo"
  git init -q "$external_repo"
  git -C "$external_repo" config user.email test@example.com
  git -C "$external_repo" config user.name "Test User"
  printf 'external\n' > "$external_repo/external.txt"
  git -C "$external_repo" add external.txt
  git -C "$external_repo" commit -m "external" >/dev/null

  run_git_helper '
    mapfile -t values < <(_prepare_worker_worktree "$RUN_ID" "12" "Owned worker" "'"$base_sha"'")
    if _worktree_matches_assignment "$RUN_ID" "${values[1]}" "${values[0]}"; then
      printf "owned=yes\n"
    fi
    if _worktree_matches_assignment "$RUN_ID" "${values[1]}" "worker/wrong"; then
      printf "wrong_branch=accepted\n"
    fi
    if _worktree_matches_assignment "$RUN_ID" "'"$external_repo"'" "master"; then
      printf "external=accepted\n"
    fi
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"owned=yes"* ]]
  [[ "$output" != *"wrong_branch=accepted"* ]]
  [[ "$output" != *"external=accepted"* ]]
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

@test "_integrate_worker_commit imports a standalone worker commit before replay" {
  run_git_helper '
    mapfile -t integration_data < <(_prepare_integration_worktree "$RUN_ID")
    integration="${integration_data[1]}"
    export INTEGRATION_DIR="$integration"
    base_sha="$(git -C "$integration" rev-parse HEAD)"
    mapfile -t worker_data < <(_prepare_worker_worktree "$RUN_ID" "12" "Isolated worker" "$base_sha")
    worker_branch="${worker_data[0]}"
    worker="${worker_data[1]}"
    printf "isolated\n" > "$worker/isolated.txt"
    git -C "$worker" add isolated.txt
    git -C "$worker" commit -m "worker: isolated change" >/dev/null
    commit_sha="$(git -C "$worker" rev-parse HEAD)"
    if git -C "$integration" cat-file -e "$commit_sha^{commit}" 2>/dev/null; then
      printf "candidate=visible-before-import\n"
    fi
    git -C "$integration" -c protocol.file.allow=always fetch --quiet --no-tags "$worker" "$commit_sha"
    if _integrate_worker_commit "$integration" "$commit_sha" "$base_sha" "" "$RUN_ID" "12" "1" "worker/wrong-assignment" "$worker"; then
      printf "wrong-assignment=accepted\n"
    fi
    _integrate_worker_commit "$integration" "$commit_sha" "$base_sha" "" "$RUN_ID" "12" "1" "$worker_branch" "$worker"
    printf "content=%s\n" "$(cat "$integration/isolated.txt")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" != *"candidate=visible-before-import"* ]]
  [[ "$output" != *"wrong-assignment=accepted"* ]]
  [[ "$output" == *"content=isolated"* ]]
}

@test "worker result cleanup trusts coordinator fields and preserves only a continuing implementation" {
  run_git_helper '
    mapfile -t integration_data < <(_prepare_integration_worktree "$RUN_ID")
    integration="${integration_data[1]}"
    export INTEGRATION_DIR="$integration"
    base_sha="$(git -C "$integration" rev-parse HEAD)"
    mapfile -t worker_data < <(_prepare_worker_worktree "$RUN_ID" "12" "Cleanup worker" "$base_sha")
    mapfile -t verify_data < <(_prepare_verifier_worktree "$RUN_ID" "12" "Cleanup worker" "$base_sha" "1" "verify" "${worker_data[1]}")
    mapfile -t proof_data < <(_prepare_verifier_worktree "$RUN_ID" "12" "Cleanup worker" "$base_sha" "1" "verify-proof" "${verify_data[1]}")
    mapfile -t unrelated_data < <(_prepare_worker_worktree "$RUN_ID" "99" "Unrelated worker" "$base_sha")
    result_file="$RUN_DIR/results/12.json"
    mkdir -p "$(dirname "$result_file")"
    jq -n \
      --arg worktree "${worker_data[1]}" --arg branch "${worker_data[0]}" \
      --arg verify_worktree "${verify_data[1]}" --arg verify_branch "${verify_data[0]}" \
      --arg proof_worktree "${proof_data[1]}" --arg proof_branch "${proof_data[0]}" \
      --arg unrelated_worktree "${unrelated_data[1]}" --arg unrelated_branch "${unrelated_data[0]}" \
      "{worktree:\$worktree,branch:\$branch,recommended_next_step:\"retry_continue\",evidence:{independent_verify_checkout:{worktree:\$verify_worktree,branch:\$verify_branch,proof_worktree:\$proof_worktree,proof_branch:\$proof_branch}},completion_report:{extra:{worktree:\$unrelated_worktree,branch:\$unrelated_branch}}}" > "$result_file"
    _cleanup_worker_result_unless_continuing "$result_file" "$RUN_ID"
    [[ -d "${worker_data[1]}" ]]
    [[ ! -e "${verify_data[1]}" ]]
    [[ ! -e "${proof_data[1]}" ]]
    [[ -d "${unrelated_data[1]}" ]]
    _cleanup_worker_result_git_state "$result_file" "$RUN_ID"
    [[ ! -e "${worker_data[1]}" ]]
    [[ -d "${unrelated_data[1]}" ]]
    [[ -d "$integration" ]]
    printf "cleanup=complete\n"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"cleanup=complete"* ]]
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
    _integrate_worker_commit "$integration" "$commit_sha" "'"$head_sha"'"
    printf "content=%s\n" "$(tr "\n" "," < "$integration/stacked.txt")"
    printf "commits=%s\n" "$(git -C "$integration" log --oneline --format=%s '"$head_sha"'..HEAD | wc -l | tr -d " ")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"content=first,second,"* ]]
  [[ "$output" == *"commits=2"* ]]
}

@test "_integrate_worker_commit rejects a candidate with no shared history" {
  local head_sha unrelated_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" checkout --orphan unrelated-integration-history >/dev/null
  git -C "$PROJECT_ROOT" rm -rf . >/dev/null
  printf 'unrelated\n' > "$PROJECT_ROOT/unrelated-integration.txt"
  git -C "$PROJECT_ROOT" add unrelated-integration.txt
  git -C "$PROJECT_ROOT" commit -m 'unrelated integration history' >/dev/null
  unrelated_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" checkout main >/dev/null

  run_git_helper '
    integration="$ORCHESTRATOR_ROOT/worktrees/integration-unrelated"
    git -C "$PROJECT_ROOT" worktree add "$integration" "'"$head_sha"'" >/dev/null
    _integrate_worker_commit "$integration" "'"$unrelated_sha"'" "'"$head_sha"'"
  '
  [ "$status" -ne 0 ]
  [ -z "$(git -C "$PROJECT_ROOT" show main:unrelated-integration.txt 2>/dev/null || true)" ]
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

    if _integrate_worker_commit "$integration" "$conflict_commit" "'"$head_sha"'"; then
      printf "unexpected=conflict-applied\n"
      exit 1
    fi

    git -C "$PROJECT_ROOT" worktree add -b worker/recovered "$recovered_worker" "$integration_good_sha" >/dev/null
    printf "recovered\n" > "$recovered_worker/recovered.txt"
    git -C "$recovered_worker" add recovered.txt
    git -C "$recovered_worker" commit -m "worker: recovered change" >/dev/null
    recovered_commit="$(git -C "$recovered_worker" rev-parse HEAD)"

    _integrate_worker_commit "$integration" "$recovered_commit" "$integration_good_sha"
    if git -C "$integration" rev-parse --verify CHERRY_PICK_HEAD >/dev/null 2>&1; then
      printf "cherry_pick=stale\n"
      exit 1
    fi
    printf "content=%s\n" "$(cat "$integration/recovered.txt")"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"content=recovered"* ]]
}

@test "_integrate_worker_commit leaves integration unchanged when a later stacked commit conflicts" {
  local head_sha
  head_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run_git_helper '
    integration="$ORCHESTRATOR_ROOT/worktrees/integration-atomic"
    worker="$ORCHESTRATOR_ROOT/worktrees/worker-atomic"
    git -C "$PROJECT_ROOT" worktree add "$integration" "'"$head_sha"'" >/dev/null
    git -C "$PROJECT_ROOT" worktree add -b worker/atomic "$worker" "'"$head_sha"'" >/dev/null

    printf "safe\n" > "$worker/safe.txt"
    git -C "$worker" add safe.txt
    git -C "$worker" commit -m "worker: safe first commit" >/dev/null
    printf "worker\n" > "$worker/app.txt"
    git -C "$worker" add app.txt
    git -C "$worker" commit -m "worker: conflicting second commit" >/dev/null
    commit_sha="$(git -C "$worker" rev-parse HEAD)"

    printf "integration\n" > "$integration/app.txt"
    git -C "$integration" add app.txt
    git -C "$integration" commit -m "integration: conflicting sibling" >/dev/null
    integration_good_sha="$(git -C "$integration" rev-parse HEAD)"

    if _integrate_worker_commit "$integration" "$commit_sha" "'"$head_sha"'"; then
      printf "unexpected=stack-applied\n"
      exit 1
    fi
    printf "head=%s\n" "$(git -C "$integration" rev-parse HEAD)"
    printf "expected=%s\n" "$integration_good_sha"
    [[ ! -e "$integration/safe.txt" ]]
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | awk -F= '$1 == "head" {print $2}')" = "$(printf '%s\n' "$output" | awk -F= '$1 == "expected" {print $2}')" ]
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
    expected_sha="$(git -C "$PROJECT_ROOT" rev-parse refs/heads/worker/delete-me)"
    _delete_branch_if_allowed "feature/keep" "$expected_sha"
    _delete_branch_if_allowed "g8ldfish_430" "$expected_sha"
    _delete_branch_if_allowed "worker/delete-me" "$expected_sha"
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
