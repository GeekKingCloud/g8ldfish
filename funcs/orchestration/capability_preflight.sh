#!/usr/bin/env bash
# capability_preflight.sh - pre-run runtime capability gate for g8ldfish

_capability_preflight_file() {
  printf '%s/capability-preflight.json\n' "$RUN_DIR"
}

_runtime_capability_matrix_file() {
  printf '%s/runtime-capabilities.json\n' "$ORCHESTRATOR_ROOT"
}

_capability_preflight_context_text() {
  local file
  for file in "$(_shared_spec_file)" "$(_shared_project_context_current_file)"; do
    [[ -s "$file" ]] || continue
    printf '\n'
    cat "$file"
  done
}

_capability_preflight_selected_tickets_json() {
  local tickets_json="$1" pending_json="$2"
  local tickets_file output rc=0

  tickets_file="$(mktemp)"
  printf '%s\n' "$tickets_json" > "$tickets_file"
  output="$(jq -nc --slurpfile tickets "$tickets_file" --argjson pending "$pending_json" '
    [ $tickets[0][]? | (.id | tostring) as $id | select(($pending | index($id)) != null) ]
  ')" || rc=$?
  rm -f "$tickets_file"
  [[ "$rc" -eq 0 ]] || return "$rc"
  printf '%s\n' "$output"
}

