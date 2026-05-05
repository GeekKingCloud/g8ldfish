# Goldfish -> jira Adapter

This adapter is the Jira-shaped scaffold for Goldfish.

- Put Jira-specific project overrides in `.goldfish/internal/adapters/ticket_managers/jira.env`
- Use this folder’s `config.env` as the reference template for required fields
- Worker does not yet ship a Jira runtime adapter implementation; selecting this adapter today should be treated as unsupported
