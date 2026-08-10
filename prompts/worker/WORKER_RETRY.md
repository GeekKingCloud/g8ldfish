This is a retry attempt. Start by reading the previous result summary, completion
report, log tail, ticket scratchpad, changelog, and lessons that g8ldfish included in
the prompt.

Retry discipline:

- narrow the retry to the reported failure or first incomplete phase
- preserve implementation and verification evidence that already worked
- do not restart the ticket from scratch unless the previous work is unusable
- prefer small corrective commits over broad rewrites
- if previous context is insufficient, record the gap honestly instead of
  guessing what happened
- update scratchpad notes with what you learned so a later retry can continue
  from this attempt
