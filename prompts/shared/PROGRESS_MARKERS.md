## Progress Markers

Emit structured progress markers to stdout while you work so g8ldfish can recover context on timeout.

Use exactly this prefix, followed by one-line JSON:

`[[orchestrator-progress]] {"type":"step","phase":"__PHASE__","status":"running","summary":"..."}`

Required JSON keys: `type`, `phase`, `status`, `summary`
Optional JSON keys: `files`, `blocker`, `next_step`, `evidence`

Emit markers at minimum:
- once at task start
- when the active step changes
- when you hit a blocker
- before verification or final review
- before exit
- during timeout wrap-up, using `type:"wrap_up"` and a concise blocker/next step summary
