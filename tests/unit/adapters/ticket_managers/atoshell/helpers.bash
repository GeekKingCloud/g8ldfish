use_mock_atoshell_adapter_body() {
  export ORCHESTRATOR_ADAPTER_ROOT="$ORCHESTRATOR_REPO/adapters/ticket_managers"
  export ORCHESTRATOR_TEST_ADAPTER_BODY_FILE="$ORCHESTRATOR_REPO/tests/unit/adapters/ticket_managers/atoshell/worker-adapter.bash"
}

setup_mock_atoshell_adapter_operation() {
  use_mock_atoshell_adapter_body
  mkdir -p "$PROJECT_ROOT/.atoshell"

  cat > "$CONFIG_FILE" <<EOF
ADAPTER=atoshell
BASE_BRANCH=main
BASE_REMOTE=origin
VERIFY_CMD="test -f app.txt"
CODING_AGENT_DEFAULT=stub
EOF
}

write_mock_atoshell_cli() {
  write_mock_command atoshell <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

timestamp() {
  local timezone="UTC" normalized stamp
  if [[ -f ".atoshell/config.env" ]]; then
    timezone="$(config_value ".atoshell/config.env" ATOSHELL_TIMEZONE UTC)"
  fi
  normalized="$(printf '%s' "$timezone" | tr '[:upper:]' '[:lower:]')"
  case "$normalized" in
    utc|z|etc/utc)
      date -u +"%Y-%m-%dT%H:%M:%SZ"
      ;;
    mexico|mexico-city|america/mexico-city|america/mexico_city)
      stamp="$(TZ="Etc/GMT+6" date +"%Y-%m-%dT%H:%M:%S%z")"
      printf '%s:%s\n' "${stamp:0:${#stamp}-2}" "${stamp: -2}"
      ;;
    *)
      stamp="$(TZ="$timezone" date +"%Y-%m-%dT%H:%M:%S%z")"
      printf '%s:%s\n' "${stamp:0:${#stamp}-2}" "${stamp: -2}"
      ;;
  esac
}

config_value() {
  local file="$1" key="$2" default="$3"
  local value
  value="$(awk -v key="$key" -v default_value="$default" '
    $0 ~ "^[[:space:]]*" key "[[:space:]]*=" {
      value = $0
      sub("^[[:space:]]*" key "[[:space:]]*=", "", value)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
      print value
      found = 1
      exit
    }
    END {
      if (!found) print default_value
    }
  ' "$file")"
  case "$value" in
    \"*\")
      value="${value:1:${#value}-2}"
      ;;
    \'*\')
      value="${value:1:${#value}-2}"
      ;;
  esac
  printf '%s\n' "$value"
}

actor_value() {
  local actor="${1:-}"
  case "$actor" in
    ''|'[agent]')
      printf '[agent]\n'
      ;;
    [1-9]*)
      if [[ "$actor" =~ ^[1-9][0-9]*$ ]]; then
        printf 'agent-%s\n' "$actor"
      else
        printf '[agent]\n'
      fi
      ;;
    agent-[1-9]*)
      if [[ "$actor" =~ ^agent-[1-9][0-9]*$ ]]; then
        printf '%s\n' "$actor"
      else
        printf '[agent]\n'
      fi
      ;;
    *)
      printf '[agent]\n'
      ;;
  esac
}

file_for_status() {
  local status
  status="$(printf '%s' "${1:-}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')"
  case "$status" in
    backlog) printf '.atoshell/backlog.json\n' ;;
    ready|in\ progress) printf '.atoshell/queue.json\n' ;;
    done) printf '.atoshell/done.json\n' ;;
    *) printf '.atoshell/queue.json\n' ;;
  esac
}

find_ticket_file() {
  local id="$1" file
  for file in .atoshell/queue.json .atoshell/backlog.json .atoshell/done.json; do
    if jq -e --arg id "$id" 'any(.tickets[]?; (.id | tostring) == $id)' "$file" > /dev/null; then
      printf '%s\n' "$file"
      return 0
    fi
  done
  printf 'ticket not found: %s\n' "$id" >&2
  exit 1
}

