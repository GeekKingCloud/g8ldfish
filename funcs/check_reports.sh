#!/usr/bin/env bash
# check_reports.sh — deterministic diagnosis and bounded check recovery helpers

# ── Run Selection ─────────────────────────────────────────────────────────────
_check_normalize_run_selector() {
  local selector="${1:-latest}"
  case "$selector" in
    latest)
      printf 'latest\n'
      ;;
    ''|*[!0-9]*)
      return 1
      ;;
    *)
      printf '%03d\n' "$((10#$selector))"
      ;;
  esac
}

_check_run_selector() {
  local selector="${1:-latest}" run_id

  if [[ "$selector" == 'latest' ]]; then
    run_id="$(_latest_run_id)"
    [[ -n "$run_id" ]] || _error 'No previous runs found.'
    printf '%s\n' "$run_id"
    return 0
  fi

  printf '%s\n' "$selector"
}

# ── Deterministic Next Steps ──────────────────────────────────────────────────
# `g8ldfish check` may include agent-written diagnosis, but the command
# recommendations stay deterministic so JSON consumers get predictable actions.
_check_issue_next_step() {
  local run_id="$1" issue_json="$2"
  local id reason recommended category

  id="$(printf '%s\n' "$issue_json" | jq -r '.id // empty')"
  reason="$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')"
  recommended="$(printf '%s\n' "$issue_json" | jq -r '.recommended_next_step // empty')"
  category="$(printf '%s\n' "$issue_json" | jq -r '.category // empty')"

  case "$recommended:$reason:$category" in
    *:summary_missing:*)
      printf 'g8ldfish resume %s' "$run_id"
      ;;
    *timeout*:*:*|*:agent_timed_out:*|*:worker_verify_timed_out:*|*:independent_verify_timed_out:*|*:integration_verify_timed_out:*)
      if [[ -n "$id" ]]; then
        printf 'g8ldfish retry %s' "$run_id"
      else
        printf 'g8ldfish resume %s' "$run_id"
      fi
      ;;
    retry_continue:*:*|retry_fresh:*:*)
      if [[ -n "$id" ]]; then
        printf 'g8ldfish retry %s' "$run_id"
      else
        printf 'g8ldfish resume %s' "$run_id"
      fi
      ;;
    fix_coding_agent_access:*:*|*:coding_agent_unavailable:*)
      if [[ -n "$id" ]]; then
        printf 'g8ldfish retry %s' "$run_id"
      else
        printf 'g8ldfish resume %s' "$run_id"
      fi
      ;;
    await_dependencies:*:*|*:await_dependencies:*)
      printf 'g8ldfish resume %s' "$run_id"
      ;;
    await_approval:*:*|*:capability_request_pending:*)
      printf 'g8ldfish resume %s' "$run_id"
      ;;
    await_runtime:*:*|await_target_runtime:*:*)
      printf 'g8ldfish resume %s' "$run_id"
      ;;
    *:final_review_stale:*|*:final_review_unconfirmed:*)
      printf 'g8ldfish check %s --fix' "$run_id"
      ;;
    manual_review:*:*|*:manual_review:*)
      if [[ -n "$id" ]]; then
        printf 'g8ldfish retry %s' "$run_id"
      else
        printf 'g8ldfish resume %s' "$run_id"
      fi
      ;;
    repair_then_retry:*:*)
      if [[ -n "$id" ]]; then
        printf 'g8ldfish retry %s' "$run_id"
      else
        printf 'g8ldfish resume %s' "$run_id"
      fi
      ;;
    proof_blocked:*:*)
      printf 'g8ldfish check %s --fix' "$run_id"
      ;;
    *)
      if [[ "$category" == 'blocked' ]]; then
        printf 'g8ldfish resume %s' "$run_id"
      elif [[ -n "$id" ]]; then
        printf 'g8ldfish retry %s' "$run_id"
      else
        printf 'g8ldfish resume %s' "$run_id"
      fi
      ;;
  esac
}

_check_completed_review_command() {
  local run_id="$1" report_json="$2"
  local branch base_commit trust_file revision quoted_revision

  trust_file="$(_run_finalization_trust_file_for_id "$run_id")"
  if _run_finalization_trust_json_is_valid "$trust_file" "$run_id"; then
    branch="$(_jq_text '.integration_branch' "$trust_file")"
    base_commit="$(_jq_text '.base.commit' "$trust_file")"
  else
    branch=''
    base_commit=''
  fi
  if [[ "$base_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] \
    && git -C "$PROJECT_ROOT" check-ref-format "refs/heads/$branch" >/dev/null 2>&1; then
    revision="$base_commit..refs/heads/$branch"
    printf -v quoted_revision '%q' "$revision"
    printf 'git log --oneline --decorate %s --' "$quoted_revision"
  else
    printf 'git status --short --branch'
  fi
}

# ── Run Report Assembly ───────────────────────────────────────────────────────
_check_issue_recommended_fix() {
  local issue_json="$1" reason category

  if [[ "$(printf '%s\n' "$issue_json" | jq -r '.recommended_fix // empty')" != '' ]]; then
    printf '%s\n' "$issue_json" | jq -r '.recommended_fix'
    return 0
  fi

  reason="$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')"
  category="$(printf '%s\n' "$issue_json" | jq -r '.category // empty')"
  case "$reason:$category" in
    agent_timed_out:*|worker_verify_timed_out:*|independent_verify_timed_out:*|integration_verify_timed_out:*)
      printf 'Retry only this ticket with the preserved failure evidence and a larger time budget.\n'
      ;;
    coding_agent_unavailable:*)
      printf 'Restore the configured coding-agent command or route, then retry only this ticket.\n'
      ;;
    await_dependencies:*)
      printf 'Complete or retry the unfinished dependencies, then resume this run.\n'
      ;;
    capability_request_pending:*)
      printf 'Resolve the recorded capability approval without bypassing it, then resume this run.\n'
      ;;
    summary_missing:*)
      printf 'Correct the startup or adapter failure recorded in the run artifacts, then resume this run.\n'
      ;;
    *:blocked)
      printf 'Clear the recorded blocker without weakening its gate, then resume this run.\n'
      ;;
    *)
      printf 'Correct the recorded failure using the preserved run evidence, then retry only the affected ticket.\n'
      ;;
  esac
}

_check_issue_what_tried() {
  local issue_json="$1" attempts

  if [[ "$(printf '%s\n' "$issue_json" | jq -r '.what_tried // .what_goldfish_tried // empty')" != '' ]]; then
    printf '%s\n' "$issue_json" | jq -r '.what_tried // .what_goldfish_tried'
    return 0
  fi

  attempts="$(printf '%s\n' "$issue_json" | jq -r '.evidence.automated_repair_attempts // .attempt // 0')"
  if [[ "$attempts" =~ ^[0-9]+$ && "$attempts" -gt 0 ]]; then
    printf 'Goldfish made %s automatic attempt(s) and preserved the resulting evidence.\n' "$attempts"
  elif [[ "$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')" == 'await_dependencies' ]]; then
    printf 'Goldfish deferred this ticket instead of running it before its dependencies completed.\n'
  else
    printf 'Goldfish preserved the run state and available failure evidence for diagnosis.\n'
  fi
}

