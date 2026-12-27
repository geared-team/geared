# Organizations in Geared Cloud

The private beta requires approval. The [editions guide](../editions.md) describes the license and build for each edition.

## Product boundary

One organization owns a customer's telemetry, integrations, access policy, retention, usage limits and future bill. An organization can contain many teams. A team groups people and work within that organization. A user can belong to multiple organizations with different roles. A person who sends telemetry does not need a login.

Community keeps one local organization, any number of teams, local login and existing member invitations. Its release contains no Cloud provisioning, organization switcher, operator routes, WorkOS dependency or billing code. An installation must work without a Geared account or a connection to Geared Cloud.

| Example | Expected behavior |
|---|---|
| Ana owns Acme and is a member of Beta | Ana selects an organization before she opens the dashboard. |
| Both companies have a team called Search and use the same repository | The names, sessions, pull requests, costs and notifications remain independent. |
| An operator approves Acme | The designated owner receives one invitation. The operator has no access to customer reports. |
| An engineer joins a team | This change does not grant a login or a role. |
| A person joins the Cloud waitlist | This action grants no access. Community signups stay separate. |

## Routes and access

Sign in at `/cloud/login`. Select an organization at `/o`. The preview at `/o/:slug` shows current session counts. Only a POST to `/o/:slug/open` changes the selected organization.

The browser session stores the selection. The dashboard uses the existing paths. Tabs share the browser cookie. An open LiveView keeps its original selection until it reconnects. A new HTTP request uses the current cookie. Use separate browser profiles to work with two organizations at the same time.

The server checks the login, membership and local user before it loads the dashboard. A Cloud login cannot open the original organization. Operator access does not grant access to customer data. The owner has a local admin account. Only the owner can invite people to the organization.

Ingest endpoints keep their existing paths. The server uses the organization number in the token to select a candidate schema. It verifies the complete token hash and revocation status in that schema. Existing tokens stay with the original organization. A client cannot switch organizations through telemetry attributes.

## PostgreSQL and application boundaries

The original organization keeps its tables and data in `public`. This schema also contains the Cloud operator, approval, identity and membership tables. A separate schema stores each new organization's users, settings, integrations, tokens, telemetry and reports.

- `GearedCloud.Organizations` creates the organization, membership, storage and owner in one transaction.
- The storage migration creates the tenant tables from a fixed list. It gives each table local keys, indexes, sequences and foreign keys.
- `GearedCloud.Storage` uses a bounded set of Ecto pools on each node. Each pool serves one organization. Each pool has two connections. Its search path contains only that organization's schema.
- `Geared.Tenant.run/2` restores the previous repository after a task finishes or raises an exception. Use `Geared.Tenant.wrap/1` before starting a task that reads organization data.
- The ingest buffer groups writes by organization. Scheduled jobs iterate over the original and registered organizations. Cache keys, activity topics and locks include the organization.
- The GitHub token from the environment applies only to the original organization. Each new organization can connect its own GitHub App installation.

### Access and resource limits

The migration role needs `CREATEROLE`. Keep this permission off the runtime role. Use a dedicated PostgreSQL cluster with password authentication. Restrict public grants and access to other databases. The provisioning trigger creates a login for each organization. It clears the initial password before PostgreSQL stores the row.

The application derives each password from the login name and the endpoint secret. Keep the same secret on all nodes. Restore the cluster roles and the secret with the database. A database dump alone does not include PostgreSQL roles. A secret change requires new passwords for existing logins. The public application role still manages accounts across schemas. This design does not isolate a compromised application.

Set `GEARED_CLOUD_POOL_LIMIT` to a positive integer. The default is eight pools per node, with two connections each. Add the public pools to this budget. A connected dashboard can hold a pool. At the limit, the node closes the least recently requested idle pool. If all pools have clients, a request for another pool returns HTTP 503.

Follow the [tenant migration guide](tenant-migrations.md) for upgrades. Shared migrations run on suspended organizations too. Update the provisioning function when the shared table list changes.

### Organization management

Owners can change roles, remove members and transfer ownership from the organization page. Removal revokes personal ingestion tokens. A transfer makes the previous owner an admin and cancels pending invitations.

Managers can inspect member counts, retained events, payloads and the latest event time at `/operator/organizations`. Suspension hides the organization from members and blocks new dashboard access and ingestion. Each status change records the manager and time. The original installation stays outside these controls.

