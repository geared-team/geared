# Report a security issue

Send a private report to [hello@geared.team](mailto:hello@geared.team?subject=Security). Use the subject "Security". Do not open a public issue for a possible vulnerability.

Include the server version, client version, installation method, steps with synthetic data and expected impact. Remove tokens, login links, event data, backup archives and personal information.

Check the [release notes](https://github.com/geared-team/geared/releases) for fixes and affected versions. Until the first stable release, use the newest published version. The project has no separate maintenance branches.

## Operate a private installation

- Use one installation per organization. Team filters do not isolate organizations.
- Keep the database and application port private. Use HTTPS for both dashboards and ingestion.
- Give administrators access to the server console only when they need account recovery or maintenance.
- Protect backups as you protect production credentials. A backup can contain the application key and the database together.
- Exclude request parameters and Authorization headers from proxy logs. A login link gives access to an account.
- Revoke lost ingestion tokens. Check the account, device list and audit log before you resume collection.

See the [operator guide](docs/operations.md) for recovery and connection settings.
