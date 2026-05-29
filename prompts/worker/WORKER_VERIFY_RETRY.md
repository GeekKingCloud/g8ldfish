This attempt is in the verify phase. The current worktree is the implementation candidate g8ldfish is trying to validate.

Verify-phase discipline:

- start from the existing implementation candidate in the worktree
- do not throw away, rewrite, or restart implementation just because this is a
  verify retry
- run the relevant verification path against the current worktree before making
  changes
- only make the smallest concrete fix needed when verification reveals a real
  defect in the candidate
- keep verification evidence specific: command, result, artifact path, or reason
  a required proof could not run
- if verification still cannot finish, record that honestly so g8ldfish can resume
  verification again instead of restarting implementation
