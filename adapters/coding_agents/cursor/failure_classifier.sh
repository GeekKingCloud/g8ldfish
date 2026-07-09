#!/usr/bin/env bash
# failure_classifier.sh — normalize Cursor access failures for g8ldfish core

set -euo pipefail

log_excerpt="$(cat)"
jq -nc --arg log "$log_excerpt" '
  def message_text:
    [
      (.message? | select(type == "string")),
      (.error? | select(type == "string")),
      (if (.error? | type) == "object" then
         (.error.message? | select(type == "string"))
       else empty end),
      (.result? | select(type == "string"))
    ]
    | map(select(. != ""))
    | .[0] // "Cursor rejected the coding-agent request.";

  ($log | split("\n")) as $lines
  | ($lines
      | map(try fromjson catch empty)
      | map(select(
          type == "object"
          and (.type? == "error" or (.type? == "result" and .is_error? == true))
          and (message_text | test("rate[_ -]?limit|usage limit|quota|billing|credits|authentication|not authenticated|not logged in|unauthorized|invalid api key|login required"; "i"))
        ))
      | last // null) as $structured
  | ($lines
      | map(select((try fromjson catch null) == null))
      | map(select(test("rate[_ -]?limit|usage limit|quota|billing|credits|authentication|not authenticated|not logged in|unauthorized|invalid api key|login required"; "i")))
      | last // null) as $plain
  | if $structured != null then
      {reason:"coding_agent_unavailable",message:($structured | message_text)}
    elif $plain != null then
      {reason:"coding_agent_unavailable",message:$plain}
    else
      {reason:"agent_failed"}
    end
'
