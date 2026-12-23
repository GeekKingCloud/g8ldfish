#!/usr/bin/env bash
# tickets.sh — ticket normalization and dependency helpers for g8ldfish

# ── Identity Helpers ──────────────────────────────────────────────────────────
_ticket_slug() {
  printf '%s' "$1" \
    | tr '[:upper:]' '[:lower:]' \
    | sed 's/[^a-z0-9]/-/g' \
    | sed 's/--*/-/g' \
    | sed 's/^-\|-$//g' \
    | cut -c1-40 \
    | sed 's/-$//'
}

_ticket_id_is_safe() {
  local ticket_id="${1:-}"
  [[ "$ticket_id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$ ]]
}

_ticket_require_safe_id() {
  local ticket_id="${1:-}"
  if ! _ticket_id_is_safe "$ticket_id"; then
    _error "Unsafe ticket id for g8ldfish runtime paths: $ticket_id"
  fi
  printf '%s\n' "$ticket_id"
}

# ── Canonical Shape ───────────────────────────────────────────────────────────
# Ticket-manager adapters may expose different native fields, but g8ldfish core only
# consumes the canonical shape produced here.
_normalize_ticket_json() {
  jq '
    def decode_json_string:
      . as $value
      | try (("\"" + $value + "\"") | fromjson) catch $value;
    def canonical_markdown(v):
      (v // "" | tostring | gsub("\r\n"; "\n") | gsub("\r"; "\n")) as $raw
      | if ($raw | contains("\n")) then $raw
        elif (($raw | startswith("## "))
          and (($raw | contains("\\n## "))
            or ($raw | contains("\\\\n## "))
            or ($raw | contains("\\n\\n## "))
            or ($raw | contains("\\\\n\\\\n## ")))) then
          # Decode only complete serialized Markdown documents. A bounded
          # JSON-string decode preserves literal backslashes inside code while
          # removing accidental adapter serialization layers.
          reduce range(0; 4) as $pass ($raw;
            if contains("\n") then . else decode_json_string end)
        else $raw end;
    def arr(v):
      if v == null then []
      elif (v | type) == "array" then v
      elif (v | type) == "string" then (v | split(" ") | map(select(length > 0)))
      else []
      end;
    def comment_arr(v; ts):
      if v == null then []
      elif (v | type) != "array" then []
      else
        [
          v[]
          | if (type == "object") then
              {
                author: (.author // .created_by // "[adapter]"),
                text: (.text // .body // ""),
                created_at: (.created_at // .updated_at // ts)
              }
            else
              {
                author: "[adapter]",
                text: (tostring),
                created_at: ts
              }
            end
          | select((.text // "") != "")
        ]
      end;
    (if (type == "object" and has("tickets")) then .tickets else . end)
    | map(
        . as $ticket
        | ($ticket.created_at // $ticket.updated_at // "") as $ts
        | {
            id: ((.id // .number // .ticket_id) | tostring),
            title: (.title // .name // "Untitled"),
            description: canonical_markdown(.description // .body // ""),
            status: (.status // "Backlog"),
            type: (.type // "Task"),
            priority: (.priority // "P2"),
            size: (.size // "M"),
            labels: arr(.labels),
            disciplines: (
              if .disciplines != null then arr(.disciplines)
              elif .discipline != null then [(.discipline | tostring)]
              else [] end
            ),
            accountable: (if .accountable != null then arr(.accountable) else [] end),
            dependencies: (
              if .dependencies != null then arr(.dependencies)
              elif .depends_on != null then arr(.depends_on)
              else [] end
              | map(tostring)
            ),
            comments: comment_arr(.comments; $ts),
            created_by: (.created_by // "[adapter]"),
            created_at: (.created_at // .updated_at // ""),
            updated_by: (.updated_by // .created_by // "[adapter]"),
            updated_at: (.updated_at // .created_at // "")
          }
      )
  '
}

# ── Scheduling Order ──────────────────────────────────────────────────────────
_sort_ticket_array() {
  jq '
    def priority_rank(v):
      if (v | ascii_upcase) == "P0" then 0
      elif (v | ascii_upcase) == "P1" then 1
      elif (v | ascii_upcase) == "P2" then 2
      elif (v | ascii_upcase) == "P3" then 3
      else 9 end;
    def size_rank(v):
      if (v | ascii_upcase) == "XS" then 0
      elif (v | ascii_upcase) == "S" then 1
      elif (v | ascii_upcase) == "M" then 2
      elif (v | ascii_upcase) == "L" then 3
      elif (v | ascii_upcase) == "XL" then 4
      else 9 end;
    sort_by(priority_rank(.priority), size_rank(.size), .id)
  '
}

# ── Size Policy ───────────────────────────────────────────────────────────────
_ticket_normalize_size() {
  local normalized="${1^^}"
  case "$normalized" in
    XS|S|M|L|XL)
      printf '%s\n' "$normalized"
      ;;
    *)
      return 1
      ;;
  esac
}

_ticket_next_size() {
  local normalized
  normalized="$(_ticket_normalize_size "$1")" || return 1
  case "$normalized" in
    XS) printf 'S\n' ;;
    S) printf 'M\n' ;;
    M) printf 'L\n' ;;
    L) printf 'XL\n' ;;
    XL) return 1 ;;
  esac
}

# ── Empty Commit Policy ───────────────────────────────────────────────────────
# Empty commits are allowed only for proof/review tickets where completing the
# task can be a verified observation rather than a source change.
_ticket_allows_empty_commit() {
  local ticket_file="$1"
  local title description disciplines combined_text

  title="$(jq -r '.title // ""' "$ticket_file")"
  description="$(jq -r '.description // ""' "$ticket_file")"
  disciplines="$(jq -r '(.disciplines // []) | map(ascii_downcase) | join(" ")' "$ticket_file")"
  combined_text="$(printf '%s\n%s\n%s\n' "$title" "$description" "$disciplines")"

  if printf '%s\n' "$combined_text" | grep -Eqi \
    '(verification-only|may complete without source edits|may complete without tracked source edits|acceptance proof|target-runtime proof|end-to-end proof|manual proof|run .* acceptance proof|run .* verification|capture the proof output|validate the repaired branch|prove the repaired behavior|confirm the repaired behavior)'; then
    return 0
  fi

  if printf '%s\n' "$disciplines" | grep -Eqi '(^| )qa($| )|(^| )review($| )'; then
    if printf '%s\n' "$combined_text" | grep -Eqi '(proof|acceptance|verification|validate|confirm)'; then
      return 0
    fi
  fi

  return 1
}