### GitHub and setup

Register the GitHub App with read access to pull requests, checks and metadata. Enable user authorization during installation. Set the callback to `https://app.geared.team/github/callback`. The scheduled sync does not require webhooks.

Configure these values in the Cloud runtime. Each variable also accepts a file path through the corresponding `_FILE` variable.

- `GEARED_GITHUB_APP_SLUG` identifies the app. Use `geared-cloud` for the hosted service.
- `GEARED_GITHUB_APP_CLIENT_ID` identifies the OAuth client.
- `GEARED_GITHUB_APP_CLIENT_SECRET` authenticates the OAuth client.
- `GEARED_GITHUB_APP_PRIVATE_KEY` contains the PEM private key. Use a secret file to preserve line breaks.

An organization admin opens **Settings → Integrations** and selects **Connect GitHub**. Use a GitHub organization owner account or the owner of a personal installation. Select the required repositories. Return to the same Geared organization within 10 minutes.

Each Geared organization can connect one installation. Each installation can belong to one Geared organization. Disconnecting removes the local connection. Remove the installation on GitHub to revoke its permissions. A saved token resumes after disconnection. A failed installation token request does not activate the saved token.

Open **Setup → Organization** to check incoming events, the last successful sync, repository access and a linked session. A successful sync can return zero pull requests. Check **Data health** for failed or partial syncs. The next successful sync clears the alert. These alerts appear inside the app.

### Ingestion limits

A manager can change the request limit under **Operator → Organizations → Inspect**. Each server allows 6,000 requests per minute per organization by default. Tokens share this limit. The per-token limit also applies. A server returns HTTP 429 and a `Retry-After` header before it processes an excess request. The CLI keeps that request for retry.

## Code and release layout

Use one repository and one Mix project. Community compiles the shared code in `lib/`. Cloud also compiles `cloud/lib/`. Each edition has its own build directory. Set `GEARED_EDITION` before compilation. Changing the environment of an assembled release cannot add Cloud modules.

Keep Cloud code, tests and migrations under `cloud/`. Mix loads both migration directories for Cloud. The release build copies the Cloud migrations into the packaged migration directory. Never point the two editions at the same database.

### Try the operator queue locally

Use a separate development database. Replace the example addresses with the intended operator addresses.

```sh
unset GEARED_DEV_DB
export GEARED_EDITION=cloud
mix ecto.create
mix ecto.migrate
GEARED_FIRST_OPERATOR=manager@example.com GEARED_FIRST_REVIEWER=reviewer@example.com mix run -e 'GearedCloud.Operator.bootstrap()'
mix phx.server
```

Run the bootstrap command once. The reviewer address is optional. Geared stores grants in `cloud_operators`. Each operator must sign in with a confirmed account that matches the grant. Managers can grant and revoke access at `/operator/operators`.

Open `/operator/requests` to approve or decline a request. Send an invitation after approval. The link expires after 48 hours. Resending an invitation invalidates the previous link.

Acceptance creates the organization and its owner. The Dockerfile still builds Community. The Cloud changes require a separate deployment.

### Invite a member

1. Open **Organizations** and select the organization you own.
2. Under **Invite people**, enter the email address and select a role. The default role is **member**.
3. Select **Send invitation**. Use **Resend** to replace a link or **Revoke** to cancel one.

The recipient must confirm the address from the invitation. Each link expires after 48 hours and works once. The server uses the organization and role from the stored invitation. A recipient can keep a different role in another organization.

The roles are **member**, **lead** and **admin**. A lead can view all people in the organization. A team filter only narrows the results. An admin can manage teams and integrations. The owner keeps control of invitations.

### Verify both editions

| Command | Tests |
| --- | --- |
| `mix test` | Community first, then Cloud |
| `mix test.community` | Shared tests in Community |
| `mix test.cloud` | Shared tests and Cloud tests in Cloud |

Each edition uses a separate build and test database. Both runs receive the same arguments. Use `mix test.cloud` for files under `cloud/test/`.

```sh
mix test test/geared_web/edition_test.exs:4 --seed 33
mix test.cloud cloud/test/operators_live_test.exs
```

The `mix precommit` command runs both editions. CI runs one job per edition. Run `scripts/test-editions.sh` to compare the packaged modules and migrations.

## Planned approval and identity flow

