#!/usr/bin/env bash
# runtime_cleanup.sh — scoped g8ldfish runtime process cleanup helpers

# ── Runtime Scope Roots ───────────────────────────────────────────────────────
_runtime_lock_root() {
  printf '%s/runtime/locks' "$ORCHESTRATOR_ROOT"
}

# ── Host And Path Matching ────────────────────────────────────────────────────
# Cancellation and startup cleanup must be project-scoped. These helpers match
# only command lines that mention this project's g8ldfish runtime, runs, or worktrees.
_orchestration_host_os_family() {
  local uname_s
  uname_s="$(uname -s 2>/dev/null || true)"
  case "$uname_s" in
    MINGW*|MSYS*|CYGWIN*) printf 'windows\n' ;;
    Darwin*) printf 'macos\n' ;;
    Linux*) printf 'linux\n' ;;
    *)
      if command -v cygpath >/dev/null 2>&1 \
        || { [[ -z "${WSL_DISTRO_NAME:-}${WSL_INTEROP:-}" ]] && [[ "${OS:-}" == 'Windows_NT' || -n "${WINDIR:-}${SystemRoot:-}" ]]; }; then
        printf 'windows\n'
      else
        printf 'posix\n'
      fi
      ;;
  esac
}

_path_for_windows_process_match() {
  local path="$1"
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -w "$path" 2>/dev/null || printf '%s\n' "$path"
  else
    printf '%s\n' "$path"
  fi
}

_runtime_cleanup_path_match() {
  local command_line="$1" path="$2" rest after
  [[ -n "$path" ]] || return 1
  rest="$command_line"
  while [[ "$rest" == *"$path"* ]]; do
    rest="${rest#*"$path"}"
    after="${rest:0:1}"
    case "$after" in
      ''|[[:space:]]|/|\\|\"|\'|\)|\(|\]|\[|';'|',')
        return 0
        ;;
    esac
  done
  return 1
}

_runtime_cleanup_posix_path_match() {
  local command_line="$1" path="$2"
  _runtime_cleanup_path_match "$command_line" "$path"
}

_runtime_cleanup_windows_path_match() {
  local command_line="$1" path="$2" windows_path mixed_path
  [[ -n "$path" ]] || return 1
  windows_path="$(_path_for_windows_process_match "$path")"
  mixed_path="${windows_path//\\//}"
  _runtime_cleanup_path_match "$command_line" "$windows_path" \
    || _runtime_cleanup_path_match "$command_line" "$mixed_path" \
    || _runtime_cleanup_path_match "$command_line" "$path"
}

_runtime_cleanup_scope_reason() {
  local command_line="$1" runs_root worktrees_root runtime_root
  runs_root="$(_orchestrator_runs_root)"
  worktrees_root="$(_orchestrator_worktrees_root)"
  runtime_root="$ORCHESTRATOR_ROOT/runtime"

  if _runtime_cleanup_posix_path_match "$command_line" "$runs_root" || _runtime_cleanup_windows_path_match "$command_line" "$runs_root"; then
    printf 'runs_path\n'
    return 0
  fi
  if _runtime_cleanup_posix_path_match "$command_line" "$worktrees_root" || _runtime_cleanup_windows_path_match "$command_line" "$worktrees_root"; then
    printf 'worktrees_path\n'
    return 0
  fi
  if _runtime_cleanup_posix_path_match "$command_line" "$runtime_root" || _runtime_cleanup_windows_path_match "$command_line" "$runtime_root"; then
    printf 'runtime_path\n'
    return 0
  fi
  return 1
}

# ── Process Classification ────────────────────────────────────────────────────
_runtime_cleanup_process_family() {
  local command_line="$1" lower
  lower="$(printf '%s\n' "$command_line" | tr '[:upper:]' '[:lower:]')"

  case "$lower" in
    *node*|*npm*|*npx*|*yarn*|*pnpm*|*react-native*|*metro*|*jest*)
      printf 'node_runtime\n'
      return 0
      ;;
    *java*|*gradle*|*gradlew*|*kotlin*|*kotlinc*)
      printf 'jvm_runtime\n'
      return 0
      ;;
    *bash*|*zsh*|*"/sh"*|*" sh "*|*cmd.exe*|*powershell*|*pwsh*)
      printf 'shell_runtime\n'
      return 0
      ;;
  esac
  return 1
}

