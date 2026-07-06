#!/usr/bin/env bash
# retry_prep.sh — retry scope selection and launch prep helpers for g8ldfish runs

# ── Retry Scope Parsing ───────────────────────────────────────────────────────
_retry_run_selector() {
  local selector="${1:-latest}"
  if [[ "$selector" == "latest" ]]; then
    selector="$(_latest_run_id)"
  fi
  printf '%s\n' "$selector"
}

# ── Retry Preparation Entrypoint ──────────────────────────────────────────────
# Retry delegates mutation/archive work to clean helpers so destructive behavior
# stays in one lifecycle module.
_run_retry_prep() {
  local run_id summary_file tickets_csv ticket_id tickets_json first_ticket_json
  local run_ids_to_clean_json retry_backlog_mode clean_prep_json delete_branches

  run_id="$(_retry_run_selector "${RUN_REQUESTED:-latest}")"
  _run_logf 'Preparing retry from run %s.' "$run_id"
  summary_file="$(_run_summary_file_for_id "$run_id")"
  run_ids_to_clean_json="$(if [[ "${RETRY_RESET:-false}" == 'true' ]]; then _clean_all_run_ids_json; else jq -nc --arg id "$run_id" 'if $id == "" then [] else [$id] end'; fi)"
  retry_backlog_mode="${RETRY_BACKLOG_MODE:-failed}"

  tickets_csv="${RETRY_TICKETS_CSV:-}"
  if [[ -n "$tickets_csv" ]]; then
    tickets_json="$(jq -nc --arg tickets "$tickets_csv" '$tickets | split(",") | map(gsub("^ +| +$"; "")) | map(select(length > 0)) | unique')"
    if [[ "$(printf '%s\n' "$tickets_json" | jq 'length')" -eq 1 ]]; then
      ticket_id="$(printf '%s\n' "$tickets_json" | _jq_text '.[0]')"
    fi
  else
    if ! tickets_json="$(_clean_ticket_candidates_json "$run_id")"; then
      [[ -z "$tickets_json" ]] || printf '%s\n' "$tickets_json"
      exit 1
    fi
    if [[ "$(printf '%s\n' "$tickets_json" | jq 'length')" -eq 1 ]]; then
      ticket_id="$(printf '%s\n' "$tickets_json" | _jq_text '.[0]')"
    elif [[ "$(printf '%s\n' "$tickets_json" | jq 'length')" -eq 0 ]]; then
      tickets_json='[]'
    fi
  fi

  delete_branches='false'
  [[ "${RETRY_RESET:-false}" == 'true' ]] && delete_branches='true'
  if ! clean_prep_json="$(_clean_prepare_retry_runs_json "$run_ids_to_clean_json" "$tickets_json" "$retry_backlog_mode" "${RETRY_SCALE:-false}" "$delete_branches" "Retry source run $run_id")"; then
    [[ -z "$clean_prep_json" ]] || printf '%s\n' "$clean_prep_json"
    exit 1
  fi
  first_ticket_json="$(printf '%s\n' "$clean_prep_json" | jq -c '.tickets[0] // null')"

  RETRY_SUMMARY_JSON="$(jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg run_id "$run_id" \
    --arg summary_file "$summary_file" \
    --argjson prep "$clean_prep_json" \
    --argjson ticket "$first_ticket_json" \
    '{
      ok: true,
      project_root: $project_root,
      config_root: $config_root,
      run_id: $run_id,
      summary_file: $summary_file,
      tickets: $prep.tickets,
      ticket: $ticket,
      actions: ($prep.actions + {
        failure_count: ($ticket.actions.failure_count // null),
        approval_pending: ($ticket.actions.approval_pending // "not_pending"),
        move_ready: ($ticket.actions.move_ready // "skipped"),
        size: ($ticket.actions.size // "skipped")
      })
    }')"
  export RETRY_SUMMARY_JSON
}