_capability_preflight_inferred_requirements_json() {
  local tickets_json="$1" pending_json="$2" context_text="${3:-}" selected_json
  local selected_file output rc=0

  selected_json="$(_capability_preflight_selected_tickets_json "$tickets_json" "$pending_json")"
  selected_file="$(mktemp)"
  printf '%s\n' "$selected_json" > "$selected_file"
  output="$(jq -nc --slurpfile tickets "$selected_file" --arg context "$context_text" '
    def text_for($t):
      [($t.id | tostring), ($t.title // ""), ($t.description // ""), (($t.disciplines // []) | map(tostring) | join(" "))]
      | join("\n");
    def norm_runtime:
      ascii_downcase
      | gsub("^\\s+|\\s+$"; "")
      | if test("^(web|browser)$") then "browser"
        elif test("^(darwin|macos|osx)$") then "macos"
        elif test("^(win|windows|win32|win64)$") then "windows"
        elif test("^(linux|gnu/linux)$") then "linux"
        else .
        end;
    def field($text; $name):
      try ($text | capture("(?im)^\\s*-?\\s*" + $name + "\\s*:\\s*(?<value>[^\\r\\n]+)").value) catch "";
    def req($id; $kind; $required; $source; $source_ids; $evidence; $probe; $target_runtime):
      {
        id:$id,
        kind:$kind,
        required:$required,
        source:$source,
        source_ticket_ids:$source_ids,
        evidence:$evidence,
        probe:$probe,
        target_runtime:$target_runtime
      };
    def ticket_req($t; $id; $kind; $required; $evidence; $probe; $target_runtime):
      req($id; $kind; $required; "ticket"; [($t.id | tostring)]; $evidence; $probe; $target_runtime);
    (
      [
        $tickets[0][]? as $t
        | (text_for($t)) as $text
        | (
            if ($text | test("\\b(unreal|unreal engine|ue5|ue4)\\b"; "i")) then
              ticket_req($t; "unreal_engine"; "engine"; true; "Selected ticket mentions Unreal Engine."; "unreal"; "unreal")
            else empty end
          ),
          (
            if ($text | test("\\bgodot\\b"; "i")) then
              ticket_req($t; "godot"; "engine"; true; "Selected ticket mentions Godot."; "godot"; "godot")
            else empty end
          ),
          (
            if ($text | test("\\bunity\\b"; "i")) then
              ticket_req($t; "unity"; "engine"; true; "Selected ticket mentions Unity."; "unity"; "unity")
            else empty end
          ),
          (
            if ($text | test("\\b(android|android sdk|gradle)\\b"; "i")) then
              ticket_req($t; "android_sdk"; "sdk"; true; "Selected ticket mentions Android build/runtime work."; "android_sdk"; "android")
            else empty end
          ),
          (
            if ($text | test("\\bdocker(compose)?\\b|container"; "i")) then
              ticket_req($t; "docker"; "tool"; true; "Selected ticket mentions Docker or containers."; "docker"; "")
            else empty end
          ),
          (
            if ($text | test("\\b(node\\.js|nodejs|npm|pnpm|yarn|bun|vite|next\\.js|typescript|javascript)\\b"; "i")) then
              ticket_req($t; "node_js"; "tool"; true; "Selected ticket mentions Node/npm JavaScript tooling."; "node_js"; "")
            else empty end
          ),
          (
            if ($text | test("\\b(python|pytest|pip)\\b"; "i")) then
              ticket_req($t; "python"; "tool"; true; "Selected ticket mentions Python tooling."; "python"; "")
            else empty end
          ),
          (
            (field($text; "Completion Mode") | ascii_downcase) as $mode
            | (field($text; "Target Runtime") | norm_runtime) as $runtime
            | if $mode == "target_runtime_required" and ($runtime | length) > 0 then
                ticket_req($t; ("target_runtime_" + $runtime); "target_runtime"; false; "Verification Contract requires target-runtime proof."; "target_runtime"; $runtime)
              else empty end
          )
      ]
      +
      [
        (
          if ($context | test("\\b(unreal|unreal engine|ue5|ue4)\\b"; "i")) then
            req("unreal_engine"; "engine"; true; "spec"; []; "Current spec mentions Unreal Engine."; "unreal"; "unreal")
          else empty end
        ),
        (
          if ($context | test("\\bgodot\\b"; "i")) then
            req("godot"; "engine"; true; "spec"; []; "Current spec mentions Godot."; "godot"; "godot")
          else empty end
        ),
        (
          if ($context | test("\\bunity\\b"; "i")) then
            req("unity"; "engine"; true; "spec"; []; "Current spec mentions Unity."; "unity"; "unity")
          else empty end
        ),
        (
          if ($context | test("\\b(android|android sdk|gradle)\\b"; "i")) then
            req("android_sdk"; "sdk"; true; "spec"; []; "Current spec mentions Android build/runtime work."; "android_sdk"; "android")
          else empty end
        )
      ]
    )
    | group_by(.id)
    | map({
        id: .[0].id,
        kind: .[0].kind,
        required: (any(.[]; .required == true)),
        sources: (map(.source) | unique),
        global_scope: (any(.[]; .source == "spec")),
        source_ticket_ids: (map(.source_ticket_ids[]) | unique),
        evidence: (map(.evidence) | unique),
        probe: .[0].probe,
        target_runtime: .[0].target_runtime
      })
  ')" || rc=$?
  rm -f "$selected_file"
  [[ "$rc" -eq 0 ]] || return "$rc"
  printf '%s\n' "$output"
}

_capability_probe_command_any() {
  local cmd
  for cmd in "$@"; do
    [[ -n "$cmd" ]] || continue
    if command -v "$cmd" >/dev/null 2>&1; then
      printf '%s\n' "$cmd"
      return 0
    fi
  done
  return 1
}

_capability_probe_requirement_json() {
  local requirement_json="$1"
  local id probe target_runtime command_path status detail

  id="$(printf '%s\n' "$requirement_json" | jq -r '.id')"
  probe="$(printf '%s\n' "$requirement_json" | jq -r '.probe // empty')"
  target_runtime="$(printf '%s\n' "$requirement_json" | jq -r '.target_runtime // empty')"
  status='unknown'
  detail='No probe is registered for this capability.'
  command_path=''

  case "$probe" in
    node_js)
      if command_path="$(_capability_probe_command_any node)"; then
        if _capability_probe_command_any npm pnpm yarn bun >/dev/null; then
          status='available'
          detail="Found Node.js command: $command_path"
        else
          status='missing'
          detail='Found node, but no npm/pnpm/yarn/bun package manager command is available.'
        fi
      else
        status='missing'
        detail='No node command is available on PATH.'
      fi
      ;;
    python)
      if command_path="$(_capability_probe_command_any python3 python)"; then
        status='available'
        detail="Found Python command: $command_path"
      else
        status='missing'
        detail='No python3 or python command is available on PATH.'
      fi
      ;;
    docker)
      if command_path="$(_capability_probe_command_any docker)"; then
        status='available'
        detail="Found Docker command: $command_path"
      else
        status='missing'
        detail='No docker command is available on PATH.'
      fi
      ;;
    android_sdk)
      if [[ -n "${ANDROID_HOME:-}" && -d "${ANDROID_HOME:-}" ]]; then
        status='available'
        detail="ANDROID_HOME exists: $ANDROID_HOME"
      elif [[ -n "${ANDROID_SDK_ROOT:-}" && -d "${ANDROID_SDK_ROOT:-}" ]]; then
        status='available'
        detail="ANDROID_SDK_ROOT exists: $ANDROID_SDK_ROOT"
      else
        status='missing'
        detail='ANDROID_HOME or ANDROID_SDK_ROOT must point at an installed Android SDK.'
      fi
      ;;
    unreal)
      if command_path="$(_capability_probe_command_any UnrealEditor UnrealEditor-Cmd unreal ue5)"; then
        status='available'
        detail="Found Unreal command: $command_path"
      elif [[ -n "${UNREAL_ENGINE_ROOT:-}" && -d "${UNREAL_ENGINE_ROOT:-}" ]]; then
        status='available'
        detail="UNREAL_ENGINE_ROOT exists: $UNREAL_ENGINE_ROOT"
      else
        status='missing'
        detail='No Unreal Editor command or UNREAL_ENGINE_ROOT installation path is available.'
      fi
      ;;
    godot)
      if command_path="$(_capability_probe_command_any godot godot4)"; then
        status='available'
        detail="Found Godot command: $command_path"
      elif [[ -n "${GODOT_BIN:-}" && -x "${GODOT_BIN:-}" ]]; then
        status='available'
        detail="GODOT_BIN is executable: $GODOT_BIN"
      else
        status='missing'
        detail='No godot/godot4 command or executable GODOT_BIN is available.'
      fi
      ;;
    unity)
      if command_path="$(_capability_probe_command_any unity Unity)"; then
        status='available'
        detail="Found Unity command: $command_path"
      elif [[ -n "${UNITY_EDITOR:-}" && -x "${UNITY_EDITOR:-}" ]]; then
        status='available'
        detail="UNITY_EDITOR is executable: $UNITY_EDITOR"
      else
        status='missing'
        detail='No Unity command or executable UNITY_EDITOR is available.'
      fi
      ;;
    target_runtime)
      if [[ "$(_proof_runtime_available "$target_runtime")" == 'true' ]]; then
        status='available'
        detail="Target proof runtime is available: $target_runtime"
      else
        status='target_runtime_unavailable'
        detail="Target proof runtime is not available on this host: $target_runtime"
      fi
      ;;
  esac

  printf '%s\n' "$requirement_json" | jq -c \
    --arg status "$status" \
    --arg detail "$detail" \
    --arg command "$command_path" \
    '. + {
      status:$status,
      detail:$detail,
      command:(if $command == "" then null else $command end)
    }'
}

