# Manage Community teams and roles from a JSON file

Use this command to apply a reviewed access policy to existing Geared Community accounts. Geared reads the file only when you run the command. It sends no email.

Create the first admin and invite the other users before you run the command. Check the [access rules](access.md) before you grant a role. Team membership selects data for reports. It does not restrict access.

## Prepare the file

Save a file such as `teams.json` with both arrays. Limit access to the file and the command output. Both can contain email addresses and roles.

```json
{
  "teams": ["Platform", "Design"],
  "users": [
    {"email": "ana@example.com", "role": "lead", "teams": ["Platform", "Design"]},
    {"email": "ben@example.com", "teams": []},
    {"email": "cam@example.com", "role": "member"}
  ]
}
```

- The top-level `teams` array declares each team that the file can assign. Geared creates missing teams. It keeps existing teams and their names.
- Use 1 to 80 letters from A to Z, digits, dots, hyphens or underscores for each team name. You can use uppercase and lowercase letters.
- Each user needs an existing email address and at least one of `role` or `teams`. Geared ignores case when it compares email addresses and team names.
- Use `admin`, `lead` or `member` for the role. Keep at least one admin. Geared promotes new admins before it removes admin access.
- A user's `teams` array replaces **all** memberships for that user. An empty array removes every membership, including memberships in teams outside the file.
- Omit a field to keep its current value. Geared leaves unlisted users unchanged.
- Geared rejects unknown fields, duplicate keys, duplicate users, repeated team names in one array, invalid roles, unknown users and undeclared team references.

In the example, Ana becomes a lead and joins exactly two teams. Ben leaves all teams and keeps his role. Cam becomes a member and keeps all team memberships.

## Preview and apply

Run the commands from the release directory with the database configuration for your Community instance. Use a path that the release can read. In a container, mount the file as read-only.

1. Set the path and preview the changes.

```sh
export GEARED_TEAMS_FILE=/etc/geared/teams.json
bin/geared eval 'Geared.Accounts.TeamConfig.run!(System.fetch_env!("GEARED_TEAMS_FILE"))'
```

2. Review the JSON output. Check every role change and membership removal.
3. Apply the file.

```sh
bin/geared eval 'Geared.Accounts.TeamConfig.run!(System.fetch_env!("GEARED_TEAMS_FILE"), :apply)'
```

4. Run the preview again. Expect an empty `changes` array if the file and database still agree.

The default mode is `dry_run`. It makes no changes. Each apply reads the file again and calculates the changes from the current database. Geared blocks other writes to users, teams and memberships during the transaction. If validation or a write fails, the command exits with an error and saves no changes.
