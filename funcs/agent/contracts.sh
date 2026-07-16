#!/usr/bin/env bash
# contracts.sh — worker report and contract helpers for g8ldfish agents

# Ticket contract parsing and completion/report gate helpers.

# ── Ticket Markdown Readers ───────────────────────────────────────────────────
# These deterministic readers are the fallback path when optional agent
# assessment is unavailable or returns invalid output.
_ticket_canonical_markdown_text() {
  jq -Rsr '
    def decode_json_string:
      . as $value
      | try (("\"" + $value + "\"") | fromjson) catch $value;
    (gsub("\r\n"; "\n") | gsub("\r"; "\n")) as $raw
    | if ($raw | contains("\n")) then $raw
      elif (($raw | startswith("## "))
        and (($raw | contains("\\n## "))
          or ($raw | contains("\\\\n## "))
          or ($raw | contains("\\n\\n## "))
          or ($raw | contains("\\\\n\\\\n## ")))) then
        reduce range(0; 4) as $pass ($raw;
          if contains("\n") then . else decode_json_string end)
      else $raw end
  '
}

_ticket_markdown_section_body() {
  local body="$1"
  local heading="$2"

  body="$(printf '%s' "$body" | _ticket_canonical_markdown_text)"
  printf '%s\n' "$body" | awk -v heading="$heading" '
    $0 == heading { capture=1; next }
    capture && /^## / { exit }
    capture { print }
  '
}

_ticket_markdown_field_value() {
  local body="$1"
  local section_heading="$2"
  local field_label="$3"
  local section_body=""

  section_body=$(_ticket_markdown_section_body "$body" "$section_heading")
  [[ -n "${section_body//[[:space:]]/}" ]] || return 0

  printf '%s\n' "$section_body" | awk -v label="$field_label" '
    $0 ~ ("^[[:space:]]*-[[:space:]]*" label ":[[:space:]]*") {
      line=$0
      sub("^[[:space:]]*-[[:space:]]*" label ":[[:space:]]*", "", line)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
      print line
      exit
    }
  '
}

_ticket_markdown_list_items() {
  local body="$1"
  local section_heading="$2"
  local field_label="$3"
  local section_body=""

  section_body=$(_ticket_markdown_section_body "$body" "$section_heading")
  [[ -n "${section_body//[[:space:]]/}" ]] || return 0

  printf '%s\n' "$section_body" | awk -v label="$field_label" '
    BEGIN {
      capture=0
    }

    $0 ~ ("^[[:space:]]*-[[:space:]]*" label ":[[:space:]]*$") {
      capture=1
      next
    }

    capture && $0 ~ /^[[:space:]]*-[[:space:]]*(Completion Mode|Target Runtime|Required Proof|Disallowed Substitutions):/ {
      exit
    }

    capture && /^[[:space:]]*## / {
      exit
    }

    capture && $0 ~ /^[[:space:]]+-[[:space:]]+/ {
      line=$0
      sub(/^[[:space:]]*-[[:space:]]*/, "", line)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
      if (length(line) > 0) {
        print line
      }
    }
  '
}

# ── Verification Contract Inference ───────────────────────────────────────────
# Keep this conservative: inferred proof requirements can block PR readiness, so
# ambiguous text should prefer explicit runtime/proof language over guesswork.
_ticket_promises_live_platform_behavior() {
  local ticket_file="$1"
  local combined_text=""

  combined_text="$(jq -r '(.title // "") + "\n" + (.description // "")' "$ticket_file")"
  printf '%s\n' "$combined_text" | grep -Eqi '(virtual desktop|desktop switch|per-monitor|monitor lock|monitor pin|displaychange|win32|registry|run key|autostart|system tray|tray icon|notification area|shell hook|browser extension|device driver|hardware integration|usb|serial|bluetooth)'
}

_ticket_requires_verification_contract() {
  local ticket_file="$1"
  local combined_text=""

  if _ticket_promises_live_platform_behavior "$ticket_file"; then
    return 0
  fi

  combined_text="$(jq -r '(.title // "") + "\n" + (.description // "")' "$ticket_file")"
  printf '%s\n' "$combined_text" | grep -Eqi '(target[- ]runtime proof|host[- ]runtime proof|g8ldfish host runtime|real (windows|macos|linux|browser|device) runtime)'
}

_ticket_inferred_target_runtime() {
  local text="$1"

  if printf '%s\n' "$text" | grep -Eqi '(windows|win32|powershell|registry|run key|com|virtual desktop|desktop switch|notification area|system tray|tray icon)'; then
    printf 'windows'
  elif printf '%s\n' "$text" | grep -Eqi '(macos|launchd|cocoa|applescript|menubar|menu bar)'; then
    printf 'macos'
  elif printf '%s\n' "$text" | grep -Eqi '(browser|chrome|chromium|firefox|safari extension|webextension|extension api)'; then
    printf 'browser'
  elif printf '%s\n' "$text" | grep -Eqi '(device|hardware|usb|serial|bluetooth|driver|firmware|embedded)'; then
    printf 'device'
  elif printf '%s\n' "$text" | grep -Eqi '(linux|dbus|d-bus|wayland|x11|udev|systemd)'; then
    printf 'linux'
  else
    _current_host_runtime
  fi
}

_ticket_inferred_required_proof_json() {
  local ticket_file="$1"
  local combined_text=""
  local target_runtime=""

  combined_text="$(jq -r '(.title // "") + "\n" + (.description // "")' "$ticket_file")"
  target_runtime="$(_ticket_inferred_target_runtime "$combined_text")"

  if printf '%s\n' "$combined_text" | grep -Eqi '(lock|locked|pin|pinned)' \
    && printf '%s\n' "$combined_text" | grep -Eqi '(monitor|display)' \
    && printf '%s\n' "$combined_text" | grep -Eqi '(virtual desktop|desktop switch)' \
    && [[ "$target_runtime" == "windows" ]]; then
    jq -cn '["Prove locked monitor behavior stays pinned during real Windows virtual desktop switches."]'
    return 0
  fi

  if printf '%s\n' "$combined_text" | grep -Eqi '(autostart|run key|registry)'; then
    jq -cn --arg runtime "$target_runtime" '["Prove the autostart flow works on the real " + $runtime + " runtime and survives relaunch."]'
    return 0
  fi

  jq -cn --arg runtime "$target_runtime" '["Prove the promised behavior on the real " + $runtime + " runtime instead of a replay seam or stub."]'
}

_ticket_default_disallowed_substitutions_json() {
  jq -cn '["scripted replay", "prototype boundary docs", "stub capability probe"]'
}