_capability_preflight_probe_requirements_json() {
  local requirements_json="$1" capabilities_json='[]' requirement_json capability_json

  while IFS= read -r requirement_json || [[ -n "$requirement_json" ]]; do
    [[ -n "$requirement_json" ]] || continue
    capability_json="$(_capability_probe_requirement_json "$requirement_json")"
    capabilities_json="$(jq -nc --argjson items "$capabilities_json" --argjson item "$capability_json" '$items + [$item]')"
  done < <(printf '%s\n' "$requirements_json" | jq -c '.[]?')

  printf '%s\n' "$capabilities_json"
}

_capability_preflight_decision_json() {
  local capabilities_json="$1"
  jq -nc --argjson capabilities "$capabilities_json" '
    ($capabilities | map(select(.required == true and (.status != "available" and .status != "not_required")))) as $blocking
    | ($capabilities | map(select(.required != true and .status == "target_runtime_unavailable"))) as $pending_proof
    | if ($blocking | length) > 0 then
        {
          status:"blocked",
          summary:"Required runtime or tooling capabilities are missing before workers can start.",
          blocker_count:($blocking | length),
          pending_target_proof_count:($pending_proof | length)
        }
      elif ($pending_proof | length) > 0 then
        {
          status:"ready_with_pending_target_proof",
          summary:"Implementation can start, but target-runtime proof is not available on this host.",
          blocker_count:0,
          pending_target_proof_count:($pending_proof | length)
        }
      else
        {
          status:"ready",
          summary:"Required runtime and tooling capabilities are available.",
          blocker_count:0,
          pending_target_proof_count:0
        }
      end
  '
}

