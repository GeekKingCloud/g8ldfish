# Security

g8ldfish is a local CLI that reads adapter tickets, launches coding-agent
workers, writes `.g8ldfish/` run artifacts, and manages local worktrees and
branches.

Do not store secrets, credentials, API keys, tokens, private keys, customer data,
or confidential implementation material in tickets, comments, project context,
spec files, adapter configs, worker prompts, or run logs unless you are prepared
for local tools, adapters, and workers to read it.

If you find a bug that could cause unsafe shell execution, writes outside
`.g8ldfish/` or worker worktrees, unsafe install/update behavior, unsafe adapter
execution, terminal escape injection, credential leakage, unsafe process
cleanup, or unintended branch/worktree mutation, please use GitHub's private
vulnerability reporting for this repository if it is available.

If private reporting is not available, open a regular issue with only a short
summary and ask for a private contact before sharing exploit details, local
paths, secrets, logs, generated prompts, or proof-of-concept commands.

For ordinary crashes, bad output, validation errors, or workflow bugs, open a
regular issue.