1. The operator selects a Cloud request and checks the organization name and intended owner. Keep Loops as the source of marketing consent. Record the access decision in Geared.
2. The operator approves or declines the request. Approval reserves the URL name and creates one pending organization. Use a unique request key so retries cannot create duplicates.
3. Create the matching WorkOS organization and record its ID. Verify that automatic domain membership and automatic SSO provisioning are off before issuing an invitation.
4. Send one invitation to the owner. Record the provider invitation ID and local expiration. Resending invalidates the previous grant. Support revocation and failed delivery.
5. Verify the callback, invitation, organization, provider identity and exact verified recipient. Check the role from the original grant. Atomically consume the grant and activate the owner and organization. A mismatch grants no local access.
6. The owner connects GitHub, creates teams and issues a token. Show the first received event, last successful sync and any missing permissions.
7. Owners and admins can invite members to their own organization within the beta limit. Only Geared operators can approve another organization.

Use WorkOS AuthKit in Cloud for Google login and invitation delivery if the prototype passes. Keep application roles and access decisions in Geared. Disable public signup. A provider membership alone cannot activate a local grant. Resolve one provider organization per customer. Bind each callback to the original browser request and intended organization.

Test an existing user joining a second organization, two simultaneous tabs, a forwarded corporate invitation, expired grants and revoked sessions. Reconcile provider events with local state. Verify event authenticity, deduplicate, tolerate reordering and reconcile missed removals. Revoke local sessions and disconnect affected LiveViews on removal. A provider outage must not enable a fallback login.

If the prototype fails, use the current magic links with local invitation checks for the beta. Defer enterprise single sign-on and directory provisioning until a customer needs them. Price those connections separately.

## Planned operator console

Require individual staff accounts, multifactor authentication and a separate permission check. Record staff actions. Avoid default impersonation.

| View | Controls and evidence |
|---|---|
| Requests | Cloud requests, contact, duplicate detection, approve, reject, reason and decision history. |
| Organizations | Owner, status, member count, outstanding invites, limits, last ingest, sync errors and processing lag. |
| Invitations | Recipient, role, status, expiration, revoke and resend. Never show the invitation secret. |
| Usage | Events, bytes, storage, queue age and rate limits by organization. Keep Geared usage separate from agent spend. |
| Lifecycle | Suspend and restore access, transfer ownership, export, schedule deletion and record completion. |
| Support | Show operational metadata only. Require customer approval, a time limit and an audit trail for data access. |

Suspension blocks access, invitations, ingestion, sync and outgoing notifications. Preserve data under the retention policy. Removal from one organization must not disable other memberships. Restore a backup into an isolated environment before extracting a single customer. Verify that the export excludes other customers and that deleted data cannot return on recovery.

## Checks before deployment

1. Restore a sanitized copy of the original database in staging. Record baseline counts for events, sessions, spend, merged pull requests and hours.
2. Migrate the database with the Cloud build. Check the original tokens, URLs and totals while ingestion continues.
3. Approve two test organizations. Use the same email, team, repository and session identifiers in both.
4. Check dashboard totals, exports, jobs, notifications and revocation. Test direct links and stale browser tabs.
5. Test the runtime database role and the connection budget. Rehearse backup, restore and rollback before enabling external access.
6. After a second organization exists, use only releases that enforce organization boundaries.

## References

- [Plausible teams and roles](https://plausible.io/docs/users-roles) and [team settings](https://plausible.io/docs/team-settings)
- [PostHog organizations](https://posthog.com/docs/settings/organizations) and [projects](https://posthog.com/docs/settings/projects)
- [Ecto multi-tenancy with foreign keys](https://hexdocs.pm/ecto/multi-tenancy-with-foreign-keys.html), [PostgreSQL row security](https://www.postgresql.org/docs/current/ddl-rowsecurity.html) and [OWASP tenant isolation](https://cheatsheetseries.owasp.org/cheatsheets/Multi_Tenant_Security_Cheat_Sheet.html)
- [WorkOS invite-only signup](https://workos.com/docs/authkit/invite-only-signup), [invitation acceptance](https://workos.com/docs/authkit/invitations), [automatic membership](https://workos.com/docs/authkit/jit-provisioning), [Google OAuth](https://workos.com/docs/integrations/google-oauth), [event sync](https://workos.com/docs/events/data-syncing) and [pricing](https://workos.com/pricing)