_runtime_capability_existing_grants_json() {
  local file="$1"
  if [[ -f "$file" ]]; then
    jq -c '
      if type == "array" then map(strings)
      elif type == "object" then ((.grants // []) | map(strings))
      else [] end
      | map(select(length > 0))
      | unique
    ' "$file" 2>/dev/null || printf '[]\n'
  else
    printf '[]\n'
  fi
}

_persist_runtime_capability_matrix() {
  local preflight_json="$1" file grants_json
  file="$(_runtime_capability_matrix_file)"
  grants_json="$(_runtime_capability_existing_grants_json "$file")"
  mkdir -p "$(dirname "$file")"
  printf '%s\n' "$preflight_json" | jq -c --argjson grants "$grants_json" '. + {grants:$grants}' > "$file"
}

_run_capability_preflight_json() {
  local tickets_json="$1" pending_json="$2"
  local context_text requirements_json capabilities_json decision_json preflight_json preflight_file

  context_text="$(_capability_preflight_context_text)"
  requirements_json="$(_capability_preflight_inferred_requirements_json "$tickets_json" "$pending_json" "$context_text")"
  capabilities_json="$(_capability_preflight_probe_requirements_json "$requirements_json")"
  decision_json="$(_capability_preflight_decision_json "$capabilities_json")"
  preflight_file="$(_capability_preflight_file)"

  preflight_json="$(jq -nc \
    --arg schema_version '1' \
    --arg updated_at "$(_timestamp)" \
    --arg project_root "$PROJECT_ROOT" \
    --arg run_id "$RUN_ID" \
    --arg file "$preflight_file" \
    --argjson pending_ticket_ids "$pending_json" \
    --argjson capabilities "$capabilities_json" \
    --argjson decision "$decision_json" \
    '{
      schema_version:$schema_version,
      updated_at:$updated_at,
      project_root:$project_root,
      run_id:$run_id,
      pending_ticket_ids:$pending_ticket_ids,
      capabilities:$capabilities,
      decision:$decision,
      artifact_file:$file
    }')"

  mkdir -p "$(dirname "$preflight_file")"
  printf '%s\n' "$preflight_json" > "$preflight_file"
  _persist_runtime_capability_matrix "$preflight_json"
  printf '%s\n' "$preflight_json"
}

_capability_preflight_blocked_ticket_ids_json() {
  local preflight_json="$1"
  printf '%s\n' "$preflight_json" | jq -c '
    ([.capabilities[]?
      | select(.required == true and (.status != "available" and .status != "not_required"))]) as $blocked
    | ([
      $blocked[]
      | .source_ticket_ids[]?
      | tostring
    ] | unique) as $owned
    | if any($blocked[]; (.global_scope // false) == true or ((.source_ticket_ids // []) | length) == 0)
      then ((.pending_ticket_ids // []) | map(tostring) | unique)
      elif ($owned | length) > 0 then $owned
      else ((.pending_ticket_ids // []) | map(tostring) | unique)
      end'
}

_capability_preflight_write_blocked_results() {
  local preflight_json="$1" pending_json="$2"
  local ticket_id ticket_file result_file blocker_summary ticket_capabilities_json recommended_fix agent_fix_prompt

  blocker_summary="$(printf '%s\n' "$preflight_json" | jq -r '.decision.summary')"
  while IFS= read -r ticket_id || [[ -n "$ticket_id" ]]; do
    ticket_id="${ticket_id//$'\r'/}"
    [[ -n "$ticket_id" ]] || continue
    ticket_file="$RUN_DIR/tickets/${ticket_id}.json"
    result_file="$RUN_DIR/results/${ticket_id}.json"
    [[ -s "$ticket_file" ]] || _adapter_operation_write_ticket_file "$ticket_id" "$ticket_file"
    ticket_capabilities_json="$(printf '%s\n' "$preflight_json" | jq -c --arg id "$ticket_id" '[
      .capabilities[]?
      | select(.required == true and (.status != "available" and .status != "not_required"))
      | select((.global_scope // false) == true or ((.source_ticket_ids // [] | map(tostring) | index($id)) != null))
    ]')"
    blocker_summary="$(printf '%s\n' "$ticket_capabilities_json" | jq -r '
      if length == 0 then "This ticket is missing a required runtime or tool."
      else "This ticket cannot start because the machine is missing: " + (map(.detail // .id) | join("; ")) end')"
    recommended_fix="$(printf '%s\n' "$ticket_capabilities_json" | jq -r '
      if length == 0 then "Install or configure the required runtime or tool, then resume this run."
      else "Install or configure " + (map(.id + (if (.command // null) == null then "" else " (command: " + .command + ")" end)) | join(", ")) + ", confirm it is available on PATH, then resume this run." end')"
    agent_fix_prompt="$(printf '%s\n' "$ticket_capabilities_json" | jq -r --arg run "$RUN_ID" --arg project "$PROJECT_ROOT" '
      "Prepare " + $project + " so Goldfish can continue. Required capabilities:\n" +
      (if length == 0 then "- Inspect the capability preflight artifact for the missing requirement."
       else map("- " + .id + ": " + (.detail // "missing") + (if (.command // null) == null then "" else "; expected command: " + .command end)) | join("\n") end) +
      "\nInstall or configure only the missing prerequisites. Do not weaken tests or replace real runtime proof with a stub. Verify each prerequisite, then run: g8ldfish resume " + $run')"
    jq -n \
      --arg id "$ticket_id" \
      --arg title "$(jq -r '.title // .id // ""' "$ticket_file")" \
      --arg summary "$blocker_summary" \
      --arg recommended_fix "$recommended_fix" \
      --arg agent_fix_prompt "$agent_fix_prompt" \
      --arg preflight_file "$(_capability_preflight_file)" \
      --argjson preflight "$preflight_json" \
      '{
        id:$id,
        title:$title,
        status:"blocked",
        reason:"runtime_capability_preflight_blocked",
        phase:"blocked",
        summary:$summary,
        recommended_fix:$recommended_fix,
        agent_fix_prompt:$agent_fix_prompt,
        recommended_next_step:"resolve_runtime_capabilities",
        block_classification:"runtime_required",
        proof_status:"blocked",
        implementation_status:"not_started",
        local_verification_status:"not_run",
        cleanup_status:"not_started",
        capability_preflight:$preflight,
        evidence:{capability_preflight_file:$preflight_file}
      }' > "$result_file"
    _state_register_ticket "$ticket_file" 'blocked' 'resolve_runtime_capabilities'
    _state_record_worker "$ticket_id" 'blocked' 'resolve_runtime_capabilities' "$result_file"
    _state_sync_result_metadata "$ticket_id" "$result_file"
  done < <(printf '%s\n' "$pending_json" | jq -r '.[]?')
}