_check_issue_what_remains() {
  local issue_json="$1" recommended_fix="$2" remaining

  remaining="$(printf '%s\n' "$issue_json" | jq -r '
    [(.unmet_acceptance // [])[], (.unmet_proof // [])[]]
    | map(select(type == "string" and . != ""))
    | unique
    | join(" ")
  ')"
  if [[ -n "$remaining" ]]; then
    printf '%s\n' "$remaining"
  elif [[ "$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')" == 'await_dependencies' ]]; then
    printf 'The unfinished dependencies must complete before this ticket can continue.\n'
  else
    printf '%s\n' "$recommended_fix"
  fi
}

_check_issue_agent_fix_prompt() {
  local run_id="$1" issue_json="$2" recommended_fix="$3" next_command="$4"
  local existing id title what_happened

  existing="$(printf '%s\n' "$issue_json" | jq -r '.agent_fix_prompt // empty')"
  if [[ -n "$existing" ]]; then
    printf '%s\n' "$existing"
    return 0
  fi

  id="$(printf '%s\n' "$issue_json" | jq -r '.id // empty')"
  title="$(printf '%s\n' "$issue_json" | jq -r '.title // empty')"
  what_happened="$(printf '%s\n' "$issue_json" | jq -r '(.what_happened // .summary // "") as $text | if ($text | type) == "string" and $text != "" then $text else "The run recorded an unresolved issue." end')"
  if [[ -n "$id" ]]; then
    printf 'Diagnose g8ldfish ticket %s (%s) in run %s. What happened: %s Recommended fix: %s Preserve repository instructions and existing evidence, make only the smallest valid repair in the correct checkout, verify it, then run: %s\n' \
      "$id" "${title:-untitled}" "$run_id" "$what_happened" "$recommended_fix" "$next_command"
  else
    printf 'Diagnose g8ldfish run %s using its recorded state and runtime artifacts. What happened: %s Recommended fix: %s Do not weaken schema or safety checks. After the repair, run: %s\n' \
      "$run_id" "$what_happened" "$recommended_fix" "$next_command"
  fi
}

_check_normalize_issue_json() {
  local run_id="$1" issue_json="$2"
  local what_happened what_tried what_remains recommended_fix agent_fix_prompt next_command

  what_happened="$(printf '%s\n' "$issue_json" | jq -r '(.what_happened // .summary // "") as $text | if ($text | type) == "string" and $text != "" then $text else "The run recorded an unresolved issue." end')"
  recommended_fix="$(_check_issue_recommended_fix "$issue_json")"
  what_tried="$(_check_issue_what_tried "$issue_json")"
  what_remains="$(_check_issue_what_remains "$issue_json" "$recommended_fix")"
  next_command="$(_check_issue_next_step "$run_id" "$issue_json")"
  agent_fix_prompt="$(_check_issue_agent_fix_prompt "$run_id" "$issue_json" "$recommended_fix" "$next_command")"

  if [[ "$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')" =~ ^(proof_inconclusive|proof_harness_failure)$ ]] \
    && [[ "$(printf '%s\n' "$issue_json" | jq -r '.implementation_status // empty')" == 'complete' ]]; then
    what_happened='The code was completed and saved, but Goldfish could not confirm all required behavior. No work was lost.'
    what_tried="$(printf '%s\n' "$issue_json" | jq -r '
      "Goldfish completed " + ((.implementation_attempts // .attempt // 0) | tostring)
      + " implementation attempt(s) and used " + ((.proof_repair_attempts_used // 0) | tostring)
      + " of " + ((.proof_repair_attempts_allowed // 0) | tostring) + " proof repair attempt(s)."
    ')"
  fi

  printf '%s\n' "$issue_json" | jq -c \
    --arg what_happened "$what_happened" \
    --arg what_tried "$what_tried" \
    --arg what_remains "$what_remains" \
    --arg recommended_fix "$recommended_fix" \
    --arg agent_fix_prompt "$agent_fix_prompt" \
    --arg next_command "$next_command" \
    '. as $issue | $issue + {
      what_happened:$what_happened,
      what_tried:$what_tried,
      what_remains:$what_remains,
      recommended_fix:$recommended_fix,
      agent_fix_prompt:$agent_fix_prompt,
      next_command:$next_command,
      auto_fixable:false,
      automatic_proof_repair_available: (
        (($issue.reason // "") == "proof_inconclusive" or ($issue.reason // "") == "proof_harness_failure")
        and (($issue.implementation_status // "") == "complete")
        and (($issue.local_verification_status // "") == "passed")
        and ((($issue.unmet_proof // []) | length) > 0)
        and (($issue.recommended_next_step // "") == "retry_continue"
          or (($issue.recommended_next_step // "") == "proof_blocked" and ($issue.provisional_integration // false) == true))
        and (($issue.requires_manual_follow_up // false) != true)
        and ((($issue.block_classification // "unknown")
          | IN("host_mismatch", "product_behavior_failed", "external_blocker", "permission_required", "bootstrap_required", "runtime_required")) | not)
        and (($issue.proof_repair_attempts_used // 0) < ($issue.proof_repair_attempts_allowed // 0))
      )
    }'
}

_check_fail_closed_readiness_json() {
  local run_id="$1" report_json="$2"
  local ready reviewed_commit review_status branch branch_head run_dir state_file state_ready state_reviewed state_review_status
  local spec_file spec_json spec_reviewed spec_status spec_accomplished pr_message_file stale_reason=''

  ready="$(printf '%s\n' "$report_json" | jq -r '.ready_for_pr // false')"
  run_dir="$(_orchestrator_runs_root)/$run_id"
  state_file="$run_dir/state.json"
  spec_file="$run_dir/spec-reevaluation.json"
  pr_message_file="$run_dir/pr-message.md"
  state_ready="$(if [[ -f "$state_file" ]]; then _jq_text '.ready_for_pr // false' "$state_file" 2>/dev/null || true; fi)"
  if [[ "$ready" != 'true' && "$state_ready" != 'true' ]]; then
    printf '%s\n' "$report_json"
    return 0
  fi

  reviewed_commit="$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.reviewed_commit_sha // empty')"
  review_status="$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.status // empty')"
  branch="$(printf '%s\n' "$report_json" | jq -r '.summary.integration_branch // .integration_branch // empty')"
  branch_head="$(if [[ -n "$branch" ]]; then git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$branch^{commit}" 2>/dev/null || true; fi)"
  state_reviewed="$(if [[ -f "$state_file" ]]; then _jq_text '.run_verification.spec_reevaluation.reviewed_commit_sha // empty' "$state_file" 2>/dev/null || true; fi)"
  state_review_status="$(if [[ -f "$state_file" ]]; then _jq_text '.run_verification.spec_reevaluation.status // empty' "$state_file" 2>/dev/null || true; fi)"
  spec_json="$(if [[ -f "$spec_file" ]]; then jq -c 'select(type == "object")' "$spec_file" 2>/dev/null || true; fi)"
  spec_reviewed="$(if [[ -n "$spec_json" ]]; then printf '%s\n' "$spec_json" | jq -r '.reviewed_commit_sha // empty'; fi)"
  spec_status="$(if [[ -n "$spec_json" ]]; then printf '%s\n' "$spec_json" | jq -r '.status // empty'; fi)"
  spec_accomplished="$(if [[ -n "$spec_json" ]]; then printf '%s\n' "$spec_json" | jq -r '.goal_accomplished // false'; fi)"

  if [[ "$ready" != 'true' && "$state_ready" == 'true' ]]; then
    stale_reason='Run state claims PR readiness while the authoritative summary does not.'
  elif [[ ! "$reviewed_commit" =~ ^[0-9a-fA-F]{40,64}$ ]]; then
    stale_reason='The ready result does not record the exact commit reviewed by the final gate.'
  elif [[ "$review_status" != 'accomplished' ]]; then
    stale_reason='The ready result does not record an accomplished final review.'
  elif [[ "$branch_head" != "$reviewed_commit" ]]; then
    stale_reason='The integration branch moved after final review, so the stored ready result is stale.'
  elif ! _run_finalization_trust_matches "$run_id" "$branch" "$reviewed_commit"; then
    stale_reason='The ready integration branch no longer matches the immutable run finalization trust.'
  elif [[ "$state_ready" != 'true' || "$state_reviewed" != "$reviewed_commit" || "$state_review_status" != "$review_status" ]]; then
    stale_reason='Run state and summary do not agree on the exact ready commit.'
  elif [[ -z "$spec_json" || "$spec_reviewed" != "$reviewed_commit" || "$spec_status" != "$review_status" || "$spec_accomplished" != 'true' ]]; then
    stale_reason='The canonical final-review JSON does not agree with the ready summary and state.'
  elif [[ ! -f "$pr_message_file" ]] || ! grep -Fqx -- "- Reviewed commit: $reviewed_commit" "$pr_message_file" \
    || ! grep -Fqx -- '- Ready for PR: true' "$pr_message_file"; then
    stale_reason='The PR artifact does not confirm the exact commit recorded by final review.'
  fi

  if [[ -z "$stale_reason" ]]; then
    printf '%s\n' "$report_json"
    return 0
  fi

  printf '%s\n' "$report_json" | jq -c --arg reason "$stale_reason" '
    .ready_for_pr = false
    | .goal_status = "unconfirmed"
    | .spec_reevaluation.status = "unconfirmed"
    | .spec_reevaluation.goal_accomplished = false
    | .spec_reevaluation.why_not = (((.spec_reevaluation.why_not // []) + [$reason]) | unique)
    | .summary.ready_for_pr = false
    | .summary.goal_status = "unconfirmed"
    | .summary.spec_reevaluation = .spec_reevaluation
    | .issues = ((.issues // []) + [{
        id:null,
        title:"Final review readiness is stale",
        category:"failed",
        status:"failed",
        phase:"final_review",
        reason:"final_review_stale",
        summary:$reason,
        recommended_fix:"Restore the run integration branch to authoritative integrated evidence or record the new integrated result, then rerun bounded final review.",
        recommended_next_step:"rerun_final_review"
      }])
  '
}

_check_normalize_report_json() {
  local run_id="$1" report_json="$2"
  local issue_json normalized_issue issues_json='[]' normalized_report next_steps_json eligibility_json

  report_json="$(_check_fail_closed_readiness_json "$run_id" "$report_json")"
  while IFS= read -r issue_json; do
    [[ -n "$issue_json" ]] || continue
    normalized_issue="$(_check_normalize_issue_json "$run_id" "$issue_json")"
    issues_json="$(printf '%s\n%s\n' "$issues_json" "$normalized_issue" | jq -sc '.[0] + [.[1]]')"
  done < <(printf '%s\n' "$report_json" | jq -c '.issues[]?')

  normalized_report="$(printf '%s\n%s\n' "$report_json" "$issues_json" | jq -sc '.[0] + {issues:.[1]}')"
  next_steps_json="$(_check_next_steps_json "$run_id" "$normalized_report")"
  normalized_report="$(printf '%s\n%s\n' "$normalized_report" "$next_steps_json" | jq -sc '.[0] + {next_steps:.[1]}')"
  eligibility_json="$(_check_fix_eligibility_json "$run_id" "$normalized_report")"
  printf '%s\n%s\n%s\n' "$normalized_report" "$next_steps_json" "$eligibility_json" | jq -sc --arg run_id "$run_id" '
    .[0] as $report | .[1] as $next_steps | .[2] as $eligibility |
    ($report + {next_steps:$next_steps,fix_eligibility:$eligibility})
    | if ($eligibility.auto_fixable != true) then
        .next_steps |= map(
          if ((.reason // "") | test("^final_review_(unconfirmed|stale)$")) then
            .command = "git status --short --branch"
          else . end
        )
        | .issues |= map(
          if ((.reason // "") | test("^final_review_(unconfirmed|stale)$")) then
            .next_command = "git status --short --branch"
            | .agent_fix_prompt = ("Inspect g8ldfish run " + $run_id + " final-review and immutable trust artifacts. Resolve the ownership or evidence conflict without invoking bounded recovery again; then run: git status --short --branch")
          else . end
        )
      else . end
    | (.next_steps[0].command // ("g8ldfish resume " + $run_id)) as $next_command
    | if ((.recovery.status // "not_needed") != "not_needed") then
        .recovery += {
          what_happened:(if ((.recovery.what_happened // "") != "") then .recovery.what_happened else (.recovery.reason // .spec_reevaluation.summary // "Final review needs attention.") end),
          what_tried:(if ((.recovery.what_tried // "") != "") then .recovery.what_tried else (if ((.spec_reevaluation.final_review_attempts // 0) > 0) then ((.spec_reevaluation.final_review_attempts | tostring) + " final-review attempt(s) completed.") else "Goldfish preserved the run artifacts and generated recovery guidance." end) end),
          what_remains:(if ((.recovery.what_remains // "") != "") then .recovery.what_remains else (((.spec_reevaluation.why_not // []) | first) // .recovery.reason // "Final review still needs confirmation.") end),
          recommended_fix:(if ((.recovery.recommended_fix // "") != "") then .recovery.recommended_fix else "Repair the recorded final-review proof path and rerun the bounded check recovery." end),
          agent_fix_prompt:(
            if $eligibility.auto_fixable == true then
              if ((.recovery.agent_fix_prompt // "") != "") then .recovery.agent_fix_prompt else ("Inspect g8ldfish run " + $run_id + " final-review artifacts without modifying the wrong checkout. Repair only the bounded proof path, then run: g8ldfish check " + $run_id + " --fix") end
            else
              "Inspect g8ldfish run " + $run_id + " final-review and immutable trust artifacts. Resolve the ownership or evidence conflict without invoking bounded recovery again; then run: git status --short --branch"
            end
          ),
          next_command:$next_command,
          auto_fixable:$eligibility.auto_fixable
        }
      else . end
  '
}

_check_next_steps_json() {
  local run_id="$1" summary_json="$2"
  local steps_json='[]' issue_json step root_issue_count dependency_count issue_reason

  root_issue_count="$(printf '%s\n' "$summary_json" | jq '[.issues[]? | select((.reason // "") != "await_dependencies")] | length')"
  dependency_count="$(printf '%s\n' "$summary_json" | jq '[.issues[]? | select((.reason // "") == "await_dependencies")] | length')"

  if [[ "$root_issue_count" -eq 0 && "$dependency_count" -gt 0 ]]; then
    jq -nc --arg run_id "$run_id" --argjson waiting "$dependency_count" '[{
      ticket_id:null,
      category:"blocked",
      reason:"await_dependencies",
      recommended_next_step:"await_dependencies",
      command:("g8ldfish resume " + $run_id),
      waiting_ticket_count:$waiting
    }]'
    return 0
  fi

  while IFS= read -r issue_json; do
    [[ -n "$issue_json" ]] || continue
    issue_reason="$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')"
    if [[ "$root_issue_count" -gt 0 && "$issue_reason" == 'await_dependencies' ]]; then
      continue
    fi
    step="$(_check_issue_next_step "$run_id" "$issue_json")"
    steps_json="$(printf '%s\n%s\n' "$steps_json" "$issue_json" | jq -sc \
      --arg command "$step" \
      '.[0] as $existing | .[1] as $issue | $existing + [{
        ticket_id: ($issue.id // null),
        category: ($issue.category // "issue"),
        reason: ($issue.reason // ""),
        recommended_next_step: ($issue.recommended_next_step // ""),
        command: $command
      }]')"
  done < <(printf '%s\n' "$summary_json" | jq -c '.issues[]?')

  if [[ "$(printf '%s\n' "$steps_json" | jq 'length')" -eq 0 ]]; then
    case "$(printf '%s\n' "$summary_json" | jq -r '.status // empty')" in
      completed_pending_proof)
        steps_json="$(jq -nc --arg run_id "$run_id" '[{ticket_id:null,category:"run",reason:"pending_target_runtime_proof",recommended_next_step:"manual_target_proof",command:("g8ldfish resume " + $run_id)}]')"
        ;;
      completed)
        if [[ "$(printf '%s\n' "$summary_json" | jq -r '.ready_for_pr // false')" == 'true' ]]; then
          step="$(_check_completed_review_command "$run_id" "$summary_json")"
          steps_json="$(jq -nc --arg command "$step" '[{ticket_id:null,category:"run",reason:"completed",recommended_next_step:"review_pr",command:$command}]')"
        elif [[ "$(printf '%s\n' "$summary_json" | jq -r '.spec_reevaluation.status // empty')" == 'unconfirmed' ]]; then
          steps_json="$(jq -nc \
            --arg run_id "$run_id" \
            '[{ticket_id:null,category:"run",reason:"final_review_unconfirmed",recommended_next_step:"final_review_recovery",command:("g8ldfish check " + $run_id + " --fix")}]')"
        else
          steps_json='[{"ticket_id":null,"category":"run","reason":"completed","recommended_next_step":"inspect_branch","command":"git status --short --branch"}]'
        fi
        ;;
      active)
        steps_json="$(jq -nc --arg run_id "$run_id" '[{ticket_id:null,category:"run",reason:"active",recommended_next_step:"continue_run",command:("g8ldfish resume " + $run_id)}]')"
        ;;
      *)
        steps_json="$(jq -nc --arg run_id "$run_id" '[{ticket_id:null,category:"run",reason:"unknown",recommended_next_step:"resume_run",command:("g8ldfish resume " + $run_id)}]')"
        ;;
    esac
  fi

  printf '%s\n' "$steps_json"
}

# ── Canonical Diagnostic Artifacts ───────────────────────────────────────────
_check_canonical_regular_file_is_safe() {
  local file="$1" expected_root="$2"

  [[ -f "$file" && ! -L "$file" ]] || return 1
  _path_within_dir "$file" "$expected_root" || return 1
  ! _path_has_symlink_component_below_project "$file"
}

_check_json_object_file_is_safe() {
  local file="$1" expected_root="$2" artifact_kind="${3:-object}"

  _check_canonical_regular_file_is_safe "$file" "$expected_root" || return 1
  case "$artifact_kind" in
    summary)
      jq -e '
        def object_array: type == "array" and all(.[]; type == "object");
        def review_valid:
          . == null or (
            type == "object"
            and ((has("findings") | not) or (.findings | object_array))
          );
        def issue_valid:
          type == "object"
          and ((has("unmet_acceptance") | not) or ((.unmet_acceptance | type) == "array"))
          and ((has("unmet_proof") | not) or ((.unmet_proof | type) == "array"))
          and ((has("quality_review") | not) or (.quality_review | review_valid))
          and ((has("independent_verification") | not) or (.independent_verification | review_valid))
          and ((has("evidence") | not) or .evidence == null or ((.evidence | type) == "object"));
        type == "object"
        and ((has("issues") | not) or ((.issues | type) == "array" and all(.issues[]; issue_valid)))
        and ((has("processed") | not) or ((.processed | type) == "array"))
        and ((has("failed") | not) or ((.failed | type) == "array"))
        and ((has("blocked") | not) or ((.blocked | type) == "array"))
        and ((has("pending_proof") | not) or ((.pending_proof | type) == "array"))
        and ((has("approval_needed") | not) or ((.approval_needed | type) == "array"))
        and ((has("spec_reevaluation") | not) or .spec_reevaluation == null or (
          (.spec_reevaluation | type) == "object"
          and ((.spec_reevaluation | has("why_not") | not) or ((.spec_reevaluation.why_not | type) == "array"))
        ))
        and ((has("recovery") | not) or ((.recovery | type) == "object") or .recovery == null)
        and ((has("capability_preflight") | not) or ((.capability_preflight | type) == "object") or .capability_preflight == null)
        and ((has("stale_recovery") | not) or (
          (.stale_recovery | type) == "object"
          and ((.stale_recovery | has("items") | not) or ((.stale_recovery.items | type) == "array"))
          and ((.stale_recovery | has("errors") | not) or ((.stale_recovery.errors | type) == "array"))
        ))
      ' "$file" > /dev/null 2>&1
      ;;
    state)
      jq -e '
        def review_valid:
          . == null or (
            type == "object"
            and ((has("findings") | not) or ((.findings | type) == "array" and all(.findings[]; type == "object")))
          );
        def ticket_state_valid:
          type == "object"
          and ((has("history") | not) or ((.history | type) == "array" and all(.history[]; type == "object")))
          and ((has("worker") | not) or .worker == null or ((.worker | type) == "object"))
          and ((has("quality_review") | not) or (.quality_review | review_valid))
          and ((has("independent_verification") | not) or (.independent_verification | review_valid));
        type == "object"
        and ((has("tickets") | not) or ((.tickets | type) == "object" and all(.tickets[]; ticket_state_valid)))
        and ((has("run_verification") | not) or .run_verification == null or (
          (.run_verification | type) == "object"
          and ((.run_verification | has("spec_reevaluation") | not) or .run_verification.spec_reevaluation == null or ((.run_verification.spec_reevaluation | type) == "object"))
        ))
        and ((has("recovery") | not) or ((.recovery | type) == "object") or .recovery == null)
      ' "$file" > /dev/null 2>&1
      ;;
    result)
      jq -e '
        def object_array: type == "array" and all(.[]; type == "object");
        type == "object"
        and ((has("quality_review") | not) or ((.quality_review | type) == "object") or .quality_review == null)
        and ((has("quality_review") | not) or (.quality_review == null) or (.quality_review | has("findings") | not) or ((.quality_review.findings | type) == "array" and all(.quality_review.findings[]; type == "object")))
        and ((has("independent_verification") | not) or ((.independent_verification | type) == "object") or .independent_verification == null)
        and ((has("independent_verification") | not) or (.independent_verification == null) or (.independent_verification | has("findings") | not) or ((.independent_verification.findings | type) == "array" and all(.independent_verification.findings[]; type == "object")))
        and ((has("evidence") | not) or ((.evidence | type) == "object") or .evidence == null)
        and ((has("unmet_acceptance") | not) or ((.unmet_acceptance | type) == "array"))
        and ((has("unmet_proof") | not) or ((.unmet_proof | type) == "array"))
      ' "$file" > /dev/null 2>&1
      ;;
    completion_report)
      jq -e '
        type == "object"
        and ((has("acceptance") | not) or ((.acceptance | type) == "array" and all(.acceptance[]; type == "object")))
        and ((has("proof") | not) or ((.proof | type) == "array" and all(.proof[]; type == "object")))
        and ((has("remaining_gaps") | not) or ((.remaining_gaps | type) == "array"))
        and ((has("phases") | not) or ((.phases | type) == "object"))
      ' "$file" > /dev/null 2>&1
      ;;
    *)
      jq -e 'type == "object"' "$file" > /dev/null 2>&1
      ;;
  esac
}

_check_invalid_artifact_report_json() {
  local run_id="$1" run_dir="$2" artifact_kind="$3" expected_file="$4" ticket_id="${5:-}"
  local scope='run' title='Run artifact is invalid' command

  if [[ -n "$ticket_id" ]]; then
    scope='ticket'
    title='Ticket artifact is invalid'
  fi
  command="g8ldfish resume $run_id"
  jq -nc \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg scope "$scope" \
    --arg ticket_id "$ticket_id" \
    --arg title "$title" \
    --arg artifact_kind "$artifact_kind" \
    --arg expected_file "$expected_file" \
    --arg command "$command" \
    '{
      ok:true,
      scope:$scope,
      run_id:$run_id,
      run_dir:$run_dir,
      ticket_id:(if $ticket_id == "" then null else $ticket_id end),
      summary_file:(if $artifact_kind == "summary" then $expected_file else null end),
      state_file:(if $artifact_kind == "state" then $expected_file else null end),
      status:"invalid_artifact",
      goal_status:null,
      ready_for_pr:false,
      verification_level:null,
      processed:[],
      failed:(if $ticket_id == "" then [] else [$ticket_id] end),
      blocked:[],
      pending_proof:[],
      approval_needed:[],
      issues:[{
        id:(if $ticket_id == "" then null else $ticket_id end),
        title:$title,
        category:"failed",
        status:"failed",
        phase:"diagnosis",
        reason:"invalid_artifact",
        summary:("Goldfish rejected the canonical " + $artifact_kind + " artifact because it is missing, malformed, outside the expected run root, or linked."),
        what_tried:"Goldfish validated the canonical artifact location and JSON object shape without following an untrusted path.",
        what_remains:("Restore a regular, non-linked, valid JSON " + $artifact_kind + " artifact at its canonical run-owned location."),
        recommended_fix:("Restore the canonical " + $artifact_kind + " artifact from trusted run evidence; do not replace it with a link or external path."),
        agent_fix_prompt:("Inspect g8ldfish run " + $run_id + " canonical " + $artifact_kind + " evidence. Restore only a regular, non-linked, valid JSON artifact beneath the expected run root, then run: " + $command),
        recommended_next_step:"restore_canonical_artifact",
        next_command:$command,
        auto_fixable:false,
        invalid_artifact:{kind:$artifact_kind,expected_file:$expected_file}
      }],
      next_steps:[{ticket_id:(if $ticket_id == "" then null else $ticket_id end),category:"failed",reason:"invalid_artifact",recommended_next_step:"restore_canonical_artifact",command:$command}],
      summary:null,
      state:null,
      invalid_artifact:{kind:$artifact_kind,expected_file:$expected_file}
    }'
}

_check_adapter_artifacts_json() {
  local run_id="$1"
  local adapter_dir run_dir file artifact_json

  run_dir="$(_orchestrator_runs_root)/$run_id"
  adapter_dir="$run_dir/runtime/adapter"
  [[ -d "$adapter_dir" ]] || {
    printf '[]\n'
    return 0
  }
  _path_within_dir "$adapter_dir" "$run_dir" || {
    printf '[]\n'
    return 0
  }
  _path_has_symlink_component_below_project "$adapter_dir" && {
    printf '[]\n'
    return 0
  }

  for file in "$adapter_dir"/*-output.json; do
    _check_canonical_regular_file_is_safe "$file" "$adapter_dir" || continue
    if artifact_json="$(jq -c --arg file "$file" --arg name "$(basename "$file")" '{
      file: $file,
      name: $name,
      ok: (.ok // null),
       error_present: (((.error // null) | type) == "string" and ((.error // "") | length) > 0),
      tickets_type: (if has("tickets") then (.tickets | type) else null end),
      ticket_count: (if (.tickets | type) == "array" then (.tickets | length) else null end),
      nested_ticket_array_count: (if (.tickets | type) == "array" then ([.tickets[]? | select(type == "array")] | length) else 0 end),
      ticket_has_canonical_shape: (if (.ticket | type) == "object" then (.ticket | has("id") and has("title") and has("status")) else null end)
    }' "$file" 2>/dev/null)"; then
      printf '%s\n' "$artifact_json"
    else
      jq -nc --arg file "$file" --arg name "$(basename "$file")" '{file:$file,name:$name,parse_error:true}'
    fi
  done | jq -s -c '.[-10:]'
}

_check_pre_summary_report_json() {
  local run_id="$1" run_dir="$2" state_file="$3"
  local state_json='null' adapter_artifacts_json issue_json next_steps_json

  if [[ -e "$state_file" || -L "$state_file" ]]; then
    if ! _check_json_object_file_is_safe "$state_file" "$run_dir" state; then
      _check_invalid_artifact_report_json "$run_id" "$run_dir" 'state' "$state_file"
      return 0
    fi
    state_json="$(jq -c '.' "$state_file")"
  fi
  adapter_artifacts_json="$(_check_adapter_artifacts_json "$run_id")"
  issue_json="$(jq -nc \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg state_file "$state_file" \
    --argjson adapter_artifacts "$adapter_artifacts_json" \
    '{
      id: null,
      title: "Run stopped before summary creation",
      category: "failed",
      status: "failed",
      phase: "startup",
      reason: "summary_missing",
      summary: "This run stopped before summary.json was written. The failure happened before normal finalization, so check is using state and runtime artifacts instead.",
      what_goldfish_tried: "Goldfish preserved startup state and inspected available adapter artifacts.",
      recommended_fix: "Correct the startup or adapter error shown by g8ldfish check --json, then resume this run.",
      agent_fix_prompt: ("Diagnose g8ldfish run " + $run_id + " before summary creation. Inspect state.json and runtime/adapter output artifacts, correct the startup or adapter failure without weakening schema checks, then run: g8ldfish resume " + $run_id),
      recommended_next_step: "inspect_pre_summary_failure",
      unmet_acceptance: ["Run startup must complete and write summary.json."],
      unmet_proof: [],
      run_dir: $run_dir,
      state_file: (if $state_file == "" then null else $state_file end),
      evidence: {
        adapter_artifacts: $adapter_artifacts,
        adapter_output_count: ($adapter_artifacts | length),
        nested_ticket_output_count: ($adapter_artifacts | map(select((.nested_ticket_array_count // 0) > 0)) | length),
        adapter_error_count: ($adapter_artifacts | map(select((.ok // true) == false or (.error_present // false))) | length)
      }
    }')"
  next_steps_json="$(jq -nc --arg run_id "$run_id" '[{
    ticket_id: null,
    category: "run",
    reason: "summary_missing",
    recommended_next_step: "inspect_pre_summary_failure",
    command: ("g8ldfish resume " + $run_id)
  }]')"

  printf '%s\n' "$state_json" "$issue_json" "$next_steps_json" "$adapter_artifacts_json" | jq -sc \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg state_file "$state_file" \
    '.[0] as $state | .[1] as $issue | .[2] as $next_steps | .[3] as $adapter_artifacts | {
      ok: true,
      run_id: $run_id,
      run_dir: $run_dir,
      summary_file: null,
      state_file: (if $state_file == "" then null else $state_file end),
      status: "pre_summary_failure",
      goal_status: null,
      ready_for_pr: false,
      verification_level: null,
      processed: [],
      failed: [],
      blocked: [],
      pending_proof: [],
      approval_needed: [],
      issues: [$issue],
      next_steps: $next_steps,
      summary: null,
      state: $state,
      adapter_artifacts: $adapter_artifacts
    }'
}

_check_report_json() {
  local run_id="$1" run_dir summary_file state_file summary_json next_steps_json

  run_dir="$(_orchestrator_runs_root)/$run_id"
  summary_file="$(_run_summary_file_for_id "$run_id")"
  state_file="$run_dir/state.json"
  if [[ ! -e "$summary_file" && ! -L "$summary_file" ]]; then
    _check_pre_summary_report_json "$run_id" "$run_dir" "$state_file"
    return 0
  fi
  if ! _check_json_object_file_is_safe "$summary_file" "$run_dir" summary; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'summary' "$summary_file"
    return 0
  fi
  if [[ -e "$state_file" || -L "$state_file" ]] \
    && ! _check_json_object_file_is_safe "$state_file" "$run_dir" state; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'state' "$state_file"
    return 0
  fi

  summary_json="$(jq -c '.' "$summary_file")"
  next_steps_json="$(_check_next_steps_json "$run_id" "$summary_json")"

  printf '%s\n%s\n' "$summary_json" "$next_steps_json" | jq -sc \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg summary_file "$summary_file" \
    --arg state_file "$state_file" \
    '.[0] as $summary | .[1] as $next_steps | {
      ok: true,
      run_id: $run_id,
      run_dir: $run_dir,
      summary_file: $summary_file,
      state_file: (if $state_file == "" then null else $state_file end),
      status: ($summary.status // "unknown"),
      goal_status: ($summary.goal_status // null),
      ready_for_pr: ($summary.ready_for_pr // false),
      spec_reevaluation: ($summary.spec_reevaluation // null),
      recovery: ($summary.recovery // null),
      verification_level: ($summary.verification_level // null),
      processed: ($summary.processed // []),
      failed: ($summary.failed // []),
      blocked: ($summary.blocked // []),
      pending_proof: ($summary.pending_proof // []),
      approval_needed: ($summary.approval_needed // []),
      issues: ($summary.issues // []),
      next_steps: $next_steps,
      summary: $summary
    }'
}

# ── Ticket Evidence Collection ────────────────────────────────────────────────
_check_ticket_log_files_json() {
  local run_id="$1" ticket_id="$2" run_dir

  run_dir="$(_orchestrator_runs_root)/$run_id"
  find "$run_dir/logs" -maxdepth 1 -type f -name "${ticket_id}.attempt-*.log" 2>/dev/null \
    | sort \
    | jq -R -s -c 'split("\n") | map(select(. != ""))'
}

_check_ticket_completion_report_file() {
  local run_id="$1" ticket_id="$2" result_file completion_report_file run_dir notes_dir basename attempt

  run_dir="$(_orchestrator_runs_root)/$run_id"
  notes_dir="$run_dir/notes"
  result_file="$run_dir/results/${ticket_id}.json"
  if _check_json_object_file_is_safe "$result_file" "$run_dir" result; then
    completion_report_file="$(jq -r '.completion_report_file // empty' "$result_file")"
    if [[ -n "$completion_report_file" ]]; then
      [[ "$completion_report_file" != *$'\n'* && "$completion_report_file" != *$'\r'* ]] || return 2
      if [[ "$completion_report_file" != /* && ! "$completion_report_file" =~ ^[A-Za-z]:[\\/] ]]; then
        completion_report_file="$PROJECT_ROOT/$completion_report_file"
      fi
      basename="$(basename "$completion_report_file")"
      attempt="${basename#"${ticket_id}.attempt-"}"
      attempt="${attempt%.completion.json}"
      [[ "$basename" == "${ticket_id}.attempt-${attempt}.completion.json" && "$attempt" =~ ^[0-9]+$ ]] || return 2
      _check_canonical_regular_file_is_safe "$completion_report_file" "$notes_dir" || return 2
      [[ "$(_path_identity_abs "$completion_report_file")" == "$(_path_identity_abs "$notes_dir/$basename")" ]] || return 2
      printf '%s\n' "$completion_report_file"
      return 0
    fi
  fi

  [[ -d "$notes_dir" && ! -L "$notes_dir" ]] || return 0
  _path_has_symlink_component_below_project "$notes_dir" && return 0
  find "$notes_dir" -maxdepth 1 -type f -name "${ticket_id}.attempt-*.completion.json" 2>/dev/null \
    | while IFS= read -r completion_report_file; do
        _check_canonical_regular_file_is_safe "$completion_report_file" "$notes_dir" \
          && printf '%s\n' "$completion_report_file"
      done \
    | sort \
    | tail -n 1
}

_check_ticket_report_json() {
  local run_id="$1" ticket_id="$2"
  local run_dir state_file summary_file ticket_file result_file completion_report_file
  local state_ticket_json='null' summary_json='null' ticket_json='null' result_json='null' completion_report_json='null'
  local log_files_json latest_log_file issue_json next_steps_json status reason summary recommended category pending_proof
  local completion_report_status=0

  run_dir="$(_orchestrator_runs_root)/$run_id"
  state_file="$run_dir/state.json"
  summary_file="$run_dir/summary.json"
  ticket_file="$run_dir/tickets/${ticket_id}.json"
  result_file="$run_dir/results/${ticket_id}.json"
  if [[ -e "$state_file" || -L "$state_file" ]] \
    && ! _check_json_object_file_is_safe "$state_file" "$run_dir" state; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'state' "$state_file" "$ticket_id"
    return 0
  fi
  if [[ -e "$summary_file" || -L "$summary_file" ]] \
    && ! _check_json_object_file_is_safe "$summary_file" "$run_dir" summary; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'summary' "$summary_file" "$ticket_id"
    return 0
  fi
  if [[ -e "$ticket_file" || -L "$ticket_file" ]] \
    && ! _check_json_object_file_is_safe "$ticket_file" "$run_dir/tickets"; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'ticket' "$ticket_file" "$ticket_id"
    return 0
  fi
  if [[ -e "$result_file" || -L "$result_file" ]] \
    && ! _check_json_object_file_is_safe "$result_file" "$run_dir/results" result; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'result' "$result_file" "$ticket_id"
    return 0
  fi
  completion_report_file="$(_check_ticket_completion_report_file "$run_id" "$ticket_id")" || completion_report_status=$?
  if [[ "$completion_report_status" -ne 0 ]]; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'completion_report' "$run_dir/notes/${ticket_id}.attempt-N.completion.json" "$ticket_id"
    return 0
  fi
  if [[ -n "$completion_report_file" ]] \
    && ! _check_json_object_file_is_safe "$completion_report_file" "$run_dir/notes" completion_report; then
    _check_invalid_artifact_report_json "$run_id" "$run_dir" 'completion_report' "$run_dir/notes/${ticket_id}.attempt-N.completion.json" "$ticket_id"
    return 0
  fi
  log_files_json="$(_check_ticket_log_files_json "$run_id" "$ticket_id")"
  latest_log_file="$(printf '%s\n' "$log_files_json" | jq -r '.[-1] // ""')"

  if _check_json_object_file_is_safe "$state_file" "$run_dir" state; then
    state_ticket_json="$(jq -c --arg id "$ticket_id" '.tickets[$id] // null' "$state_file")"
  fi
  if _check_json_object_file_is_safe "$summary_file" "$run_dir" summary; then
    summary_json="$(jq -c '.' "$summary_file")"
  else
    summary_file=''
  fi
  if _check_json_object_file_is_safe "$ticket_file" "$run_dir/tickets"; then
    ticket_json="$(jq -c '.' "$ticket_file")"
  fi
  if _check_json_object_file_is_safe "$result_file" "$run_dir/results" result; then
    result_json="$(jq -c '.' "$result_file")"
  else
    result_file=''
  fi
  if [[ -n "$completion_report_file" ]] && _check_json_object_file_is_safe "$completion_report_file" "$run_dir/notes" completion_report; then
    completion_report_json="$(jq -c '.' "$completion_report_file")"
  else
    completion_report_file=''
  fi

  if [[ "$state_ticket_json" == "null" && "$ticket_json" == "null" && "$result_json" == "null" ]]; then
    _error "Ticket $ticket_id was not found in run $run_id."
  fi

  status="$(printf '%s\n%s\n' "$result_json" "$state_ticket_json" | jq -sr '.[0].status // .[1].phase // "unknown"')"
  reason="$(printf '%s\n%s\n' "$result_json" "$state_ticket_json" | jq -sr '.[0].reason // .[1].history[-1].reason // ""')"
  summary="$(printf '%s\n%s\n' "$result_json" "$state_ticket_json" | jq -sr '.[0].summary // .[1].history[-1].summary // ""')"
  recommended="$(printf '%s\n%s\n' "$result_json" "$state_ticket_json" | jq -sr '.[0].recommended_next_step // .[1].next_action // ""')"
  pending_proof="$(printf '%s\n%s\n' "$result_json" "$state_ticket_json" | jq -sr '.[0].pending_proof // .[1].pending_proof // false')"
  category='ticket'
  case "$status:$reason:$pending_proof" in
    failed:*:*) category='failed' ;;
    blocked:*:*) category='blocked' ;;
    *:*:true) category='pending_proof' ;;
    completed:*:*) category='completed' ;;
  esac

  issue_json="$(printf '%s\n%s\n%s\n%s\n' "$result_json" "$ticket_json" "$state_ticket_json" "$completion_report_json" | jq -sc \
    --arg id "$ticket_id" \
    --arg category "$category" \
    --arg status "$status" \
    --arg reason "$reason" \
    --arg summary "$summary" \
    --arg recommended_next_step "$recommended" \
    --arg log_file "$latest_log_file" \
    --arg completion_report_file "$completion_report_file" \
    '.[0] as $result | .[1] as $ticket | .[2] as $state | .[3] as $completion_report | {
      id:$id,
      title: ($result.title // $ticket.title // $state.title // ""),
      category:$category,
      status:$status,
      phase: ($result.phase // $state.phase // ""),
      reason:$reason,
      summary:$summary,
      error: ($result.error // null),
      attempt: ($result.attempt // $state.worker.attempt // 0),
      implementation_attempts: ($state.implementation_attempt_count // $result.attempt // 0),
      proof_repair_attempts_used: ($state.proof_auto_repair_count // 0),
      proof_repair_attempts_allowed: ($state.proof_auto_repair_allowed // $result.execution_policy.proof_auto_repair_attempts // 0),
      proof_repair_scheduled: ($state.proof_auto_repair_scheduled // false),
      implementation_status: ($result.implementation_status // $state.implementation_status // null),
      local_verification_status: ($result.local_verification_status // $state.local_verification_status // null),
      proof_status: ($result.proof_status // $state.proof_status // null),
      provisional_integration: ($result.provisional_integration // $state.provisional_integration // false),
      requires_manual_follow_up: ($result.completion_report.requires_manual_follow_up // $completion_report.requires_manual_follow_up // false),
      block_classification: ($result.block_classification // $result.completion_report.block_classification // $completion_report.block_classification // $state.block_classification // null),
      recommended_fix: ($result.recommended_fix // null),
      agent_fix_prompt: ($result.agent_fix_prompt // null),
      recommended_next_step:$recommended_next_step,
      unmet_acceptance: ($result.unmet_acceptance // []),
      unmet_proof: ($result.unmet_proof // []),
      log_file:$log_file,
      completion_report_file:$completion_report_file,
      verification_level: ($result.verification_level // $state.verification_level // null),
      quality_review: ($result.quality_review // $state.quality_review // null),
      independent_verification: ($result.independent_verification // $state.independent_verification // null),
      evidence: ($result.evidence // {})
    }')"
  next_steps_json="$(printf '%s\n' "$issue_json" | jq -c --arg command "$(_check_issue_next_step "$run_id" "$issue_json")" '. as $issue | [{
    ticket_id: ($issue.id // null),
    category: ($issue.category // "ticket"),
    reason: ($issue.reason // ""),
    recommended_next_step: ($issue.recommended_next_step // ""),
    command: $command
  }]')"

  printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$summary_json" "$state_ticket_json" "$ticket_json" "$result_json" "$completion_report_json" "$log_files_json" "$issue_json" "$next_steps_json" | jq -sc \
    --arg run_id "$run_id" \
    --arg ticket_id "$ticket_id" \
    --arg run_dir "$run_dir" \
    --arg summary_file "$summary_file" \
    --arg state_file "$state_file" \
    --arg ticket_file "$ticket_file" \
    --arg result_file "$result_file" \
    --arg completion_report_file "$completion_report_file" \
    '.[0] as $summary | .[1] as $state_ticket | .[2] as $ticket | .[3] as $result | .[4] as $completion_report | .[5] as $log_files | .[6] as $issue | .[7] as $next_steps | {
      ok: true,
      scope: "ticket",
      run_id: $run_id,
      ticket_id: $ticket_id,
      run_dir: $run_dir,
      summary_file: (if $summary_file == "" then null else $summary_file end),
      state_file: (if $state_file == "" then null else $state_file end),
      ticket_file: (if $ticket_file == "" then null else $ticket_file end),
      result_file: (if $result_file == "" then null else $result_file end),
      completion_report_file: (if $completion_report_file == "" then null else $completion_report_file end),
      status: ($issue.status // "unknown"),
      goal_status: null,
      ready_for_pr: false,
      verification_level: ($summary.verification_level // null),
      processed: [],
      failed: (if $issue.category == "failed" then [$ticket_id] else [] end),
      blocked: (if $issue.category == "blocked" then [$ticket_id] else [] end),
      pending_proof: (if $issue.category == "pending_proof" then [$ticket_id] else [] end),
      approval_needed: (if ($issue.reason == "capability_request_pending") then [$ticket_id] else [] end),
      issues: [$issue],
      next_steps: $next_steps,
      summary: $summary,
      ticket: $ticket,
      state_ticket: $state_ticket,
      result: $result,
      completion_report: $completion_report,
      log_files: $log_files
    }'
}

# ── Check Report Storage ──────────────────────────────────────────────────────
_check_reports_root() {
  local run_id="$1"
  local root

  [[ "$run_id" =~ ^[0-9]+$ ]] || _error "Invalid run id for check reports: $run_id"
  root="$(_orchestrator_runs_root)/$run_id/check_reports"
  _path_has_symlink_component_below_project "$root" \
    && _error "Refusing to use a symbolic-link path for check reports: $root"
  _path_within_dir "$root" "$(_orchestrator_runs_root)/$run_id" \
    || _error "Check report root is outside its run directory: $root"
  printf '%s\n' "$root"
}

_check_authoritative_artifact_paths() {
  local run_id="$1" ticket_id="${2:-}"
  local run_dir summary_file state_file status='' review_status='' summary_ready='false' state_ready='false'
  local completion_report_file='' include_finalization='false' file

  run_dir="$(_orchestrator_runs_root)/$run_id"
  summary_file="$run_dir/summary.json"
  state_file="$run_dir/state.json"

  if _check_json_object_file_is_safe "$summary_file" "$run_dir" summary; then
    printf '%s\n' "$summary_file"
    status="$(_jq_text '.status // empty' "$summary_file" 2>/dev/null || true)"
    review_status="$(_jq_text '.spec_reevaluation.status // empty' "$summary_file" 2>/dev/null || true)"
    summary_ready="$(_jq_text '.ready_for_pr // false' "$summary_file" 2>/dev/null || true)"
    state_ready="$(if _check_json_object_file_is_safe "$state_file" "$run_dir" state; then _jq_text '.ready_for_pr // false' "$state_file" 2>/dev/null || true; else printf 'false'; fi)"
    if _check_canonical_regular_file_is_safe "$state_file" "$run_dir" \
      && ! _check_json_object_file_is_safe "$state_file" "$run_dir" state; then
      printf '%s\n' "$state_file"
    fi
    if [[ "$summary_ready" == 'true' || "$state_ready" == 'true' \
      || ( -z "$ticket_id" && "$status" == 'completed' && "$review_status" == 'unconfirmed' ) ]]; then
      include_finalization='true'
    fi
    if [[ -n "$ticket_id" || "$include_finalization" == 'true' ]]; then
      if _check_json_object_file_is_safe "$state_file" "$run_dir" state; then
        printf '%s\n' "$state_file"
      fi
    fi
    if [[ "$include_finalization" == 'true' ]]; then
      for file in "$run_dir/spec-reevaluation.json" "$run_dir/pr-message.md" "$run_dir/ticket-cohort.json"; do
        if _check_canonical_regular_file_is_safe "$file" "$run_dir"; then
          printf '%s\n' "$file"
        fi
      done
    fi
  else
    if _check_canonical_regular_file_is_safe "$summary_file" "$run_dir"; then
      printf '%s\n' "$summary_file"
    fi
    if _check_canonical_regular_file_is_safe "$state_file" "$run_dir"; then
      printf '%s\n' "$state_file"
    fi
    if [[ -d "$run_dir/runtime/adapter" ]] \
      && ! _path_has_symlink_component_below_project "$run_dir/runtime/adapter"; then
      find "$run_dir/runtime/adapter" -maxdepth 1 -type f -name '*-output.json' 2>/dev/null \
        | while IFS= read -r file; do
            _check_canonical_regular_file_is_safe "$file" "$run_dir/runtime/adapter" && printf '%s\n' "$file"
          done \
        | LC_ALL=C sort \
        | tail -n 10
    fi
  fi

  if [[ -n "$ticket_id" ]]; then
    for file in "$run_dir/tickets/${ticket_id}.json" "$run_dir/results/${ticket_id}.json"; do
      if _check_canonical_regular_file_is_safe "$file" "$run_dir"; then
        printf '%s\n' "$file"
      fi
    done
    completion_report_file="$(_check_ticket_completion_report_file "$run_id" "$ticket_id" 2>/dev/null || true)"
    if [[ -n "$completion_report_file" ]] \
      && _check_canonical_regular_file_is_safe "$completion_report_file" "$run_dir/notes"; then
      printf '%s\n' "$completion_report_file"
    fi
  elif [[ "$status" == 'completed' && "$review_status" == 'unconfirmed' ]]; then
    if [[ -d "$run_dir/results" ]] && ! _path_has_symlink_component_below_project "$run_dir/results"; then
      find "$run_dir/results" -maxdepth 1 -type f -name '*.json' 2>/dev/null \
        | while IFS= read -r file; do
            _check_canonical_regular_file_is_safe "$file" "$run_dir/results" && printf '%s\n' "$file"
          done \
        | LC_ALL=C sort
    fi
  fi
}

_check_artifact_manifest_json() {
  local run_id="$1" ticket_id="${2:-}"
  local run_dir trust_file artifacts_json='[]' file relative_path oid trust_status='missing' trust_oid=''
  local trust_branch='' branch_head='' worktree_path='' worktree_head='' worktree_clean='false' log_set_oid=''
  local status='' review_status='' summary_ready='false' state_ready='false' include_finalization='false'

  run_dir="$(_orchestrator_runs_root)/$run_id"
  [[ -d "$run_dir" && ! -L "$run_dir" ]] || _error "Run directory is unavailable or symbolic-linked: $run_dir"
  _path_has_symlink_component_below_project "$run_dir" \
    && _error "Refusing to snapshot run artifacts through a symbolic-link path: $run_dir"
  while IFS= read -r file; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    if _path_within_dir "$file" "$run_dir"; then
      relative_path="${file#"$run_dir"/}"
    else
      relative_path="$file"
    fi
    oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$file")"
    artifacts_json="$(printf '%s\n' "$artifacts_json" | jq -c --arg path "$relative_path" --arg oid "$oid" '. + [{path:$path,oid:$oid}]')"
  done < <(_check_authoritative_artifact_paths "$run_id" "$ticket_id" | LC_ALL=C sort -u)

  # Ticket diagnosis exposes log locations, not mutable log bytes. Stabilize the
  # selected path set so new attempts are visible without racing active appends.
  if [[ -n "$ticket_id" ]]; then
    log_set_oid="$(_check_ticket_log_files_json "$run_id" "$ticket_id" | git -C "$PROJECT_ROOT" hash-object --stdin)"
    artifacts_json="$(printf '%s\n' "$artifacts_json" | jq -c \
      --arg path "logs/${ticket_id}.attempt-*.log" \
      --arg oid "$log_set_oid" \
      '. + [{path:$path,oid:$oid,kind:"path_set"}]')"
  fi

  if _check_json_object_file_is_safe "$run_dir/summary.json" "$run_dir" summary; then
    status="$(_jq_text '.status // empty' "$run_dir/summary.json" 2>/dev/null || true)"
    review_status="$(_jq_text '.spec_reevaluation.status // empty' "$run_dir/summary.json" 2>/dev/null || true)"
    summary_ready="$(_jq_text '.ready_for_pr // false' "$run_dir/summary.json" 2>/dev/null || true)"
    state_ready="$(if _check_json_object_file_is_safe "$run_dir/state.json" "$run_dir" state; then _jq_text '.ready_for_pr // false' "$run_dir/state.json" 2>/dev/null || true; else printf 'false'; fi)"
    if [[ "$summary_ready" == 'true' || "$state_ready" == 'true' \
      || ( -z "$ticket_id" && "$status" == 'completed' && "$review_status" == 'unconfirmed' ) ]]; then
      include_finalization='true'
    fi
  fi

  trust_file="$(_run_finalization_trust_file_for_id "$run_id")"
  if [[ "$include_finalization" == 'true' ]]; then
    if _run_finalization_trust_json_is_valid "$trust_file" "$run_id"; then
      trust_status='valid'
      trust_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$trust_file")"
      trust_branch="$(_jq_text '.integration_branch' "$trust_file")"
      branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$trust_branch^{commit}" 2>/dev/null || true)"
      worktree_path="$(_worktree_path_for_branch "$trust_branch" 2>/dev/null || true)"
      if [[ -n "$worktree_path" ]]; then
        worktree_head="$(git -C "$worktree_path" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)"
        _git_worktree_is_clean "$worktree_path" && worktree_clean='true'
      fi
    elif [[ -e "$trust_file" || -L "$trust_file" ]]; then
      trust_status='invalid'
    fi
  fi

  printf '%s\n' "$artifacts_json" | jq -c \
    --arg run_id "$run_id" \
    --arg trust_status "$trust_status" \
    --arg trust_oid "$trust_oid" \
    --arg trust_branch "$trust_branch" \
    --arg branch_head "$branch_head" \
    --arg worktree_path "$worktree_path" \
    --arg worktree_head "$worktree_head" \
    --argjson worktree_clean "$worktree_clean" \
    '. as $artifacts | {
      run_id:$run_id,
      trust:{status:$trust_status,oid:(if $trust_oid == "" then null else $trust_oid end)},
      git:{
        integration_branch:(if $trust_branch == "" then null else $trust_branch end),
        branch_head:(if $branch_head == "" then null else $branch_head end),
        worktree_path:(if $worktree_path == "" then null else $worktree_path end),
        worktree_head:(if $worktree_head == "" then null else $worktree_head end),
        worktree_clean:$worktree_clean
      },
      artifacts:$artifacts
    }'
}

_check_report_input_identity_json() {
  local run_id="$1" report_json="$2" artifact_manifest_json="$3"
  local report_oid

  report_oid="$(printf '%s\n' "$report_json" | jq -S -c '.' | git -C "$PROJECT_ROOT" hash-object --stdin)"
  printf '%s\n' "$artifact_manifest_json" | jq -c \
    --arg run_id "$run_id" \
    --arg scope "$(printf '%s\n' "$report_json" | jq -r '.scope // "run"')" \
    --arg ticket_id "$(printf '%s\n' "$report_json" | jq -r '.ticket_id // empty')" \
    --arg report_oid "$report_oid" \
    '. as $manifest | {schema:3,input_set:"authoritative_diagnostic_inputs_v1",run_id:$run_id,scope:$scope,ticket_id:(if $ticket_id == "" then null else $ticket_id end),report_oid:$report_oid,trust:$manifest.trust,git:$manifest.git,artifacts:$manifest.artifacts}'
}

_check_capture_report_snapshot_json() {
  local run_id="$1" ticket_id="${2:-}"
  local attempt max_attempts=5 before_manifest after_manifest report_json identity_json

  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    if ! before_manifest="$(_check_artifact_manifest_json "$run_id" "$ticket_id" 2>/dev/null)"; then
      continue
    fi
    if [[ -n "$ticket_id" ]]; then
      if ! report_json="$(_check_ticket_report_json "$run_id" "$ticket_id" 2>/dev/null)"; then
        continue
      fi
    else
      if ! report_json="$(_check_report_json "$run_id" 2>/dev/null)"; then
        continue
      fi
    fi
    if ! report_json="$(_check_normalize_report_json "$run_id" "$report_json" 2>/dev/null)"; then
      continue
    fi
    if ! after_manifest="$(_check_artifact_manifest_json "$run_id" "$ticket_id" 2>/dev/null)"; then
      continue
    fi
    if [[ "$(printf '%s\n' "$before_manifest" | jq -S -c '.')" == "$(printf '%s\n' "$after_manifest" | jq -S -c '.')" ]]; then
      identity_json="$(_check_report_input_identity_json "$run_id" "$report_json" "$after_manifest")"
      printf '%s\n%s\n' "$report_json" "$identity_json" | jq -sc \
        '{report:.[0],input_identity:.[1]}'
      return 0
    fi
  done

  _error "Run $run_id artifacts did not stabilize after $max_attempts bounded report snapshot attempts."
}

_check_latest_report_dir() {
  local run_id="$1"
  local ticket_id="${2:-}"
  local input_identity_json="$3"
  local report_json="$4"
  local root report_dir stored_identity stored_input expected_input expected_report_oid stored_report_oid

  root="$(_check_reports_root "$run_id")"
  [[ -d "$root" ]] || return 1
  expected_input="$(printf '%s\n' "$report_json" | jq -S -c '.')" || return 1
  expected_report_oid="$(_check_render_deterministic_report "$report_json" | git -C "$PROJECT_ROOT" hash-object --stdin)" || return 1
  report_dir="$(find "$root" -mindepth 1 -maxdepth 1 -type d -name '[0-9][0-9][0-9]' 2>/dev/null | while IFS= read -r dir; do
    _path_has_symlink_component_below_project "$dir" && continue
    [[ ! -L "$dir" && -s "$dir/report.md" && ! -L "$dir/report.md" \
      && -s "$dir/input.json" && ! -L "$dir/input.json" \
      && -s "$dir/input-identity.json" && ! -L "$dir/input-identity.json" ]] || continue
    stored_identity="$(jq -S -c '.' "$dir/input-identity.json" 2>/dev/null || true)"
    [[ -n "$stored_identity" && "$stored_identity" == "$(printf '%s\n' "$input_identity_json" | jq -S -c '.')" ]] || continue
    stored_input="$(jq -S -c '.' "$dir/input.json" 2>/dev/null || true)"
    [[ -n "$stored_input" && "$stored_input" == "$expected_input" ]] || continue
    stored_report_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$dir/report.md" 2>/dev/null || true)"
    [[ -n "$stored_report_oid" && "$stored_report_oid" == "$expected_report_oid" ]] || continue
    if [[ -n "$ticket_id" ]]; then
      jq -e --arg ticket_id "$ticket_id" '(.scope // "run") == "ticket" and (.ticket_id // "") == $ticket_id' "$dir/input.json" > /dev/null 2>&1 && printf '%s\n' "$dir"
    else
      jq -e '(.scope // "run") != "ticket"' "$dir/input.json" > /dev/null 2>&1 && printf '%s\n' "$dir"
    fi
  done | sort | tail -n 1)"
  [[ -n "$report_dir" ]] || return 1
  printf '%s\n' "$report_dir"
}

_check_next_report_dir() {
  local run_id="$1"
  local root latest_name next_number next_id report_dir mkdir_error attempt max_attempts=100

  if ! root="$(_check_reports_root "$run_id")"; then
    printf '%s\n' "$root"
    return 1
  fi
  if ! mkdir_error="$(mkdir -p "$root" 2>&1)"; then
    _error "Could not create check report root for run $run_id: ${mkdir_error:-mkdir failed}."
  fi
  latest_name="$(find "$root" -mindepth 1 -maxdepth 1 -type d -name '[0-9][0-9][0-9]' 2>/dev/null | sed 's#.*/##' | sort | tail -n 1)"
  if [[ -z "$latest_name" ]]; then
    next_number=1
  else
    next_number="$((10#$latest_name + 1))"
  fi
  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    ((next_number <= 999)) || _error "Check report allocation exhausted the three-digit namespace for run $run_id."
    next_id="$(printf '%03d' "$next_number")"
    report_dir="$root/$next_id"
    [[ ! -L "$report_dir" ]] || _error "Refusing symbolic-link check report directory: $report_dir"
    if mkdir_error="$(mkdir "$report_dir" 2>&1)"; then
      _path_has_symlink_component_below_project "$report_dir" \
        && _error "Allocated check report directory crosses a symbolic link: $report_dir"
      printf '%s\n' "$report_dir"
      return 0
    fi
    if [[ ! -e "$report_dir" ]]; then
      _error "Could not allocate check report directory $report_dir: ${mkdir_error:-mkdir failed}."
    fi
    next_number="$((next_number + 1))"
  done
  _error "Could not allocate a check report directory for run $run_id after $max_attempts collisions."
}

_check_render_deterministic_report() {
  local report_json="$1"

  {
    printf '# g8ldfish Check Report\n\n'
    printf 'This report was rendered deterministically from fresh run artifacts.\n\n'
    printf '## Run\n\n'
    printf -- '- Status: %s\n' "$(printf '%s\n' "$report_json" | jq -r '.status // "unknown"')"
    printf -- '- PR ready: %s\n' "$(printf '%s\n' "$report_json" | jq -r '.ready_for_pr // false')"
    printf -- '- Final review: %s\n' "$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.status // "not_run"')"
    printf -- '- Reviewed commit: %s\n' "$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.reviewed_commit_sha // "not recorded"')"
    printf '\n## Issues\n\n'
    if [[ "$(printf '%s\n' "$report_json" | jq '(.issues // []) | length')" -eq 0 ]]; then
      printf -- '- No unresolved issues were reported.\n'
    else
      printf '%s\n' "$report_json" | jq -r '.issues[] | "- " + .what_happened + " Next: `" + .next_command + "`"'
    fi
    printf '\n## Next Commands\n\n'
    printf '%s\n' "$report_json" | jq -r '.next_steps[]? | "- `" + .command + "`"'
  }
}

_check_write_deterministic_report() {
  local report_json="$1" report_file="$2"

  _check_render_deterministic_report "$report_json" \
    | _atomic_replace_canonical_file "$report_file" 'deterministic check report'
}

_check_generate_deterministic_report_json() {
  local run_id="$1" report_json="$2" ticket_id="${3:-}" input_identity_json="${4:-}"
  local report_dir report_file input_file identity_file

  if ! report_dir="$(_check_next_report_dir "$run_id")"; then
    printf '%s\n' "$report_dir"
    return 1
  fi
  report_file="$report_dir/report.md"
  input_file="$report_dir/input.json"
  identity_file="$report_dir/input-identity.json"
  [[ -n "$input_identity_json" ]] \
    || _error 'Deterministic check report generation requires a stable input identity.'
  printf '%s\n' "$report_json" \
    | _atomic_replace_canonical_file "$input_file" 'check report input' \
    || return 1
  printf '%s\n' "$input_identity_json" \
    | _atomic_replace_canonical_file "$identity_file" 'check report input identity' \
    || return 1
  _check_write_deterministic_report "$report_json" "$report_file" || return 1

  printf '%s\n' "$input_identity_json" | jq -c \
    --arg dir "$report_dir" \
    --arg report_file "$report_file" \
    --arg input_file "$input_file" \
    --arg identity_file "$identity_file" \
    --arg ticket_id "$ticket_id" \
    '. as $input_identity | {
      status:"deterministic",
      available:true,
      dir:$dir,
      report_file:$report_file,
      input_file:$input_file,
      identity_file:$identity_file,
      input_identity:$input_identity,
      log_file:null,
      ticket_id:(if $ticket_id == "" then null else $ticket_id end),
      reused:false,
      agent_generated:false,
      error:null
    }'
}

_check_report_storage_error_json() {
  local candidate="$1" fallback="$2"

  if printf '%s\n' "$candidate" \
    | jq -e 'type == "object" and .ok == false and (.error | type == "string" and length > 0)' \
      > /dev/null 2>&1; then
    printf '%s\n' "$candidate"
  else
    _json_error "$fallback"
  fi
}

_check_ensure_deterministic_report_json() {
  local run_id="$1" report_json="$2" reuse_existing="${3:-false}" ticket_id="${4:-}" input_identity_json="${5:-}"
  local report_root report_dir report_file input_file identity_file generated_report_json

  [[ -n "$input_identity_json" ]] \
    || _error 'Deterministic check report reuse requires a stable input identity.'
  if ! report_root="$(_check_reports_root "$run_id")"; then
    _check_report_storage_error_json "$report_root" \
      "Could not access deterministic check report storage for run $run_id."
    return 0
  fi
  if [[ "$reuse_existing" != 'true' ]] \
    || ! report_dir="$(_check_latest_report_dir "$run_id" "$ticket_id" "$input_identity_json" "$report_json")"; then
    if ! generated_report_json="$(_check_generate_deterministic_report_json \
      "$run_id" "$report_json" "$ticket_id" "$input_identity_json")"; then
      _check_report_storage_error_json "$generated_report_json" \
        "Could not generate a deterministic check report for run $run_id."
      return 0
    fi
    printf '%s\n' "$generated_report_json"
    return 0
  fi

  report_file="$report_dir/report.md"
  input_file="$report_dir/input.json"
  identity_file="$report_dir/input-identity.json"
  printf '%s\n' "$input_identity_json" | jq -c \
    --arg dir "$report_dir" \
    --arg report_file "$report_file" \
    --arg input_file "$input_file" \
    --arg identity_file "$identity_file" \
    --arg ticket_id "$ticket_id" \
    '. as $input_identity | {
      status:"reused",
      available:true,
      dir:$dir,
      report_file:$report_file,
      input_file:$input_file,
      identity_file:$identity_file,
      input_identity:$input_identity,
      log_file:null,
      ticket_id:(if $ticket_id == "" then null else $ticket_id end),
      reused:true,
      agent_generated:false,
      error:null
    }'
}

# ── Bounded Fix Dispatch ──────────────────────────────────────────────────────
_check_fix_snapshot_json() {
  local report_json="$1"

  printf '%s\n' "$report_json" | jq -c '{
    status:(.status // "unknown"),
    goal_status:(.goal_status // null),
    ready_for_pr:(.ready_for_pr // false),
    final_review_status:(.spec_reevaluation.status // "not_run"),
    issue_count:((.issues // []) | length),
    root_issue_count:([.issues[]? | select((.reason // "") != "await_dependencies")] | length),
    issues:[.issues[]? | {
      id:(.id // null),
      reason:(.reason // ""),
      what_happened,
      what_tried,
      what_remains,
      recommended_fix,
      agent_fix_prompt,
      next_command,
      auto_fixable
    }],
    next_steps:(.next_steps // [])
  }'
}

_check_recorded_integration_head_is_valid() {
  local run_id="$1" branch="$2" branch_head summary_file trust_file result_file integrated_commit expected_head ticket_id

  branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$branch^{commit}" 2>/dev/null || true)"
  [[ -n "$branch_head" ]] || return 1
  trust_file="$(_run_finalization_trust_file_for_id "$run_id")"
  _run_finalization_trust_json_is_valid "$trust_file" "$run_id" || return 1
  expected_head="$(_jq_text '.integration_head' "$trust_file")"
  _run_finalization_trust_matches "$run_id" "$branch" "$branch_head" || return 1

  summary_file="$(_run_summary_file_for_id "$run_id")"
  [[ -f "$summary_file" ]] || return 1
  jq -e --slurpfile trust "$trust_file" \
    '((.processed // []) | map(tostring) | sort) == (($trust[0].cohort.ticket_ids // []) | map(tostring) | sort)' \
    "$summary_file" > /dev/null 2>&1 || return 1
  while IFS= read -r ticket_id; do
    _ticket_id_is_safe "$ticket_id" || return 1
    result_file="$(_orchestrator_runs_root)/$run_id/results/${ticket_id}.json"
    [[ -f "$result_file" ]] || return 1
    integrated_commit="$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)"
    [[ "$integrated_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] || return 1
    git -C "$PROJECT_ROOT" merge-base --is-ancestor "$integrated_commit" "$branch" >/dev/null 2>&1 || return 1
  done < <(_jq_text '(.processed // []) | reverse[]? | tostring' "$summary_file")
  [[ -n "$expected_head" && "$branch_head" == "$expected_head" ]] || return 1

  for result_file in "$(_orchestrator_runs_root)/$run_id"/results/*.json; do
    [[ -f "$result_file" ]] || continue
    integrated_commit="$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)"
    [[ -n "$integrated_commit" ]] || continue
    git -C "$PROJECT_ROOT" merge-base --is-ancestor "$integrated_commit" "$branch" >/dev/null 2>&1 || return 1
  done
  return 0
}

_check_canonical_integration_worktree_path() {
  local run_id="$1"
  _canonical_run_integration_worktree_path "$run_id"
}

_check_integration_worktree_metadata_is_valid() {
  local run_id="$1" branch="$2" expected_head="$3" worktree="$4"
  _canonical_integration_worktree_is_valid "$run_id" "$branch" "$expected_head" "$worktree"
}

_check_prepare_canonical_integration_worktree() {
  local run_id="$1" branch="$2" expected_head="$3"
  local canonical trust_file

  canonical="$(_check_canonical_integration_worktree_path "$run_id")"
  [[ "$(_prepare_existing_integration_worktree_canonical "$run_id" "$branch" "$expected_head")" == "$canonical" ]] \
    || _error 'Canonical integration worktree preparation returned an unexpected path.'

  trust_file="$(_run_finalization_trust_file_for_id "$run_id")"
  _run_finalization_trust_matches "$run_id" "$branch" "$expected_head" \
    || _error 'Bounded final-review recovery lost its immutable run identity.'
  RUN_BASE_REF="$(_jq_text '.base.ref' "$trust_file")"
  RUN_BASE_COMMIT="$(_jq_text '.base.commit' "$trust_file")"
  INTEGRATION_BASE_COMMIT="$RUN_BASE_COMMIT"
  INTEGRATION_BRANCH="$branch"
  INTEGRATION_DIR="$canonical"
  export RUN_BASE_REF RUN_BASE_COMMIT INTEGRATION_BASE_COMMIT INTEGRATION_BRANCH INTEGRATION_DIR
}

_check_fix_eligibility_json() {
  local run_id="$1" report_json="$2"
  local scope status review_status integration_branch state_file state_branch trust_file trust_branch trust_head
  local branch_head worktree_path canonical_worktree current_branch reason

  scope="$(printf '%s\n' "$report_json" | jq -r '.scope // "run"')"
  status="$(printf '%s\n' "$report_json" | jq -r '.status // empty')"
  review_status="$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.status // empty')"
  integration_branch="$(printf '%s\n' "$report_json" | jq -r '.summary.integration_branch // empty')"
  # Keep filesystem paths in Bash. MSYS may rewrite paths passed through jq
  # arguments into Windows form, which Bash file tests do not treat as absolute.
  state_file="$(_orchestrator_runs_root)/$run_id/state.json"
  state_branch="$(if _check_json_object_file_is_safe "$state_file" "$(_orchestrator_runs_root)/$run_id" state; then jq -r '.integration_branch // empty' "$state_file"; fi)"
  trust_file="$(_run_finalization_trust_file_for_id "$run_id")"
  trust_branch="$(if _run_finalization_trust_json_is_valid "$trust_file" "$run_id"; then _jq_text '.integration_branch' "$trust_file"; fi)"
  trust_head="$(if [[ -n "$trust_branch" ]]; then _jq_text '.integration_head' "$trust_file"; fi)"

  reason='No recorded root issue has a bounded automatic recovery path. Use the issue-specific prompt and exact next command.'
  if [[ "$scope" != 'run' || "$status" != 'completed' || "$review_status" != 'unconfirmed' ]]; then
    :
  elif [[ -z "$integration_branch" ]]; then
    reason='The completed run does not record an integration branch, so final-review recovery cannot identify a safe target.'
  elif [[ -z "$trust_branch" || -z "$trust_head" ]]; then
    reason='The completed run is missing valid immutable finalization trust, so recovery cannot choose a branch or head.'
  elif [[ "$integration_branch" != "$trust_branch" || "$state_branch" != "$trust_branch" ]]; then
    reason='Run summary or state conflicts with the immutable finalization trust.'
  elif ! _branch_exists "$integration_branch"; then
    reason='The recorded integration branch no longer exists.'
  elif ! _check_recorded_integration_head_is_valid "$run_id" "$integration_branch"; then
    reason='The recorded integration branch head no longer matches immutable trust and integrated ticket evidence.'
  else
    branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$integration_branch^{commit}")"
    if [[ "$branch_head" != "$trust_head" ]]; then
      reason='The integration branch moved away from the immutable finalization head.'
    elif ! git -C "$PROJECT_ROOT" merge-base --is-ancestor "$(_jq_text '.base.commit' "$trust_file")" "$branch_head" >/dev/null 2>&1; then
      reason='The immutable run base is not an ancestor of the finalization head.'
    elif ! canonical_worktree="$(_check_canonical_integration_worktree_path "$run_id")"; then
      reason='The canonical integration worktree path is outside its owned root or crosses a symbolic link.'
    else
      current_branch="$(git -C "$PROJECT_ROOT" branch --show-current 2>/dev/null || true)"
      worktree_path="$(_worktree_path_for_branch "$integration_branch" 2>/dev/null || true)"
      if [[ "$current_branch" == "$integration_branch" ]]; then
      reason='The integration branch is checked out in the main project worktree; switch away before bounded recovery.'
      elif [[ -n "$worktree_path" ]] && [[ "$(_path_normalize_abs "$worktree_path")" != "$canonical_worktree" ]]; then
        reason='The recorded integration branch is checked out in a noncanonical worktree; bounded recovery fails closed.'
      elif [[ -n "$worktree_path" ]] && ! _git_worktree_is_clean "$worktree_path"; then
        reason='The canonical integration worktree has uncommitted changes; bounded recovery preserved them and stopped.'
      elif [[ -n "$worktree_path" ]] && ! _check_integration_worktree_metadata_is_valid "$run_id" "$integration_branch" "$branch_head" "$worktree_path"; then
        reason='The canonical integration worktree does not have the required branch, head, and Git metadata assignment.'
      elif [[ -z "$worktree_path" && -e "$canonical_worktree" ]]; then
        reason='The canonical integration worktree path exists without an authoritative Git worktree assignment.'
      else
        jq -nc --arg branch "$integration_branch" --arg head "$branch_head" --arg worktree "$canonical_worktree" '{
        action:"rerun_final_review",
        target:{type:"final_review",reason:"final_review_unconfirmed",integration_branch:$branch,head:$head,worktree:$worktree},
        auto_fixable:true,
        classification:"bounded_existing_recovery",
        reason:"The completed run has an established integration branch and only its final review is unconfirmed."
      }'
        return 0
      fi
    fi
  fi

  jq -nc --arg reason "$reason" '{
    action:null,
    target:null,
    auto_fixable:false,
    classification:"not_auto_fixable",
    reason:$reason
  }'
}

_check_assert_final_review_target_ownership() {
  local branch_head worktree_path

  _run_finalization_trust_matches "$RUN_ID" "$_check_expected_integration_branch" "$_check_expected_integration_head" \
    || _error 'The run integration branch no longer matches immutable finalization trust.'
  _check_recorded_integration_head_is_valid "$RUN_ID" "$_check_expected_integration_branch" \
    || _error 'The run integration branch head no longer matches a recorded integrated commit.'
  branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$_check_expected_integration_branch^{commit}" 2>/dev/null || true)"
  [[ "$branch_head" == "$_check_expected_integration_head" ]] \
    || _error 'The run integration branch moved during bounded final-review recovery.'
  worktree_path="$(_worktree_path_for_branch "$_check_expected_integration_branch" 2>/dev/null || true)"
  [[ -n "$worktree_path" && "$(_path_normalize_abs "$worktree_path")" == "$_check_expected_integration_worktree" ]] \
    || _error 'The run integration branch is not checked out in its owned recovery worktree.'
  _check_integration_worktree_metadata_is_valid "$RUN_ID" "$_check_expected_integration_branch" "$_check_expected_integration_head" "$worktree_path" \
    || _error 'The owned recovery worktree no longer matches the required branch, head, and Git assignment.'
}

_check_cleanup_final_review_worktree() {
  local output branch_head assigned

  _check_assert_final_review_target_ownership
  if ! output="$(git -C "$PROJECT_ROOT" worktree remove "$_check_expected_integration_worktree" 2>&1)"; then
    _error "Could not remove the finalized check recovery worktree without force: ${output:-git worktree remove failed}"
  fi
  [[ ! -e "$_check_expected_integration_worktree" ]] \
    || _error 'Git reported successful check recovery cleanup but the canonical integration worktree still exists.'
  assigned="$(_worktree_path_for_branch "$_check_expected_integration_branch" 2>/dev/null || true)"
  [[ -z "$assigned" ]] \
    || _error 'The finalized integration branch is still assigned to a worktree after check recovery cleanup.'
  branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$_check_expected_integration_branch^{commit}" 2>/dev/null || true)"
  [[ "$branch_head" == "$_check_expected_integration_head" ]] \
    || _error 'Check recovery cleanup did not preserve the authoritative integration branch at its reviewed commit.'
}

_check_rerun_final_review_json() {
  local report_json="$1"
  local summary_file summary_json processed_json failed_json blocked_json pending_proof_json
  local serialized_worktree _check_expected_integration_branch _check_expected_integration_head _check_expected_integration_worktree

  summary_file="$(_run_summary_file_for_id "$RUN_ID")"
  [[ -n "$summary_file" && -f "$summary_file" ]] || _error 'Cannot rerun final review without the recorded run summary.'
  summary_json="$(jq -c '.' "$summary_file")"
  processed_json="$(printf '%s\n' "$summary_json" | jq -c '.processed // []')"
  failed_json="$(printf '%s\n' "$summary_json" | jq -c '.failed // []')"
  blocked_json="$(printf '%s\n' "$summary_json" | jq -c '.blocked // []')"
  pending_proof_json="$(printf '%s\n' "$summary_json" | jq -c '.pending_proof // []')"
  [[ "$(printf '%s\n' "$summary_json" | jq -r '.backlog_complete // false')" == 'true' ]] \
    || _error 'Final review can only be rerun after the recorded backlog is complete.'
  [[ "$(printf '%s\n' "$pending_proof_json" | jq 'length')" -eq 0 ]] \
    || _error 'Final review cannot be rerun while target-runtime proof is pending.'

  VERIFICATION_LEVEL="$(printf '%s\n' "$summary_json" | jq -r '.verification_level // "medium"')"
  export VERIFICATION_LEVEL
  _check_expected_integration_branch="$(printf '%s\n' "$report_json" | jq -r '.fix_eligibility.target.integration_branch // empty')"
  _check_expected_integration_head="$(printf '%s\n' "$report_json" | jq -r '.fix_eligibility.target.head // empty')"
  serialized_worktree="$(printf '%s\n' "$report_json" | jq -r '.fix_eligibility.target.worktree // empty')"
  [[ -n "$_check_expected_integration_branch" && -n "$_check_expected_integration_head" && -n "$serialized_worktree" ]] \
    || _error 'Bounded final-review recovery is missing its locked branch identity.'
  # MSYS may rewrite a path while it passes through jq. Convert the locked JSON
  # value back to the shell's absolute form before comparing owned paths.
  _check_expected_integration_worktree="$(_path_normalize_abs "$serialized_worktree")"
  [[ "$_check_expected_integration_worktree" == "$(_check_canonical_integration_worktree_path "$RUN_ID")" ]] \
    || _error 'Bounded final-review recovery did not retain the canonical worktree target.'
  _check_prepare_canonical_integration_worktree "$RUN_ID" "$_check_expected_integration_branch" "$_check_expected_integration_head"
  _check_assert_final_review_target_ownership
  _state_prepare_run_finalization
  _run_final_goal_gate_if_needed 'true' "$processed_json" "$failed_json" "$blocked_json" "$pending_proof_json" _check_assert_final_review_target_ownership true
  if [[ "$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.failure_reason // empty')" == 'reviewer_mutated_worktree' ]]; then
    _error 'Final review modified the integration worktree; Goldfish restored the owned worktree and rejected the review.'
  fi
  [[ "$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.reviewed_commit_sha // empty')" == "$_check_expected_integration_head" ]] \
    || _error 'Final review did not persist the exact locked integration commit.'

  _check_assert_final_review_target_ownership
  _write_pr_message_artifact "$RUN_SPEC_REEVALUATION_JSON" "$RUN_RECOVERY_JSON" "$processed_json" "$failed_json" "$blocked_json"

  jq -c \
    --arg goal_status "$RUN_GOAL_STATUS" \
    --arg pr_message_file "${RUN_PR_MESSAGE_FILE:-}" \
    --arg integration_branch "${INTEGRATION_BRANCH:-}" \
    --arg integration_dir "${INTEGRATION_DIR:-}" \
    --argjson ready_for_pr "$(if [[ "$RUN_READY_FOR_PR" == 'true' ]]; then printf 'true'; else printf 'false'; fi)" \
    --argjson spec_reevaluation "$RUN_SPEC_REEVALUATION_JSON" \
    --argjson recovery "$RUN_RECOVERY_JSON" \
    '.goal_status = $goal_status
     | .ready_for_pr = $ready_for_pr
     | .spec_reevaluation = $spec_reevaluation
     | .recovery = $recovery
     | .integration_branch = (if $integration_branch == "" then .integration_branch else $integration_branch end)
     | .integration_dir = (if $integration_dir == "" then .integration_dir else $integration_dir end)
     | .pr_message_file = (if $pr_message_file == "" then .pr_message_file else $pr_message_file end)' \
    "$summary_file" | _atomic_replace_canonical_file "$summary_file" 'run summary'
  _check_assert_final_review_target_ownership
  _state_record_run_final_outcome "$RUN_SPEC_REEVALUATION_JSON" "$RUN_GOAL_STATUS" "$RUN_READY_FOR_PR" "$RUN_RECOVERY_JSON"
  # Ready state is the final durable write. Only then remove the clean disposable
  # checkout; non-forced removal preserves unexpected changes on failure paths.
  _check_cleanup_final_review_worktree

  jq -nc \
    --arg summary_file "$summary_file" \
    --arg report_file "$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.report_file // empty')" \
    --arg json_file "$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.json_file // empty')" \
    --arg status "$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.status // "unknown"')" \
    --arg integration_branch "$_check_expected_integration_branch" \
    --arg integration_head "$_check_expected_integration_head" \
    '{summary_file:$summary_file,final_review_report_file:$report_file,final_review_json_file:$json_file,final_review_status:$status,integration_branch:$integration_branch,integration_head:$integration_head,integration_worktree_removed:true}'
}

_check_run_bounded_fix_json() {
  local run_id="$1" diagnosed_report_json="$2"
  local before_snapshot_json before_report_json before_json action_json action_output='' action_error='' action_error_file
  local after_snapshot_json after_report_json after_identity_json after_json status='not_auto_fixable' attempted=false changed=false evidence_json='null'
  local scope ticket_id

  scope="$(printf '%s\n' "$diagnosed_report_json" | jq -r '.scope // "run"')"
  ticket_id="$(printf '%s\n' "$diagnosed_report_json" | jq -r '.ticket_id // empty')"
  before_snapshot_json="$(_check_capture_report_snapshot_json "$run_id" "$ticket_id")"
  before_report_json="$(printf '%s\n' "$before_snapshot_json" | jq -c '.report')"
  before_json="$(_check_fix_snapshot_json "$before_report_json")"
  action_json="$(printf '%s\n' "$before_report_json" | jq -c '.fix_eligibility')"
  if [[ "$(printf '%s\n' "$action_json" | jq -r '.auto_fixable')" == 'true' ]]; then
    attempted=true
    action_error_file="$(mktemp "${RUN_DIR}/check-fix-error.XXXXXX")"
    if action_output="$(_check_rerun_final_review_json "$before_report_json" 2>"$action_error_file")"; then
      evidence_json="$(printf '%s\n' "$action_output" | jq -c '.')"
    else
      status='failed'
      action_error="$(if [[ -s "$action_error_file" ]]; then cat "$action_error_file"; fi; if [[ -n "$action_output" ]]; then printf '%s\n' "$action_output"; fi)"
    fi
    rm -f "$action_error_file"
  fi

  after_snapshot_json="$(_check_capture_report_snapshot_json "$run_id" "$ticket_id")"
  after_report_json="$(printf '%s\n' "$after_snapshot_json" | jq -c '.report')"
  after_identity_json="$(printf '%s\n' "$after_snapshot_json" | jq -c '.input_identity')"
  after_json="$(_check_fix_snapshot_json "$after_report_json")"
  if [[ "$before_json" != "$after_json" ]]; then
    changed=true
  fi

  if [[ "$attempted" == 'true' && "$status" != 'failed' ]]; then
    if [[ "$(printf '%s\n' "$after_json" | jq -r '.ready_for_pr')" == 'true' ]]; then
      status='resolved'
    else
      status='attempted_unresolved'
    fi
  fi

  printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$after_report_json" "$after_identity_json" "$action_json" "$before_json" "$after_json" "$evidence_json" | jq -sc \
    --arg status "$status" \
    --arg error "$action_error" \
    --argjson attempted "$attempted" \
    --argjson changed "$changed" \
    '.[0] as $report | .[1] as $input_identity | .[2] as $action | .[3] as $before | .[4] as $after | .[5] as $action_evidence | {
      report:$report,
      input_identity:$input_identity,
      fix:{
        requested:true,
        status:$status,
        attempted:$attempted,
        changed:$changed,
        action:$action,
        before:$before,
        after:$after,
        evidence:{command_lock:{acquired:true,command:"check"},action:$action_evidence},
        error:(if $error == "" then null else $error end)
      }
    }'
}

# ── Output Rendering ──────────────────────────────────────────────────────────
_check_human_run_status() {
  case "${1:-}" in
    completed) printf 'completed' ;;
    active) printf 'in progress' ;;
    blocked|partial_failure) printf 'needs attention' ;;
    awaiting_approval) printf 'waiting for approval' ;;
    completed_pending_proof) printf 'waiting for proof' ;;
    no_ready_tickets) printf 'no ready tickets' ;;
    pre_summary_failure) printf 'stopped before startup completed' ;;
    '') printf '-' ;;
    *) printf '%s' "${1//_/ }" ;;
  esac
}

_check_human_review_status() {
  case "${1:-}" in
    accomplished) printf 'passed' ;;
    partially_accomplished) printf 'incomplete' ;;
    not_accomplished) printf 'failed' ;;
    unconfirmed) printf 'not confirmed' ;;
    not_run|'') printf 'not started' ;;
    *) printf '%s' "${1//_/ }" ;;
  esac
}

_print_check_report() {
  local report_json="$1"
  local summary_file raw_status raw_review

  print_banner 'g8ldfish check'
  print_field 'Run' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.run_id')")" 17
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.scope // "run"')" == "ticket" ]]; then
    print_field 'Ticket' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.ticket_id')")" 17
  fi
  raw_status="$(printf '%s\n' "$report_json" | jq -r '.status // empty')"
  raw_review="$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.status // empty')"
  print_field 'Status' "$(_terminal_safe_line "$(_check_human_run_status "$raw_status")")" 17
  print_field 'Final review' "$(_terminal_safe_line "$(_check_human_review_status "$raw_review")")" 17
  print_field 'PR readiness' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r 'if .ready_for_pr == true then "ready" elif .ready_for_pr == false then "not ready" else "-" end')")" 17
  print_field 'Integrated' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r 'if ((.processed // []) | length) == 0 then "-" else ((.processed // []) | join(", ")) end')")" 17
  print_field 'Failed' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r 'if ((.failed // []) | length) == 0 then "-" else ((.failed // []) | join(", ")) end')")" 17
  print_field 'Blocked' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r 'if ((.blocked // []) | length) == 0 then "-" else ((.blocked // []) | join(", ")) end')")" 17
  print_field 'Pending proof' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r 'if ((.pending_proof // []) | length) == 0 then "-" else ((.pending_proof // []) | join(", ")) end')")" 17
  print_field 'Awaiting approval' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r 'if ((.approval_needed // []) | length) == 0 then "-" else ((.approval_needed // []) | join(", ")) end')")" 17
  summary_file="$(printf '%s\n' "$report_json" | jq -r '.summary_file // empty')"
  [[ -n "$summary_file" ]] || summary_file='not written'
  print_field 'Summary' "$(_terminal_safe_line "$summary_file")" 17
  if [[ "$(printf '%s\n' "$report_json" | jq -r 'has("check_report")')" == "true" ]]; then
    if [[ "$(printf '%s\n' "$report_json" | jq -r '.check_report.available // false')" == 'true' ]]; then
      print_field 'Check report' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.check_report.report_file')")" 17
    else
      print_field 'Check report' 'unavailable; deterministic diagnosis follows' 17
      if [[ "${VERBOSE_OUTPUT:-false}" == 'true' ]]; then
        print_field 'Report error' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.check_report.error // "unknown"')")" 17
      fi
    fi
  fi
  if [[ "$(printf '%s\n' "$report_json" | jq -r 'has("fix")')" == "true" ]]; then
    _print_check_fix_summary "$report_json"
  fi
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ]]; then
    _print_check_recovery_guidance "$report_json"
  fi

  _print_check_issues "$report_json"
  _print_check_next_steps "$report_json"
}

_print_check_fix_summary() {
  local report_json="$1" status before_status after_status

  status="$(printf '%s\n' "$report_json" | jq -r '.fix.status // "unknown"')"
  case "$status" in
    resolved) status='resolved by bounded recovery' ;;
    attempted_unresolved) status='attempted; further work remains' ;;
    not_auto_fixable) status='not automatically fixable' ;;
    failed) status='bounded recovery failed' ;;
  esac
  before_status="$(printf '%s\n' "$report_json" | jq -r '(.fix.before.status // "unknown") + "; final review " + (.fix.before.final_review_status // "not run") + "; PR ready " + ((.fix.before.ready_for_pr // false) | tostring)')"
  after_status="$(printf '%s\n' "$report_json" | jq -r '(.fix.after.status // "unknown") + "; final review " + (.fix.after.final_review_status // "not run") + "; PR ready " + ((.fix.after.ready_for_pr // false) | tostring)')"
  print_field 'Fix status' "$(_terminal_safe_line "$status")" 17
  print_field 'Before fix' "$(_terminal_safe_line "$before_status")" 17
  print_field 'After fix' "$(_terminal_safe_line "$after_status")" 17
  if [[ "${VERBOSE_OUTPUT:-false}" == 'true' && "$(printf '%s\n' "$report_json" | jq -r '.fix.error // empty')" != '' ]]; then
    print_field 'Fix error' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.fix.error')")" 17
  fi
}

_print_check_recovery_guidance() {
  local report_json="$1"

  _out ''
  print_section 'Recovery Guidance'
  print_field 'What happened' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.recovery.what_happened')")" 19
  if [[ "${VERBOSE_OUTPUT:-false}" == 'true' && "$(printf '%s\n' "$report_json" | jq -r '.recovery.error // empty')" != '' ]]; then
    print_field 'Error' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.recovery.error')")" 19
  fi
  print_field 'What Goldfish tried' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.recovery.what_tried')")" 19
  print_field 'What remains' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.recovery.what_remains')")" 19
  print_field 'Recommended fix' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.recovery.recommended_fix')")" 19
  _out ''
  print_section 'Reusable Agent Prompt'
  _out "$(_terminal_safe_text "$(printf '%s\n' "$report_json" | jq -r '.recovery.agent_fix_prompt')")"
  print_field 'Next command' "$(_terminal_safe_line "$(printf '%s\n' "$report_json" | jq -r '.recovery.next_command')")" 19
}

_print_check_issues() {
  local report_json="$1"
  local issue_count dependency_count

  issue_count="$(printf '%s\n' "$report_json" | jq '.issues | length')"
  if [[ "$issue_count" -gt 0 ]]; then
    _out ''
    print_section 'Issues'
    if [[ "${VERBOSE_OUTPUT:-false}" == 'true' ]]; then
      printf '%s\n' "$report_json" | jq -r '
        .issues[]
          | "  " + (if (.id // null) == null then "Run" else "Ticket " + (.id | tostring) end) + " (" + (.category // "issue") + ")"
          + "\n    Reason: " + ((.reason // "") | if . == "" then "unknown" else . end)
          + "\n    Summary: " + ((.summary // "") | if . == "" then "No summary captured." else . end)
          + (if ((.error // "") != "") then "\n    Error: " + .error else "" end)
          + (if ((.recommended_fix // "") != "") then "\n    Recommended fix: " + .recommended_fix else "" end)
          + (if ((.agent_fix_prompt // "") != "") then "\n    Agent fix prompt:\n      " + (.agent_fix_prompt | gsub("\n"; "\n      ")) else "" end)
          + (if ((.recommended_next_step // "") != "") then "\n    Next: " + .recommended_next_step else "" end)
          + (if ((.quality_review.status // "") != "") then
              "\n    Quality: " + (.quality_review.status // "unknown")
              + (if ((.quality_review.highest_severity // "") != "") then " (" + (.quality_review.highest_severity // "") + ")" else "" end)
              + (if ((.quality_review.report_file // "") != "") then "\n    Quality report: " + .quality_review.report_file else "" end)
              + (if (((.quality_review.findings // []) | length) > 0) then
                  "\n    Findings:"
                  + ((.quality_review.findings // [])
                    | map("\n      - [" + (.severity // "unknown") + "/" + (.category // "unknown") + "] " + (.evidence // ""))
                    | join(""))
                else "" end)
            else "" end)
          + (if ((.independent_verification.status // "") != "") then
              "\n    Independent verification: " + (.independent_verification.status // "unknown")
              + (if ((.independent_verification.candidate_sha // "") != "") then "\n    Verified candidate: " + .independent_verification.candidate_sha else "" end)
              + (if (((.independent_verification.findings // []) | length) > 0) then
                  "\n    Verification findings:"
                  + ((.independent_verification.findings // [])
                    | map("\n      - [" + (.severity // "unknown") + "/" + (.category // "unknown") + "] " + (.evidence // ""))
                    | join(""))
                else "" end)
            else "" end)
          + (if ((.log_file // "") != "") then "\n    Log: " + .log_file else "" end)
          + (if (.evidence.worker_exit_code? != null) then "\n    Exit: " + (.evidence.worker_exit_code | tostring) else "" end)
          + (if ((.completion_report_file // "") != "") then "\n    Completion: " + .completion_report_file else "" end)
          + "\n"
      ' | _terminal_safe_text | while IFS= read -r line; do
        _out "$line"
      done
    else
      printf '%s\n' "$report_json" | jq -r '
        . as $report
        | $report.issues[]
          | select((.reason // "") != "await_dependencies")
          | if (((.reason // "") == "proof_inconclusive" or (.reason // "") == "proof_harness_failure")
              and (.implementation_status // "") == "complete") then
              "  Ticket " + (.id | tostring) + " needs another proof check"
              + "\n\n    The code was completed and saved. No work was lost."
              + "\n\n    Goldfish could not confirm:"
              + (if ((.unmet_proof // []) | length) > 0 then
                   ((.unmet_proof // []) | map("\n      - " + .) | join(""))
                 else "\n      - One or more required runtime checks did not produce trustworthy evidence." end)
              + "\n\n    Implementation attempts   " + ((.implementation_attempts // .attempt // 0) | tostring)
              + "\n    Proof repair attempts     " + ((.proof_repair_attempts_used // 0) | tostring)
              + " of " + ((.proof_repair_attempts_allowed // 0) | tostring)
              + (if .automatic_proof_repair_available == true then
                   "\n\n    Goldfish will repeat only the proof check automatically."
                 else
                   "\n\n    Goldfish cannot safely repeat this proof check automatically. The saved code needs targeted review."
                   + "\n\n    Reusable agent prompt:\n      " + (.agent_fix_prompt | gsub("\n"; "\n      "))
                 end)
              + "\n\n    Next command: " + .next_command
              + "\n"
            else
              "  " + (if (.id // null) == null then "Run needs attention" else "Ticket " + (.id | tostring) + " needs attention" end)
              + "\n    What happened: " + .what_happened
              + "\n    What Goldfish tried: " + .what_tried
              + "\n    What remains: " + .what_remains
              + "\n    Recommended fix: " + .recommended_fix
              + "\n\n    Reusable agent prompt:\n      " + (.agent_fix_prompt | gsub("\n"; "\n      "))
              + "\n\n    Next command: " + .next_command
              + "\n"
            end
      ' | _terminal_safe_text | while IFS= read -r line; do
        _out "$line"
      done
      dependency_count="$(printf '%s\n' "$report_json" | jq '[.issues[] | select((.reason // "") == "await_dependencies")] | length')"
      if [[ "$dependency_count" -gt 0 ]]; then
        if [[ "$(printf '%s\n' "$report_json" | jq '[.issues[] | select((.reason // "") != "await_dependencies")] | length')" -gt 0 ]]; then
          _outf '  Waiting: %s ticket(s) will continue after the root issue is fixed.\n' "$dependency_count"
        else
          _outf '  Waiting: %s ticket(s) are waiting for unfinished dependencies.\n' "$dependency_count"
        fi
      fi
    fi
  fi
}

_print_check_next_steps() {
  local report_json="$1"
  local next_count root_issue_count

  next_count="$(printf '%s\n' "$report_json" | jq '.next_steps | length')"
  [[ "$next_count" -gt 0 ]] || return 0
  root_issue_count="$(printf '%s\n' "$report_json" | jq '[.issues[]? | select((.reason // "") != "await_dependencies")] | length')"
  if [[ "${VERBOSE_OUTPUT:-false}" != 'true' && ( "$root_issue_count" -gt 0 || "$(printf '%s\n' "$report_json" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ) ]]; then
    return 0
  fi
  _out ''
  print_section 'Recommended Steps'
  printf '%s\n' "$report_json" | jq -r '
    .next_steps[]
    | if (.ticket_id // null) == null then
        "  - " + .command
      else
        "  - Ticket " + (.ticket_id | tostring) + ": " + .command
      end
  ' | _terminal_safe_text | while IFS= read -r line; do
    _out "$line"
  done
}