# ── Run Association ───────────────────────────────────────────────────────────
_runtime_cleanup_infer_run_id() {
  local command_line="$1" root variant windows_variant mixed_variant rest run_id
  for root in "$(_orchestrator_runs_root)" "$(_orchestrator_worktrees_root)"; do
    [[ -n "$root" ]] || continue
    windows_variant="$(_path_for_windows_process_match "$root")"
    mixed_variant="${windows_variant//\\//}"
    for variant in "$root" "$windows_variant" "$mixed_variant"; do
      [[ -n "$variant" ]] || continue
      if [[ "$command_line" == *"$variant/"* ]]; then
        rest="${command_line#*"$variant/"}"
        run_id="${rest%%/*}"
        run_id="${run_id%%\\*}"
        run_id="${run_id%% *}"
        run_id="${run_id%%\"*}"
        [[ -n "$run_id" ]] && printf '%s\n' "$run_id"
        return 0
      fi
      if [[ "$command_line" == *"$variant\\"* ]]; then
        rest="${command_line#*"$variant\\"}"
        run_id="${rest%%/*}"
        run_id="${run_id%%\\*}"
        run_id="${run_id%% *}"
        run_id="${run_id%%\"*}"
        [[ -n "$run_id" ]] && printf '%s\n' "$run_id"
        return 0
      fi
    done
  done
  printf '\n'
}

_runtime_cleanup_process_match_json() {
  local pid="$1" parent_pid="${2:-}" command_line="$3"
  local scope_reason family run_id match_reason
  [[ "$pid" =~ ^[0-9]+$ && -n "$command_line" ]] || return 1

  scope_reason="$(_runtime_cleanup_scope_reason "$command_line")" || return 1
  family="$(_runtime_cleanup_process_family "$command_line")" || return 1
  run_id="$(_runtime_cleanup_infer_run_id "$command_line")"
  match_reason="${scope_reason}:${family}"

  jq -n \
    --arg pid "$pid" \
    --arg parent_pid "$parent_pid" \
    --arg run_id "$run_id" \
    --arg match_reason "$match_reason" \
    --arg command "$command_line" \
    '{
      kind:"unregistered_runtime",
      pid:($pid | tonumber),
      parent_pid:(if $parent_pid == "" or ($parent_pid | test("^[0-9]+$") | not) then null else ($parent_pid | tonumber) end),
      run_id:(if $run_id == "" then null else $run_id end),
      match_reason:$match_reason,
      command:$command,
      action:"matched"
    }'
}

_runtime_cleanup_process_line_match_json() {
  local process_line="$1" pid parent_pid="" command_line
  [[ -n "$process_line" ]] || return 1
  pid="$(printf '%s\n' "$process_line" | awk '{print $1}')"
  command_line="${process_line#"$pid"}"
  command_line="${command_line#"${command_line%%[![:space:]]*}"}"
  _runtime_cleanup_process_match_json "$pid" "$parent_pid" "$command_line"
}

_runtime_cleanup_run_filter_allows() {
  local run_id="$1" run_ids_json="${2:-[]}"
  if [[ -z "$run_ids_json" || "$run_ids_json" == '[]' ]]; then
    return 0
  fi
  [[ -n "$run_id" ]] || return 1
  jq -e --arg id "$run_id" 'index($id) != null' <<< "$run_ids_json" >/dev/null 2>&1
}

_runtime_cleanup_stop_pid_action() {
  local pid="$1" deadline_epoch action='not_live'
  [[ "$pid" =~ ^[0-9]+$ ]] || {
    printf '%s\n' "$action"
    return 0
  }
  [[ "$pid" == "$$" ]] && {
    printf 'skipped_self\n'
    return 0
  }
  if _pid_is_live "$pid"; then
    action='terminated'
    _signal_pid_tree "$pid" TERM
    deadline_epoch=$(( $(date +%s) + 5 ))
    if ! _wait_for_background_command "$pid" "$deadline_epoch"; then
      _signal_pid_tree "$pid" KILL
      action='killed'
    fi
  fi
  printf '%s\n' "$action"
}