_ticket_deterministic_verification_contract_json() {
  local ticket_file="$1"
  local description=""
  local contract_body=""
  local completion_mode=""
  local target_runtime=""
  local required_proof_json='[]'
  local disallowed_substitutions_json='[]'
  local section_present='false'
  local required='false'
  local inferred='false'

  description="$(jq -r '.description // ""' "$ticket_file")"
  contract_body="$(_ticket_markdown_section_body "$description" "## Verification Contract")"

  if [[ -n "${contract_body//[[:space:]]/}" ]]; then
    section_present='true'
    completion_mode="$(_ticket_markdown_field_value "$description" "## Verification Contract" "Completion Mode")"
    target_runtime="$(_ticket_markdown_field_value "$description" "## Verification Contract" "Target Runtime")"
    required_proof_json=$(jq -Rn '[inputs | select(length > 0)]' <<< "$(_ticket_markdown_list_items "$description" "## Verification Contract" "Required Proof")")
    disallowed_substitutions_json=$(jq -Rn '[inputs | select(length > 0)]' <<< "$(_ticket_markdown_list_items "$description" "## Verification Contract" "Disallowed Substitutions")")
    required='true'
  fi

  if [[ "$required" != 'true' ]] && _ticket_requires_verification_contract "$ticket_file"; then
    required='true'
  fi

  if [[ "$section_present" != 'true' && "$required" == 'true' ]]; then
    inferred='true'
    completion_mode='target_runtime_required'
    target_runtime="$(_ticket_inferred_target_runtime "$(jq -r '(.title // "") + "\n" + (.description // "")' "$ticket_file")")"
    required_proof_json="$(_ticket_inferred_required_proof_json "$ticket_file")"
    disallowed_substitutions_json="$(_ticket_default_disallowed_substitutions_json)"
  elif [[ "$section_present" != 'true' ]]; then
    completion_mode='local_only'
    target_runtime=''
    required_proof_json='[]'
    disallowed_substitutions_json='[]'
  fi

  jq -nc \
    --argjson required "$required" \
    --argjson section_present "$section_present" \
    --argjson inferred "$inferred" \
    --arg completion_mode "$completion_mode" \
    --arg target_runtime "$target_runtime" \
    --argjson required_proof "$required_proof_json" \
    --argjson disallowed_substitutions "$disallowed_substitutions_json" \
    '{
      required: $required,
      section_present: $section_present,
      inferred: $inferred,
      completion_mode: $completion_mode,
      target_runtime: $target_runtime,
      required_proof: $required_proof,
      disallowed_substitutions: $disallowed_substitutions
    }'
}

_ticket_contract_assessment_json() {
  local ticket_file="$1"
  local deterministic_contract_json="${2:-}"
  local deterministic_policy_json="${3:-}"
  local deterministic_gates_json="${4:-}"
  local report_dir request_file output_file prompt_file log_file worktree

  if [[ -z "${SELECTED_CODING_AGENT:-}" || -z "${PROJECT_ROOT:-}" || -z "${ORCHESTRATOR_ROOT:-}" || ! -f "$ticket_file" ]]; then
    _agent_task_ticket_contract_default_json
    return 0
  fi

  deterministic_contract_json="${deterministic_contract_json:-$(_ticket_deterministic_verification_contract_json "$ticket_file")}"
  deterministic_policy_json="${deterministic_policy_json:-$(_ticket_execution_policy_json "$ticket_file")}"
  deterministic_gates_json="${deterministic_gates_json:-$(_ticket_dependency_gates_json "$ticket_file")}"
  report_dir="$(_agent_task_next_dir 'ticket_contract_assessment')"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/agent.log"
  worktree="${INTEGRATION_DIR:-$PROJECT_ROOT}"

  mkdir -p "$report_dir"
  jq -n \
    --slurpfile ticket "$ticket_file" \
    --arg project_root "$worktree" \
    --arg project_context_file "$(_shared_project_context_current_file)" \
    --arg project_context_metadata_file "$(_shared_project_context_metadata_file)" \
    --arg spec_file "$(_shared_spec_file)" \
    --arg adapter_guide_file "${SELECTED_ADAPTER_GUIDE_FILE:-}" \
    --argjson deterministic_contract "$deterministic_contract_json" \
    --argjson deterministic_policy "$deterministic_policy_json" \
    --argjson deterministic_gates "$deterministic_gates_json" \
    '{
      task:"ticket_contract_assessment",
      project_root:$project_root,
      project_context_file:$project_context_file,
      project_context_metadata_file:$project_context_metadata_file,
      spec_file:$spec_file,
      adapter_guide_file:$adapter_guide_file,
      ticket:$ticket[0],
      deterministic_fallback:{
        verification_contract:$deterministic_contract,
        execution_policy:$deterministic_policy,
        dependency_gates:$deterministic_gates
      }
    }' > "$request_file"

  if ! _agent_task_run \
    'ticket_contract_assessment' \
    "$(_agent_task_ticket_contract_prompt_asset)" \
    "$request_file" "$output_file" "$prompt_file" "$log_file" "$worktree" "${SYNTHESIS_TIMEOUT:-300}"; then
    :
  fi
  _agent_task_validate_ticket_contract_assessment "$output_file"
}

