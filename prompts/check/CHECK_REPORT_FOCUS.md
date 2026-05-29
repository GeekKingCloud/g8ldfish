# Check Report Focus

__FOCUS_TEXT__

Use the deterministic check JSON as the source of truth for status, ticket ids,
artifact paths, and recommended commands. Do not invent missing evidence or
reinterpret a failed/blocked state as successful.

The report should be useful to a human deciding the next g8ldfish command:

- name the run or ticket scope being diagnosed
- summarize the current state in one short paragraph
- list the highest-signal issue evidence, including log/result/report paths when
  the JSON provides them
- explain the likely cause only when the artifacts support it
- end with concrete next steps that match g8ldfish's deterministic recommendation