_runtime_cleanup_unregistered_processes_from_process_list_json() {
  local run_ids_json="${1:-[]}" process_line match_json run_id pid action cleaned_json='[]'
  while IFS= read -r process_line; do
    [[ -n "$process_line" ]] || continue
    if ! match_json="$(_runtime_cleanup_process_line_match_json "$process_line" 2>/dev/null)"; then
      continue
    fi
    run_id="$(printf '%s\n' "$match_json" | jq -r '.run_id // empty')"
    _runtime_cleanup_run_filter_allows "$run_id" "$run_ids_json" || continue
    pid="$(printf '%s\n' "$match_json" | jq -r '.pid')"
    action="$(_runtime_cleanup_stop_pid_action "$pid")"
    [[ "$action" == 'not_live' || "$action" == 'skipped_self' ]] && continue
    match_json="$(printf '%s\n' "$match_json" | jq --arg action "$action" '.action = $action')"
    cleaned_json="$(jq -nc --argjson existing "$cleaned_json" --argjson item "$match_json" '$existing + [$item]')"
  done
  printf '%s\n' "$cleaned_json"
}

_runtime_cleanup_unregistered_processes_windows_json() {
  local run_ids_json="${1:-[]}" ps_bin="" runs_root="" worktrees_root="" runtime_root=""
  local runs_match="" worktrees_match="" runtime_match="" runs_mixed="" worktrees_mixed="" runtime_mixed=""
  local run_ids_csv="" output="" numeric_count
  if command -v pwsh >/dev/null 2>&1; then
    ps_bin="$(command -v pwsh)"
  elif command -v pwsh.exe >/dev/null 2>&1; then
    ps_bin="$(command -v pwsh.exe)"
  elif command -v powershell.exe >/dev/null 2>&1; then
    ps_bin="$(command -v powershell.exe)"
  else
    printf '[]\n'
    return 0
  fi

  runs_root="$(_orchestrator_runs_root)"
  worktrees_root="$(_orchestrator_worktrees_root)"
  runtime_root="$ORCHESTRATOR_ROOT/runtime"
  runs_match="$(_path_for_windows_process_match "$runs_root")"
  worktrees_match="$(_path_for_windows_process_match "$worktrees_root")"
  runtime_match="$(_path_for_windows_process_match "$runtime_root")"
  runs_mixed="${runs_match//\\//}"
  worktrees_mixed="${worktrees_match//\\//}"
  runtime_mixed="${runtime_match//\\//}"
  run_ids_csv="$(printf '%s\n' "$run_ids_json" | jq -r 'join(",")' 2>/dev/null || true)"

  output="$("$ps_bin" -NoProfile -ExecutionPolicy Bypass -Command '
param(
  [string]$RunsNeedle,[string]$RunsMixed,[string]$RunsRaw,
  [string]$WorktreesNeedle,[string]$WorktreesMixed,[string]$WorktreesRaw,
  [string]$RuntimeNeedle,[string]$RuntimeMixed,[string]$RuntimeRaw,
  [string]$RunIdsCsv
)
$ErrorActionPreference = "SilentlyContinue"
$runIds = @()
if (-not [string]::IsNullOrWhiteSpace($RunIdsCsv)) { $runIds = $RunIdsCsv.Split(",") | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } }
$items = @()
function Test-AnyNeedle([string]$CommandLine, [string[]]$Needles) {
  foreach ($needle in $Needles) {
    if ([string]::IsNullOrWhiteSpace($needle)) { continue }
    $start = 0
    while ($true) {
      $idx = $CommandLine.IndexOf($needle, $start, [StringComparison]::OrdinalIgnoreCase)
      if ($idx -lt 0) { break }
      $afterIndex = $idx + $needle.Length
      if ($afterIndex -ge $CommandLine.Length) { return $true }
      $after = $CommandLine.Substring($afterIndex, 1)
      if ($after -eq [string][char]34 -or $after -eq [string][char]39 -or $after -match "^[\s/\\;,\)\(\]\[]$") { return $true }
      $start = $idx + 1
    }
  }
  return $false
}
Get-CimInstance Win32_Process | ForEach-Object {
  $cmd = $_.CommandLine
  if ([string]::IsNullOrWhiteSpace($cmd)) { return }
  $scope = $null
  if (Test-AnyNeedle -CommandLine $cmd -Needles @($RunsNeedle,$RunsMixed,$RunsRaw)) { $scope = "runs_path" }
  elseif (Test-AnyNeedle -CommandLine $cmd -Needles @($WorktreesNeedle,$WorktreesMixed,$WorktreesRaw)) { $scope = "worktrees_path" }
  elseif (Test-AnyNeedle -CommandLine $cmd -Needles @($RuntimeNeedle,$RuntimeMixed,$RuntimeRaw)) { $scope = "runtime_path" }
  if ($null -eq $scope) { return }
  $lower = $cmd.ToLowerInvariant()
  $family = $null
  if ($lower -match "node|npm|npx|yarn|pnpm|react-native|metro|jest") { $family = "node_runtime" }
  elseif ($lower -match "java|gradle|gradlew|kotlin|kotlinc") { $family = "jvm_runtime" }
  elseif ($lower -match "bash|zsh|cmd.exe|powershell|pwsh|/sh|\\sh") { $family = "shell_runtime" }
  if ($null -eq $family) { return }
  $runId = $null
  foreach ($needle in @($RunsNeedle,$RunsMixed,$RunsRaw,$WorktreesNeedle,$WorktreesMixed,$WorktreesRaw)) {
    if ([string]::IsNullOrWhiteSpace($needle)) { continue }
    $idx = $cmd.IndexOf($needle, [StringComparison]::OrdinalIgnoreCase)
    if ($idx -lt 0) { continue }
    $after = $cmd.Substring($idx + $needle.Length)
    if ($after -match "^[\\/]+([^\\/\\s]+)") { $runId = $Matches[1]; break }
  }
  if ($runIds.Count -gt 0 -and ([string]::IsNullOrWhiteSpace($runId) -or ($runIds -notcontains $runId))) { return }
  $action = "terminated"
  try { Stop-Process -Id $_.ProcessId -Force } catch { $action = "stop_failed" }
  $parentPid = $null
  if ($_.ParentProcessId) { $parentPid = [int]$_.ParentProcessId }
  $items += [pscustomobject]@{
    kind = "unregistered_runtime"
    pid = [int]$_.ProcessId
    parent_pid = $parentPid
    run_id = $runId
    match_reason = "$scope`:$family"
    command = $cmd
    action = $action
  }
}
@($items) | ConvertTo-Json -Compress
' "$runs_match" "$runs_mixed" "$runs_root" "$worktrees_match" "$worktrees_mixed" "$worktrees_root" "$runtime_match" "$runtime_mixed" "$runtime_root" "$run_ids_csv" 2>/dev/null || true)"

  if printf '%s\n' "$output" | jq -e 'type == "array"' >/dev/null 2>&1; then
    printf '%s\n' "$output"
    return 0
  fi
  numeric_count="$(printf '%s\n' "$output" | awk '/^[0-9]+$/ { value=$1 } END { print value }')"
  if [[ "$numeric_count" =~ ^[0-9]+$ ]]; then
    jq -nc --argjson count "$numeric_count" '[range(0; $count) | {kind:"unregistered_runtime",pid:null,parent_pid:null,run_id:null,match_reason:"windows_runtime_cleanup",command:null,action:"terminated"}]'
    return 0
  fi
  printf '[]\n'
}