_ticket_verification_contract_json() {
  local ticket_file="$1"
  local deterministic_contract_json assessment_json

  deterministic_contract_json="$(_ticket_deterministic_verification_contract_json "$ticket_file")"
  if [[ "$(printf '%s\n' "$deterministic_contract_json" | jq -r '.section_present // false')" == 'true' ]]; then
    printf '%s\n' "$deterministic_contract_json"
    return 0
  fi

  assessment_json="$(_ticket_contract_assessment_json "$ticket_file" "$deterministic_contract_json")"
  if [[ "$(printf '%s\n' "$assessment_json" | jq -r '.ok // false')" == 'true' ]]; then
    jq -nc \
      --argjson deterministic "$deterministic_contract_json" \
      --argjson assessment "$assessment_json" \
      '
        def ordered_unique:
          reduce .[] as $item ([]; if index($item) then . else . + [$item] end);

        $assessment.verification_contract as $contract
        | ($deterministic.required or ($contract.required // false)) as $required
        | (if ($deterministic.completion_mode == "target_runtime_required") then
             "target_runtime_required"
           elif (($contract.completion_mode // "") == "target_runtime_required") then
             "target_runtime_required"
           else
             $deterministic.completion_mode
           end) as $completion_mode
        | $deterministic
          + {
              required: $required,
              inferred: ($required and (($deterministic.section_present // false) | not)),
              assessed: true,
              completion_mode: $completion_mode,
              target_runtime: (if (($deterministic.target_runtime // "") != "") then $deterministic.target_runtime else ($contract.target_runtime // "") end),
              required_proof: ((($contract.required_proof // []) + ($deterministic.required_proof // [])) | ordered_unique),
              disallowed_substitutions: ((($contract.disallowed_substitutions // []) + ($deterministic.disallowed_substitutions // [])) | ordered_unique),
              assessment_summary: ($assessment.summary // "")
            }
      '
    return 0
  fi

  printf '%s\n' "$deterministic_contract_json"
}

# ── Execution Policy Inference ────────────────────────────────────────────────
_ticket_execution_policy_json() {
  local ticket_file="$1"
  local description=""
  local section_body=""
  local ticket_model=""
  local continue_policy=""
  local proof_auto_repair_attempts=""
  local section_present='false'
  local required='false'
  local inferred='false'
  local attempts_source='none'
  local max_auto_repair_attempts="${MAX_FAILURES:-3}"

  description="$(jq -r '.description // ""' "$ticket_file")"
  description="$(printf '%s' "$description" | _ticket_canonical_markdown_text)"
  section_body="$(_ticket_markdown_section_body "$description" "## Execution Policy")"

  if [[ -n "${section_body//[[:space:]]/}" ]]; then
    section_present='true'
    ticket_model="$(_ticket_markdown_field_value "$description" "## Execution Policy" "Ticket Model")"
    continue_policy="$(_ticket_markdown_field_value "$description" "## Execution Policy" "Continue Policy")"
    proof_auto_repair_attempts="$(_ticket_markdown_field_value "$description" "## Execution Policy" "Proof Auto-Repair Attempts")"
    required='true'
    if [[ "$proof_auto_repair_attempts" =~ ^[0-9]+$ ]]; then
      attempts_source='explicit'
    else
      attempts_source='safe_default'
      proof_auto_repair_attempts='1'
    fi
  fi

  if [[ "$required" != 'true' ]] && _ticket_requires_verification_contract "$ticket_file"; then
    required='true'
  fi

  if [[ "$section_present" != 'true' && "$required" == 'true' ]]; then
    inferred='true'
    ticket_model='single_ticket_phased'
    continue_policy='allow_non_proof_dependents'
    proof_auto_repair_attempts='1'
    attempts_source='inferred'
  elif [[ "$section_present" != 'true' ]]; then
    ticket_model=''
    continue_policy=''
    proof_auto_repair_attempts='0'
    attempts_source='none'
  fi

  [[ "$max_auto_repair_attempts" =~ ^[1-9][0-9]*$ ]] || max_auto_repair_attempts=3
  if [[ "$proof_auto_repair_attempts" =~ ^[0-9]+$ ]] && (( proof_auto_repair_attempts > max_auto_repair_attempts )); then
    proof_auto_repair_attempts="$max_auto_repair_attempts"
    attempts_source="${attempts_source}_bounded"
  fi

  jq -nc \
    --argjson required "$required" \
    --argjson section_present "$section_present" \
    --argjson inferred "$inferred" \
    --arg ticket_model "$ticket_model" \
    --arg continue_policy "$continue_policy" \
    --arg proof_auto_repair_attempts "$proof_auto_repair_attempts" \
    --arg proof_auto_repair_attempts_source "$attempts_source" \
    '{
      required: $required,
      section_present: $section_present,
      inferred: $inferred,
      ticket_model: $ticket_model,
      continue_policy: $continue_policy,
      proof_auto_repair_attempts_source: $proof_auto_repair_attempts_source,
      proof_auto_repair_attempts: (
        if ($proof_auto_repair_attempts | test("^[0-9]+$")) then
          ($proof_auto_repair_attempts | tonumber)
        else
          0
        end
      )
    }'
}

# ── Dependency Gate Inference ─────────────────────────────────────────────────
_ticket_dependency_gates_json() {
  local ticket_file="$1"
  local description=""
  local section_body=""
  local section_present='false'
  local gates_json='{}'

  description="$(jq -r '.description // ""' "$ticket_file")"
  section_body="$(_ticket_markdown_section_body "$description" "## Dependency Gates")"

  if [[ -n "${section_body//[[:space:]]/}" ]]; then
    section_present='true'
    gates_json="$(printf '%s\n' "$section_body" | jq -Rn '
      def parse_line:
        capture("^[[:space:]]*-[[:space:]]*(?<dep>[^:]+):[[:space:]]*(?<gate>implementation_complete|fully_complete)[[:space:]]*$");
      [inputs
       | select((gsub("\\s"; "")) | length > 0)
       | try parse_line catch empty
       | {key: (.dep | gsub("^[[:space:]]+|[[:space:]]+$"; "")), value: .gate}]
      | from_entries
    ')"
  fi

  jq -nc \
    --argjson section_present "$section_present" \
    --argjson gates "$gates_json" \
    '{
      section_present: $section_present,
      gates: $gates
    }'
}

_ticket_dependency_gate_for() {
  local ticket_file="$1" dependency_id="$2"
  dependency_id="${dependency_id//$'\r'/}"
  printf '%s\n' "$(_ticket_dependency_gates_json "$ticket_file")" | jq -r --arg id "$dependency_id" '.gates[$id] // "fully_complete"'
}

# ── Completion Report Parsing ─────────────────────────────────────────────────
# Worker reports are validated as structured evidence; loose narrative text is
# never enough to mark acceptance complete.
_default_completion_report_json() {
  local reason_text="${1:-Completion report missing or invalid.}"
  jq -nc --arg reason_text "$reason_text" '
    {
      verdict: "incomplete",
      acceptance: [],
      proof: [],
      remaining_gaps: [$reason_text],
      requires_manual_follow_up: true,
      phases: {
        implementation: "incomplete",
        local_verification: "not_run",
        proof: "not_run",
        cleanup: "not_run"
      },
      block_classification: "unknown"
    }'
}

_read_completion_report_json() {
  local report_file="$1"

  if [[ ! -f "$report_file" ]]; then
    _default_completion_report_json "Completion report missing."
    return 0
  fi

  if ! jq -e '
    (.verdict == "complete" or .verdict == "blocked" or .verdict == "incomplete")
    and (.acceptance | type == "array")
    and (.proof | type == "array")
    and (.remaining_gaps | type == "array")
    and (.requires_manual_follow_up | type == "boolean")
    and ((.phases // null) == null or (
      (.phases | type == "object")
      and (((.phases.implementation // "incomplete") == "complete") or ((.phases.implementation // "incomplete") == "incomplete"))
      and (((.phases.local_verification // "not_run") == "passed") or ((.phases.local_verification // "not_run") == "failed") or ((.phases.local_verification // "not_run") == "not_run"))
      and (((.phases.proof // "not_run") == "passed") or ((.phases.proof // "not_run") == "blocked") or ((.phases.proof // "not_run") == "failed") or ((.phases.proof // "not_run") == "not_run"))
      and (((.phases.cleanup // "not_run") == "complete") or ((.phases.cleanup // "not_run") == "incomplete") or ((.phases.cleanup // "not_run") == "not_run"))
    ))
    and ((.block_classification // null) == null or (.block_classification == "host_mismatch") or (.block_classification == "proof_harness_failure") or (.block_classification == "proof_inconclusive") or (.block_classification == "product_behavior_failed") or (.block_classification == "external_blocker") or (.block_classification == "permission_required") or (.block_classification == "bootstrap_required") or (.block_classification == "runtime_required") or (.block_classification == "unknown"))
    and all(.acceptance[]?; (.criterion | type == "string") and (.status == "passed" or .status == "failed" or .status == "not_run") and (.evidence | type == "string"))
    and all(.proof[]?; (.requirement | type == "string") and (.status == "passed" or .status == "failed" or .status == "not_run") and (.evidence | type == "string"))
    and all(.remaining_gaps[]?; type == "string")
  ' "$report_file" > /dev/null 2>&1; then
    _default_completion_report_json "Completion report was not valid JSON with the required contract."
    return 0
  fi

  cat "$report_file"
}

# ── Completion Quality Signals ────────────────────────────────────────────────
_completion_disallowed_hits_json() {
  local completion_report_json="$1"
  local verification_contract_json="$2"

  jq -nc \
    --argjson report "$completion_report_json" \
    --argjson contract "$verification_contract_json" \
    '
      def norm: tostring | ascii_downcase;
      [
        $report.remaining_gaps[]?,
        ($report.acceptance[]? | select((.status // "") != "passed") | .criterion?, .evidence?),
        ($report.proof[]? | select((.status // "") != "passed") | .requirement?, .evidence?)
      ]
      | map(select(. != null) | norm)
      | join("\n") as $failure_text
      | [
          $contract.disallowed_substitutions[]? as $disallowed
          | select($failure_text | contains($disallowed | norm))
          | $disallowed
        ]
      | unique
    '
}

_completion_phase_metadata_json() {
  local completion_report_json="$1"
  local verification_contract_json="$2"
  local implementation_status=""
  local local_verification_status=""
  local proof_phase_status=""
  local cleanup_status=""
  local block_classification=""
  local completion_verdict=""
  local proof_required='false'

  completion_verdict="$(printf '%s\n' "$completion_report_json" | jq -r '.verdict // "incomplete"')"
  proof_required="$(printf '%s\n' "$verification_contract_json" | jq -r 'if (.completion_mode // "local_only") == "target_runtime_required" or ((.required_proof // []) | length) > 0 then "true" else "false" end')"

  implementation_status="$(printf '%s\n' "$completion_report_json" | jq -r '.phases.implementation // empty')"
  if [[ "$implementation_status" != 'complete' && "$implementation_status" != 'incomplete' ]]; then
    if [[ "$completion_verdict" == 'complete' ]]; then
      implementation_status='complete'
    else
      implementation_status='incomplete'
    fi
  fi

  local_verification_status="$(printf '%s\n' "$completion_report_json" | jq -r '.phases.local_verification // empty')"
  if [[ "$local_verification_status" != 'passed' && "$local_verification_status" != 'failed' && "$local_verification_status" != 'not_run' ]]; then
    if [[ "$completion_verdict" == 'complete' ]]; then
      local_verification_status='passed'
    else
      local_verification_status='not_run'
    fi
  fi

  proof_phase_status="$(printf '%s\n' "$completion_report_json" | jq -r '.phases.proof // empty')"
  if [[ "$proof_phase_status" != 'passed' && "$proof_phase_status" != 'blocked' && "$proof_phase_status" != 'failed' && "$proof_phase_status" != 'not_run' ]]; then
    if [[ "$proof_required" == 'true' ]]; then
      if [[ "$completion_verdict" == 'complete' ]]; then
        proof_phase_status='passed'
      elif [[ "$completion_verdict" == 'blocked' ]]; then
        proof_phase_status='blocked'
      else
        proof_phase_status='not_run'
      fi
    else
      proof_phase_status='not_run'
    fi
  fi

  cleanup_status="$(printf '%s\n' "$completion_report_json" | jq -r '.phases.cleanup // empty')"
  if [[ "$cleanup_status" != 'complete' && "$cleanup_status" != 'incomplete' && "$cleanup_status" != 'not_run' ]]; then
    if [[ "$completion_verdict" == 'complete' ]]; then
      cleanup_status='complete'
    else
      cleanup_status='not_run'
    fi
  fi

  block_classification="$(printf '%s\n' "$completion_report_json" | jq -r '.block_classification // empty')"
  case "$block_classification" in
    host_mismatch|proof_harness_failure|proof_inconclusive|product_behavior_failed|external_blocker|permission_required|bootstrap_required|runtime_required|unknown) ;;
    *)
      if [[ "$completion_verdict" == 'blocked' ]]; then
        block_classification='unknown'
      else
        block_classification=''
      fi
      ;;
  esac

  jq -nc \
    --arg implementation_status "$implementation_status" \
    --arg local_verification_status "$local_verification_status" \
    --arg proof_phase_status "$proof_phase_status" \
    --arg cleanup_status "$cleanup_status" \
    --arg block_classification "$block_classification" \
    '{
      implementation_status: $implementation_status,
      local_verification_status: $local_verification_status,
      proof_phase_status: $proof_phase_status,
      cleanup_status: $cleanup_status,
      block_classification: (if $block_classification == "" then null else $block_classification end)
    }'
}

# ── Run Reevaluation Artifacts ────────────────────────────────────────────────
_default_spec_reevaluation_json() {
  local status="${1:-failed}"
  local summary_text="${2:-Spec reevaluation did not complete cleanly.}"
  local pr_summary="${3:-The integrated branch still needs manual spec reevaluation before it is ready for a trustworthy PR.}"
  local validation_status="${4:-}"

  jq -nc \
    --arg status "$status" \
    --arg summary_text "$summary_text" \
    --arg pr_summary "$pr_summary" \
    --arg validation_status "$validation_status" \
    '{
      status: $status,
      goal_accomplished: ($status == "accomplished"),
      summary: $summary_text,
      why_not: (if $status == "accomplished" then [] else [$summary_text] end),
      evidence: [],
      pr_summary: $pr_summary
    } + (if $validation_status == "" then {} else {validation_status:$validation_status} end)'
}

_read_spec_reevaluation_json() {
  local report_file="$1"

  if [[ ! -f "$report_file" ]]; then
    _default_spec_reevaluation_json \
      'failed' \
      'Spec reevaluation did not produce its JSON report.' \
      'Spec reevaluation did not finish cleanly, so the PR draft should call that out before merging.' \
      'missing_json'
    return 0
  fi

  if ! jq -e '
    (.status == "accomplished" or .status == "partially_accomplished" or .status == "not_accomplished" or .status == "unconfirmed" or .status == "failed" or .status == "not_run")
    and (.goal_accomplished | type == "boolean")
    and (.summary | type == "string")
    and (.why_not | type == "array")
    and (.evidence | type == "array")
    and (.pr_summary | type == "string")
    and ((.status == "accomplished") == (.goal_accomplished == true))
    and all(.why_not[]?; type == "string")
    and all(.evidence[]?; type == "string")
  ' "$report_file" > /dev/null 2>&1; then
    _default_spec_reevaluation_json \
      'failed' \
      'Spec reevaluation wrote invalid JSON.' \
      'The reevaluation artifact was invalid, so the PR draft should not claim the spec is met.' \
      'invalid_json'
    return 0
  fi

  jq -c '.' "$report_file"
}

_write_spec_reevaluation_report_from_json() {
  local reevaluation_json="$1" report_file="$2"

  {
    printf '# Spec Reevaluation\n\n'
    printf '## Outcome\n\n'
    printf -- '- Status: %s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.status')"
    printf -- '- Goal accomplished: %s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.goal_accomplished')"
    printf -- '- Summary: %s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.summary')"
    printf '\n## Evidence\n\n'
    if [[ "$(printf '%s\n' "$reevaluation_json" | jq '.evidence | length')" -gt 0 ]]; then
      printf '%s\n' "$reevaluation_json" | jq -r '.evidence[] | "- " + .'
    else
      printf -- '- No concrete evidence was captured.\n'
    fi
    printf '\n## Remaining Gaps\n\n'
    if [[ "$(printf '%s\n' "$reevaluation_json" | jq '.why_not | length')" -gt 0 ]]; then
      printf '%s\n' "$reevaluation_json" | jq -r '.why_not[] | "- " + .'
    else
      printf -- '- None.\n'
    fi
    printf '\n## PR Summary\n\n'
    printf '%s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.pr_summary')"
  } > "$report_file"
}

# ── Recovery Assessment Artifacts ─────────────────────────────────────────────
_default_recovery_assessment_json() {
  local status="${1:-manual_review_required}"
  local failure_mode="${2:-unknown}"
  local summary_text="${3:-Recovery assessment did not produce a usable repair plan.}"

  jq -nc \
    --arg status "$status" \
    --arg failure_mode "$failure_mode" \
    --arg summary_text "$summary_text" \
    '{
      status: $status,
      failure_mode: $failure_mode,
      summary: $summary_text,
      unmet_goals: [],
      evidence: [],
      repairs: [],
      rerun_ready: false
    }'
}

_read_recovery_assessment_json() {
  local report_file="$1"

  if [[ ! -f "$report_file" ]]; then
    _default_recovery_assessment_json \
      'manual_review_required' \
      'unknown' \
      'Recovery assessment did not produce its JSON artifact.'
    return 0
  fi

  if ! jq -e '
    (.status == "spawn_recovery" or .status == "manual_review_required" or .status == "not_needed")
    and (.failure_mode == "semantic_drift" or .failure_mode == "verification_gap" or .failure_mode == "planning_gap" or .failure_mode == "integration_gap" or .failure_mode == "external_blocker" or .failure_mode == "unknown")
    and (.summary | type == "string")
    and (.unmet_goals | type == "array")
    and (.evidence | type == "array")
    and (.repairs | type == "array")
    and (.rerun_ready | type == "boolean")
    and all(.unmet_goals[]?; type == "string")
    and all(.evidence[]?; type == "string")
    and all(.repairs[]?; type == "string")
  ' "$report_file" > /dev/null 2>&1; then
    _default_recovery_assessment_json \
      'manual_review_required' \
      'unknown' \
      'Recovery assessment wrote invalid JSON.'
    return 0
  fi

  jq -c '.' "$report_file"
}

_write_recovery_plan_from_json() {
  local recovery_json="$1" report_file="$2"

  {
    printf '# Recovery Plan\n\n'
    printf '## Outcome\n\n'
    printf -- '- Status: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.status')"
    printf -- '- Failure mode: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.failure_mode')"
    printf -- '- Summary: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.summary')"
    if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.error // empty')" != '' ]]; then
      printf -- '- Error: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.error')"
    fi
    if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.recommended_fix // empty')" != '' ]]; then
      printf -- '- Recommended fix: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.recommended_fix')"
    fi
    printf '\n## Unmet Goals\n\n'
    if [[ "$(printf '%s\n' "$recovery_json" | jq '.unmet_goals | length')" -gt 0 ]]; then
      printf '%s\n' "$recovery_json" | jq -r '.unmet_goals[] | "- " + .'
    else
      printf -- '- None recorded.\n'
    fi
    printf '\n## Evidence\n\n'
    if [[ "$(printf '%s\n' "$recovery_json" | jq '.evidence | length')" -gt 0 ]]; then
      printf '%s\n' "$recovery_json" | jq -r '.evidence[] | "- " + .'
    else
      printf -- '- No concrete evidence was captured.\n'
    fi
    printf '\n## Repairs\n\n'
    if [[ "$(printf '%s\n' "$recovery_json" | jq '.repairs | length')" -gt 0 ]]; then
      printf '%s\n' "$recovery_json" | jq -r '.repairs[] | "- " + .'
    else
      printf -- '- No automatic repair actions were deemed safe.\n'
    fi
    if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.agent_fix_prompt // empty')" != '' ]]; then
      printf '\n## Agent Fix Prompt\n\n'
      printf '%s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.agent_fix_prompt')"
    fi
  } > "$report_file"
}

# ── Advisory Completion Assessment ────────────────────────────────────────────
# This optional coding-agent pass only interprets ambiguous evidence. It cannot
# make an incomplete deterministic result successful; shell applies validated
# output conservatively inside the final gate.
_completion_assessment_json() {
  local ticket_file="$1" report_file="$2" verification_contract_json="$3" completion_report_json="$4" deterministic_gate_json="$5"
  local assessment_worktree="${6:-${INTEGRATION_DIR:-$PROJECT_ROOT}}"
  local report_dir request_file output_file prompt_file log_file

  if [[ -z "${SELECTED_CODING_AGENT:-}" || -z "${PROJECT_ROOT:-}" || -z "${ORCHESTRATOR_ROOT:-}" || ! -f "$ticket_file" ]]; then
    _agent_task_completion_default_json
    return 0
  fi

  report_dir="$(_agent_task_next_dir 'completion_assessment')"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/agent.log"
  [[ -n "$assessment_worktree" && -d "$assessment_worktree" ]] || assessment_worktree="${INTEGRATION_DIR:-$PROJECT_ROOT}"

  mkdir -p "$report_dir"
  jq -n \
    --slurpfile ticket "$ticket_file" \
    --arg project_root "$assessment_worktree" \
    --arg worktree "$assessment_worktree" \
    --arg completion_report_file "$report_file" \
    --arg project_context_file "$(_shared_project_context_current_file)" \
    --arg project_context_metadata_file "$(_shared_project_context_metadata_file)" \
    --arg spec_file "$(_shared_spec_file)" \
    --arg adapter_guide_file "${SELECTED_ADAPTER_GUIDE_FILE:-}" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson completion_report "$completion_report_json" \
    --argjson deterministic_gate "$deterministic_gate_json" \
    '{
      task:"completion_assessment",
      project_root:$project_root,
      worktree:$worktree,
      project_context_file:$project_context_file,
      project_context_metadata_file:$project_context_metadata_file,
      spec_file:$spec_file,
      adapter_guide_file:$adapter_guide_file,
      completion_report_file:$completion_report_file,
      ticket:$ticket[0],
      verification_contract:$verification_contract,
      completion_report:$completion_report,
      deterministic_gate:$deterministic_gate
    }' > "$request_file"

  if ! _agent_task_run \
    'completion_assessment' \
    "$(_agent_task_completion_prompt_asset)" \
    "$request_file" "$output_file" "$prompt_file" "$log_file" "$assessment_worktree" "${SYNTHESIS_TIMEOUT:-300}"; then
    :
  fi
  _agent_task_validate_completion_assessment "$output_file"
}

# ── Final Completion Gate ─────────────────────────────────────────────────────
_completion_contract_gate_json() {
  local ticket_file="$1"
  local report_file="$2"
  local assessment_worktree="${3:-${INTEGRATION_DIR:-$PROJECT_ROOT}}"
  local frozen_verification_contract="${4:-}"
  local verification_contract=""
  local completion_report=""
  local phase_meta_json=""
  local host_runtime=""
  local available_proof_runtimes=""
  local completion_mode=""
  local target_runtime=""
  local completion_verdict=""
  local acceptance_unmet='[]'
  local proof_unmet='[]'
  local remaining_gaps='[]'
  local disallowed_hits='[]'
  local report_text=""
  local requires_manual_follow_up='false'
  local proof_status='not_required'
  local unresolved_language='false'
  local implementation_status='incomplete'
  local local_verification_status='not_run'
  local proof_phase_status='not_run'
  local cleanup_status='not_run'
  local block_classification=""
  local commit_candidate='false'
  local status=''
  local reason=''
  local summary=''
  local recommended_fix=''
  local agent_fix_prompt=''
  local recommended_next_step=''
  local deterministic_gate_json=''
  local completion_assessment_json=''

  if [[ -n "$frozen_verification_contract" ]]; then
    jq -e 'type == "object"' >/dev/null 2>&1 <<< "$frozen_verification_contract" \
      || _error 'Completion gate received an invalid frozen verification contract.'
    verification_contract="$(printf '%s\n' "$frozen_verification_contract" | jq -c '.')"
  else
    verification_contract="$(_ticket_verification_contract_json "$ticket_file")"
  fi
  completion_report="$(_read_completion_report_json "$report_file")"
  phase_meta_json="$(_completion_phase_metadata_json "$completion_report" "$verification_contract")"
  host_runtime="$(_current_host_runtime)"
  available_proof_runtimes="$(_available_proof_runtimes_text)"
  completion_mode="$(printf '%s\n' "$verification_contract" | jq -r '.completion_mode // "local_only"')"
  target_runtime="$(printf '%s\n' "$verification_contract" | jq -r '.target_runtime // "'"$host_runtime"'"')"
  completion_verdict="$(printf '%s\n' "$completion_report" | jq -r '.verdict // "incomplete"')"
  requires_manual_follow_up="$(printf '%s\n' "$completion_report" | jq -r '.requires_manual_follow_up // false')"
  implementation_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.implementation_status // "incomplete"')"
  local_verification_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.local_verification_status // "not_run"')"
  proof_phase_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.proof_phase_status // "not_run"')"
  cleanup_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.cleanup_status // "not_run"')"
  block_classification="$(printf '%s\n' "$phase_meta_json" | jq -r '.block_classification // empty')"
  acceptance_unmet="$(printf '%s\n' "$completion_report" | jq -c '[.acceptance[]? | select(.status != "passed") | .criterion]')"
  proof_unmet="$(printf '%s\n' "$completion_report" | jq -c '[.proof[]? | select(.status != "passed") | .requirement]')"
  remaining_gaps="$(printf '%s\n' "$completion_report" | jq -c '.remaining_gaps // []')"
  report_text="$(printf '%s\n' "$completion_report" | jq -r '[.. | strings] | join("\n") | ascii_downcase')"

  if [[ "$implementation_status" == 'complete' && "$local_verification_status" == 'passed' ]]; then
    commit_candidate='true'
  fi

  if printf '%s\n' "$report_text" | grep -Eqi '(manual windows follow-up|manual follow-up|prototype seam|still needs real .*confirmation|needs real .*shell|needs target runtime)'; then
    unresolved_language='true'
  fi

  disallowed_hits="$(_completion_disallowed_hits_json "$completion_report" "$verification_contract")"

  if [[ "$completion_mode" == 'target_runtime_required' && "$(_proof_runtime_available "$target_runtime")" != 'true' ]]; then
    proof_status='pending_target_runtime'
    proof_unmet=$(jq -nc \
      --argjson unmet "$proof_unmet" \
      --argjson required_proof "$(printf '%s\n' "$verification_contract" | jq -c '.required_proof // []')" \
      '($unmet + $required_proof) | unique')
    status='blocked'
    reason='target_runtime_verification_missing'
    summary="Ticket requires proof on ${target_runtime}, but the available proof runtimes are ${available_proof_runtimes}."
    recommended_next_step='await_target_runtime'
    block_classification='host_mismatch'
    completion_verdict='blocked'
    proof_phase_status='blocked'
  elif [[ "$(printf '%s\n' "$proof_unmet" | jq 'length')" -gt 0 || "$proof_phase_status" == 'failed' ]]; then
    proof_status='failed'
  elif [[ "$proof_phase_status" == 'blocked' ]]; then
    proof_status='blocked'
  elif [[ "$completion_mode" == 'target_runtime_required' || "$(printf '%s\n' "$verification_contract" | jq '.required_proof | length')" -gt 0 ]]; then
    proof_status='passed'
  fi

  if [[ "$(printf '%s\n' "$disallowed_hits" | jq 'length')" -gt 0 ]]; then
    proof_unmet=$(jq -nc --argjson unmet "$proof_unmet" --argjson hits "$disallowed_hits" '
      ($unmet + ($hits | map("Disallowed substitution reported: " + .))) | unique
    ')
    proof_status='failed'
  fi

  if [[ "$completion_verdict" == 'blocked' && "$reason" != 'target_runtime_verification_missing' ]]; then
    proof_unmet=$(jq -nc \
      --argjson unmet "$proof_unmet" \
      --argjson required_proof "$(printf '%s\n' "$verification_contract" | jq -c '.required_proof // []')" \
      '($unmet + $required_proof) | unique')
    case "$block_classification" in
      proof_harness_failure)
        status='blocked'
        reason='proof_harness_failure'
        summary='Implementation appears complete, but the proof harness failed before target-runtime proof could settle.'
        recommended_next_step='retry_continue'
        proof_status='blocked'
        ;;
      proof_inconclusive)
        status='blocked'
        reason='proof_inconclusive'
        summary='Implementation appears complete, but the target-runtime proof was inconclusive.'
        recommended_next_step='retry_continue'
        proof_status='blocked'
        ;;
      external_blocker)
        status='blocked'
        reason='external_blocker'
        summary='The ticket is blocked on an external proof dependency or environment constraint.'
        recommended_next_step='manual_review'
        proof_status='blocked'
        ;;
      permission_required)
        status='blocked'
        reason='capability_request_pending'
        summary='The worker needs command permission from g8ldfish before it can continue.'
        recommended_next_step='await_approval'
        proof_status='blocked'
        ;;
      bootstrap_required)
        status='blocked'
        reason='capability_request_pending'
        summary='The worker needs g8ldfish bootstrap help before it can continue.'
        recommended_next_step='await_bootstrap'
        proof_status='blocked'
        ;;
      runtime_required)
        status='blocked'
        reason='capability_request_pending'
        summary='The worker needs the required target runtime before it can continue.'
        recommended_next_step='await_runtime'
        proof_status='blocked'
        ;;
      product_behavior_failed)
        status='failed'
        reason='product_behavior_failed'
        summary='Target-runtime proof ran, but the actual product behavior did not satisfy the ticket promise.'
        recommended_next_step='retry_continue'
        proof_status='failed'
        ;;
      *)
        status='blocked'
        reason='external_blocker'
        summary='Worker reported the ticket is blocked before target-runtime proof could be completed.'
        recommended_next_step='manual_review'
        proof_status='blocked'
        ;;
    esac
  fi

  if [[ "$implementation_status" == 'complete' && "$local_verification_status" != 'passed' ]]; then
    status='failed'
    if [[ "$local_verification_status" == 'failed' ]]; then
      reason='worker_verify_failed'
      summary='Implementation finished, but local verification reported a failure against the current candidate.'
      recommended_next_step='retry_fresh'
    else
      reason='worker_verify_required'
      summary='Implementation finished, but local verification still needs a dedicated verify pass.'
      recommended_next_step='retry_continue'
    fi
  elif [[ "$status" != 'blocked' && "$status" != 'failed' ]] && [[ \
    "$completion_verdict" != 'complete' \
    || "$(printf '%s\n' "$acceptance_unmet" | jq 'length')" -gt 0 \
    || "$(printf '%s\n' "$proof_unmet" | jq 'length')" -gt 0 \
    || "$requires_manual_follow_up" == 'true' \
    || "$unresolved_language" == 'true' \
    || "$cleanup_status" == 'incomplete' ]]; then
    status='failed'
    if [[ "$block_classification" == 'product_behavior_failed' || "$proof_phase_status" == 'failed' ]]; then
      reason='product_behavior_failed'
      summary='Target-runtime proof ran, but the actual product behavior still failed.'
    else
      reason='acceptance_incomplete'
      summary='Completion report did not satisfy acceptance, proof, or cleanup obligations.'
    fi
    recommended_next_step='retry_continue'
  fi

  if [[ "$status" != 'blocked' && "$status" != 'failed' ]]; then
    status='success'
    reason=''
    summary='Worker verification and completion-contract checks passed.'
    recommended_next_step='integrate'
  fi

  deterministic_gate_json="$(jq -nc \
    --arg status "$status" \
    --arg reason "$reason" \
    --arg summary "$summary" \
    --arg recommended_next_step "$recommended_next_step" \
    --arg proof_status "$proof_status" \
    --argjson unmet_acceptance "$acceptance_unmet" \
    --argjson unmet_proof "$proof_unmet" \
    '{
      status:$status,
      reason:$reason,
      summary:$summary,
      recommended_next_step:$recommended_next_step,
      proof_status:$proof_status,
      unmet_acceptance:$unmet_acceptance,
      unmet_proof:$unmet_proof
    }')"
  if [[ "$status" == 'success' || "$reason" == 'acceptance_incomplete' || "$reason" == 'product_behavior_failed' ]]; then
    completion_assessment_json="$(_completion_assessment_json "$ticket_file" "$report_file" "$verification_contract" "$completion_report" "$deterministic_gate_json" "$assessment_worktree")"
  else
    completion_assessment_json="$(_agent_task_completion_default_json)"
  fi
  if [[ "$(printf '%s\n' "$completion_assessment_json" | jq -r '.ok // false')" == 'true' ]]; then
    local assessed_status assessed_reason_code assessed_reason assessed_summary assessed_recommended_fix assessed_agent_fix_prompt assessed_next_step assessed_proof_status
    local assessed_acceptance_unmet assessed_proof_unmet

    assessed_status="$(printf '%s\n' "$completion_assessment_json" | jq -r '.status')"
    assessed_reason_code="$(printf '%s\n' "$completion_assessment_json" | jq -r '.reason_code // empty')"
    assessed_reason="$(printf '%s\n' "$completion_assessment_json" | jq -r '.reason // empty')"
    assessed_summary="$(printf '%s\n' "$completion_assessment_json" | jq -r '.summary // empty')"
    assessed_recommended_fix="$(printf '%s\n' "$completion_assessment_json" | jq -r '.recommended_fix // empty')"
    assessed_agent_fix_prompt="$(printf '%s\n' "$completion_assessment_json" | jq -r '.agent_fix_prompt // empty')"
    assessed_next_step="$(printf '%s\n' "$completion_assessment_json" | jq -r '.recommended_next_step // empty')"
    assessed_proof_status="$(printf '%s\n' "$completion_assessment_json" | jq -r '.proof_status // empty')"
    assessed_acceptance_unmet="$(printf '%s\n' "$completion_assessment_json" | jq -c '.unmet_acceptance // []')"
    assessed_proof_unmet="$(printf '%s\n' "$completion_assessment_json" | jq -c '.unmet_proof // []')"

    acceptance_unmet="$(jq -nc --argjson current "$acceptance_unmet" --argjson assessed "$assessed_acceptance_unmet" '($current + $assessed) | unique')"
    proof_unmet="$(jq -nc --argjson current "$proof_unmet" --argjson assessed "$assessed_proof_unmet" '($current + $assessed) | unique')"
    if [[ "$status" == 'success' && ( "$assessed_status" == 'blocked' || "$assessed_status" == 'failed' ) ]]; then
      status="$assessed_status"
      reason="$assessed_reason_code"
      summary="${assessed_summary:-${assessed_reason:-Completion assessment found unresolved acceptance or proof risk.}}"
      recommended_fix="$assessed_recommended_fix"
      agent_fix_prompt="$assessed_agent_fix_prompt"
      recommended_next_step="${assessed_next_step:-manual_review}"
      if [[ -n "$assessed_proof_status" ]]; then
        proof_status="$assessed_proof_status"
      fi
    elif [[ "$status" == 'failed' \
      && ( "$reason" == 'acceptance_incomplete' || "$reason" == 'product_behavior_failed' ) \
      && "$assessed_status" == 'failed' \
      && ( "$assessed_reason_code" == 'acceptance_incomplete' || "$assessed_reason_code" == 'product_behavior_failed' ) ]]; then
      reason="$assessed_reason_code"
      summary="${assessed_summary:-${assessed_reason:-$summary}}"
      recommended_fix="$assessed_recommended_fix"
      agent_fix_prompt="$assessed_agent_fix_prompt"
      recommended_next_step="${assessed_next_step:-retry_continue}"
      if [[ -n "$assessed_proof_status" ]]; then
        proof_status="$assessed_proof_status"
      fi
    fi
  fi

  if [[ "$status" != 'success' && -z "$recommended_fix" ]]; then
    case "$reason" in
      product_behavior_failed)
        recommended_fix='Correct the product behavior described below, add a regression check for the uncovered case, and retry the ticket.'
        ;;
      acceptance_incomplete)
        recommended_fix='Complete the unmet acceptance requirements, record concrete verification evidence, and retry the ticket.'
        ;;
      proof_harness_failure|proof_inconclusive)
        recommended_fix='Repair or strengthen the proof path, then rerun verification without replacing real runtime evidence with a stub or replay.'
        ;;
      *)
        recommended_fix='Resolve the reported blocker, verify the affected behavior, and retry the ticket.'
        ;;
    esac
  fi
  if [[ "$status" != 'success' && -z "$agent_fix_prompt" ]]; then
    local ticket_id ticket_title assessment_detail unmet_acceptance_text unmet_proof_text
    ticket_id="$(jq -r '.id // "unknown"' "$ticket_file")"
    ticket_title="$(jq -r '.title // "Untitled ticket"' "$ticket_file")"
    assessment_detail="$(printf '%s\n' "$completion_assessment_json" | jq -r '.reason // empty')"
    unmet_acceptance_text="$(printf '%s\n' "$acceptance_unmet" | jq -r 'if length == 0 then "None recorded." else map("- " + .) | join("\n") end')"
    unmet_proof_text="$(printf '%s\n' "$proof_unmet" | jq -r 'if length == 0 then "None recorded." else map("- " + .) | join("\n") end')"
    agent_fix_prompt="$(printf 'Fix g8ldfish ticket %s: %s.\n\nWhat happened:\n%s\n\nDetailed assessment:\n%s\n\nUnmet acceptance:\n%s\n\nUnmet proof:\n%s\n\nMake the smallest product or proof-harness correction that resolves this failure. Add a durable regression check for the uncovered case, rerun the required verification, and report only evidence you actually observed.' \
      "$ticket_id" "$ticket_title" "$summary" "${assessment_detail:-No additional assessment detail was recorded.}" "$unmet_acceptance_text" "$unmet_proof_text")"
  fi

  jq -n \
    --arg status "$status" \
    --arg reason "$reason" \
    --arg phase "$(if [[ "$status" == 'blocked' ]]; then printf 'blocked'; else printf 'verify'; fi)" \
    --arg summary "$summary" \
    --arg recommended_fix "$recommended_fix" \
    --arg agent_fix_prompt "$agent_fix_prompt" \
    --arg recommended_next_step "$recommended_next_step" \
    --arg completion_verdict "${completion_verdict:-incomplete}" \
    --arg proof_status "$proof_status" \
    --arg report_file "$report_file" \
    --arg implementation_status "$implementation_status" \
    --arg local_verification_status "$local_verification_status" \
    --arg cleanup_status "$cleanup_status" \
    --arg block_classification "${block_classification:-}" \
    --argjson commit_candidate "$(if [[ "$commit_candidate" == 'true' ]]; then printf 'true'; else printf 'false'; fi)" \
    --argjson provisional_integration 'false' \
    --argjson verification_contract "$verification_contract" \
    --argjson completion_report "$completion_report" \
    --argjson unmet_acceptance "$acceptance_unmet" \
    --argjson unmet_proof "$proof_unmet" \
    --argjson advisory_assessment "$completion_assessment_json" \
    '{
      status:$status,
      reason:$reason,
      phase:$phase,
      summary:$summary,
      recommended_fix:(if $recommended_fix == "" then null else $recommended_fix end),
      agent_fix_prompt:(if $agent_fix_prompt == "" then null else $agent_fix_prompt end),
      recommended_next_step:$recommended_next_step,
      completion_verdict:$completion_verdict,
      proof_status:$proof_status,
      implementation_status:$implementation_status,
      local_verification_status:$local_verification_status,
      cleanup_status:$cleanup_status,
      block_classification:(if $block_classification == "" then null else $block_classification end),
      commit_candidate:$commit_candidate,
      provisional_integration:$provisional_integration,
      completion_report_file:$report_file,
      verification_contract:$verification_contract,
      completion_report:$completion_report,
      unmet_acceptance:$unmet_acceptance,
      unmet_proof:$unmet_proof,
      advisory_assessment:(if ($advisory_assessment.ok // false) then $advisory_assessment else null end)
    }'
}
