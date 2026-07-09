#!/usr/bin/env bash
# failure_classifier.sh — normalize Codex access failures for g8ldfish core

set -euo pipefail

log_excerpt="$(cat)"
jq -nc --arg log "$log_excerpt" '
  def message_text:
    [
      (.message? | select(type == "string")),
      (.error? | select(type == "string")),
      (if (.error? | type) == "object" then
         (.error.message? | select(type == "string"))
       else empty end)
    ]
    | map(select(. != ""))
    | .[0] // "Codex rejected the coding-agent request.";

  ($log
    | split("\n")
    | map(try fromjson catch empty)
    | map(select(
        type == "object"
        and (.type? == "error" or .type? == "turn.failed")
        and (message_text | test("rate[_ -]?limit|usage limit|quota|billing|credits|authentication|not authenticated|not logged in|unauthorized|invalid api key|login required"; "i"))
      ))
    | last // null) as $failure
  | if $failure == null then
      {reason:"agent_failed"}
    else
      {reason:"coding_agent_unavailable",message:($failure | message_text)}
    end
'
