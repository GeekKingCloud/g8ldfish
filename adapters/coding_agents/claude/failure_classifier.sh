#!/usr/bin/env bash
# failure_classifier.sh — normalize Claude access failures for g8ldfish core

set -euo pipefail

log_excerpt="$(cat)"
jq -nc --arg log "$log_excerpt" '
  def message_text:
    [
      (.result? | select(type == "string")),
      (.error? | select(type == "string")),
      (if (.error? | type) == "object" then
         (.error.message? | select(type == "string"))
       else empty end),
      (.message? | select(type == "string")),
      (if ((.message? | type) == "object" and (.message.content? | type) == "array") then
         (.message.content[]? | select(type == "object") | .text? | select(type == "string"))
       else empty end)
    ]
    | map(select(. != ""))
    | .[0] // "Claude rejected the coding-agent request.";

  ($log
    | split("\n")
    | map(try fromjson catch empty)
    | map(select(
        type == "object"
        and .type? == "result"
        and .is_error? == true
        and (
          ((.api_error_status? | tostring) | test("^(401|403|429)$"))
          or (message_text | test("monthly spend limit|usage-credits|rate[_ -]?limit|billing|overage|not authenticated|unauthorized|invalid api key|authentication failed|login required"; "i"))
        )
      ))
    | last // null) as $failure
  | if $failure == null then
      {reason:"agent_failed"}
    else
      {reason:"coding_agent_unavailable",message:($failure | message_text)}
    end
'
