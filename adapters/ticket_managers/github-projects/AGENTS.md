# g8ldfish -> github-projects Adapter

This adapter is the GitHub Projects-shaped scaffold for g8ldfish.

- Put project-specific overrides in `.g8ldfish/internal/adapters/ticket_managers/github-projects.env`
- Use this folder’s `config.env` as the reference template for labels, owner, repo, and project number
- Worker does not yet ship a GitHub Projects runtime adapter implementation; selecting this adapter today should be treated as unsupported