_runtime_cleanup_unregistered_processes_posix_json() {
  local run_ids_json="${1:-[]}"
  command -v ps >/dev/null 2>&1 || {
    printf '[]\n'
    return 0
  }
  {
    ps -eo pid=,args= 2>/dev/null || ps -axo pid=,command= 2>/dev/null || ps -W -o pid=,command= 2>/dev/null || true
  } | _runtime_cleanup_unregistered_processes_from_process_list_json "$run_ids_json"
}

_runtime_cleanup_unregistered_processes_json() {
  local run_ids_json="${1:-[]}"
  local windows_json
  case "$(_orchestration_host_os_family)" in
    windows)
      windows_json="$(_runtime_cleanup_unregistered_processes_windows_json "$run_ids_json")"
      if [[ "$(printf '%s\n' "$windows_json" | jq 'length' 2>/dev/null || printf '0')" -gt 0 ]]; then
        printf '%s\n' "$windows_json"
      else
        _runtime_cleanup_unregistered_processes_posix_json "$run_ids_json"
      fi
      ;;
    *)
      if command -v pwsh >/dev/null 2>&1 || command -v pwsh.exe >/dev/null 2>&1 || command -v powershell.exe >/dev/null 2>&1; then
        windows_json="$(_runtime_cleanup_unregistered_processes_windows_json "$run_ids_json")"
        if [[ "$(printf '%s\n' "$windows_json" | jq 'length' 2>/dev/null || printf '0')" -gt 0 ]]; then
          printf '%s\n' "$windows_json"
          return 0
        fi
      fi
      _runtime_cleanup_unregistered_processes_posix_json "$run_ids_json"
      ;;
  esac
}

_cleanup_stale_project_runtime_servers() {
  _runtime_cleanup_unregistered_processes_json '[]' | jq 'length'
}