normalize_status() {
  local status
  status="$(printf '%s' "${1:-}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')"
  case "$status" in
    backlog) printf 'Backlog\n' ;;
    ready) printf 'Ready\n' ;;
    in\ progress|in-progress) printf 'In Progress\n' ;;
    done) printf 'Done\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

update_json_file() {
  local file="$1"
  shift
  jq "$@" "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}

cmd="${1:-}"
shift || true
printf '%s %s\n' "$cmd" "$*" >> atoshell-calls.log
if [[ "${MOCK_ATOSHELL_FAIL_MUTATIONS:-0}" == "1" ]]; then
  case "$cmd" in
    move|edit|comment)
      printf 'mock atoshell mutation failure\n' >&2
      exit 42
      ;;
  esac
fi
case "$cmd" in
  list)
    scope="queue"
    status=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --json) shift ;;
        --status)
          status="$2"
          shift 2 ;;
        queue|backlog|done)
          scope="$1"
          shift ;;
        *)
          scope="$1"
          shift ;;
      esac
    done
    file="$(file_for_status "$scope")"
    if [[ -n "$status" ]]; then
      status="$(normalize_status "$status")"
      jq --arg status "$status" '[.tickets[]? | select(.status == $status)]' "$file"
    else
      jq '[.tickets[]?]' "$file"
    fi
    ;;
  show)
    id="$1"
    jq --arg id "$id" '
      .tickets[] | select((.id | tostring) == $id)
      | . + {blocked:false, blocked_by:[], blocking:[]}
    ' "$(find_ticket_file "$id")"
    ;;
  move)
    id="$1"
    shift
    actor=""
    status_parts=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --as)
          actor="$2"
          shift 2 ;;
        *)
          status_parts+=("$1")
          shift ;;
      esac
    done
    status="$(normalize_status "${status_parts[*]}")"
    src_file="$(find_ticket_file "$id")"
    dest_file="$(file_for_status "$status")"
    ts="$(timestamp)"
    actor="$(actor_value "$actor")"
    ticket="$(jq --arg id "$id" --arg status "$status" --arg actor "$actor" --arg ts "$ts" '.tickets[] | select((.id | tostring) == $id) | .status = $status | .updated_by = $actor | .updated_at = $ts' "$src_file")"
    if [[ "$src_file" != "$dest_file" ]]; then
      update_json_file "$src_file" --arg id "$id" 'del(.tickets[] | select((.id | tostring) == $id))'
      update_json_file "$dest_file" --argjson ticket "$ticket" '.tickets += [$ticket]'
    else
      update_json_file "$src_file" --arg id "$id" --argjson ticket "$ticket" '.tickets |= map(if (.id | tostring) == $id then $ticket else . end)'
    fi
    ;;
  edit)
    id="$1"
    shift
    size=""
    actor=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --size)
          size="$2"
          shift 2 ;;
        --as)
          actor="$2"
          shift 2 ;;
        *)
          shift ;;
      esac
    done
    file="$(find_ticket_file "$id")"
    ts="$(timestamp)"
    actor="$(actor_value "$actor")"
    update_json_file "$file" --arg id "$id" --arg size "$size" --arg actor "$actor" --arg ts "$ts" '
      .tickets |= map(if (.id | tostring) == $id then .size = $size | .updated_by = $actor | .updated_at = $ts else . end)
    '
    ;;
  comment)
    id="$1"
    body="$2"
    shift 2
    actor=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --as)
          actor="$2"
          shift 2 ;;
        *)
          shift ;;
      esac
    done
    file="$(find_ticket_file "$id")"
    ts="$(timestamp)"
    actor="$(actor_value "$actor")"
    update_json_file "$file" --arg id "$id" --arg body "$body" --arg actor "$actor" --arg ts "$ts" '
      .tickets |= map(if (.id | tostring) == $id then
        .comments = ((.comments // []) + [{author:$actor,text:$body,created_at:$ts}])
        | .updated_by = $actor
        | .updated_at = $ts
      else . end)
    '
    ;;
  *)
    printf 'unsupported atoshell mock command: %s\n' "$cmd" >&2
    exit 1
    ;;
esac
SCRIPT
}
