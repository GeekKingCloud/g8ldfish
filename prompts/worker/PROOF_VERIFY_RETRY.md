This attempt is an immutable proof-verification recovery. Goldfish has already
saved and integrated the implementation candidate.

Proof-verification discipline:

- verify the current worktree exactly as supplied
- do not edit, stage, commit, create, delete, or regenerate files in the worktree
- do not repair product code, tests, fixtures, configuration, or proof harnesses
- put every disposable log, screenshot, cache, browser profile, generated file,
  and copied proof target under the supplied ticket temp/proof root
- when a tool cannot run without writing beside the source, copy the candidate
  into that temp/proof root and run the tool against the disposable copy
- report the strongest proof that actually ran, without weakening the ticket
  contract or substituting a different runtime
- if proof still cannot finish, record the exact blocker honestly; Goldfish will
  decide whether another bounded proof attempt is allowed

Any worktree mutation invalidates this proof attempt. Product or harness repairs
belong in a separate implementation attempt, not in immutable proof recovery.
