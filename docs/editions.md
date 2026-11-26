# Editions: what is open source, what is Enterprise and what is SaaS only

Status: proposal. Nothing in this document is built yet.

Geared has three editions. They share one core. They differ only in the code that they add on top of the core.

| Edition | Who runs it | How a team gets it |
|---|---|---|
| Community | The customer, on its own servers | Free, open source |
| Enterprise | The customer, on its own servers | The Community build plus a paid license key |
| Cloud (SaaS) | Geared | A paid plan |

## Rules

1. The core is the same code in every edition. The core is ingest, the rollups, the analytics pages, the client and the integrations. No edition has its own version of a core module.
2. An edition adds code. It does not switch core code off. A check such as "is this the SaaS?" never appears in core code.
3. Every tenant table has an `org_id`. A self-hosted install has one default org. So every query runs the same way in every edition, and Cloud only adds the code that creates and manages more orgs.
4. The self-hosted install stays small. It needs the app and Postgres. It needs no SMTP server, no payment provider keys and no second database.
5. A feature goes into Cloud only when it matters only to the people who run Geared for many companies. A feature that large companies need on their own servers goes into Enterprise, so it works in Cloud and with a license key on self-hosted installs.

## Feature split

### Community (open source)

- Ingest: OpenTelemetry (logs and metrics), agent hooks, the Rust client and the OpenCode plugin.
- All analytics pages: overview with Leverage, Friction and Wear, people and person pages, delivery, outcomes, context and cost, usage, changes, permissions, configurations and sessions.
- Rollups and the backfill.
- Integrations: GitHub sync, deployments, Slack digest and budget alerts, annotations, paid seats.
- Data controls: raw data retention, and the team-only mode that hides person pages (planned). Privacy controls are not a paid feature.
- Login:
  - A first-run admin, created on the first visit.
  - Email login with a magic link. Without a mailer, the server writes the login link to its log.
  - Sign in with Google and Sign in with GitHub.
- Roles: admin, lead and member, with invites inside the one org.

### Enterprise (license key on self-hosted installs, included in Cloud plans)

- Single sign-on with an identity provider: SAML and OpenID Connect (for example Okta, Microsoft Entra ID, Google Workspace as an identity provider, Keycloak).
- Required single sign-on: the org turns off other login methods.
- SCIM: the identity provider adds and removes people.
- Audit log: who changed settings, roles, tokens and retention, and who viewed person pages.
- Custom roles and access rules beyond admin, lead and member.

### Cloud only (SaaS)

- Multi-tenancy: public signup, more than one org, org creation and invites across orgs.
- Billing: plans, payments, invoices and usage metering by seat or by event.
- Support tools: a Geared staff view of a customer org, with the customer's permission and an audit record.
- Operations: per-tenant encryption keys in a key management service, rate limits and abuse protection, and data residency by region.
- ClickHouse for events, when the five signals in `reports/Analytics database best practices.md` appear. Self-hosted installs stay on Postgres.

## The line on login

Self-hosted installs must let people log in, so basic login is open source. The paid line is identity provider integration: SAML or OpenID Connect with an enterprise identity provider, required single sign-on and SCIM. Sign in with Google and GitHub stays free. This line gets the least objection from users, because a small team never needs the paid part.

## Open decisions

- The mechanism that keeps Enterprise and Cloud code out of the Community build. The recommendation in `reports/Open source SaaS code separation.md`:
  - One build variable, `GEARED_EDITION`, adds a separate directory (for example `saas/lib`) to `elixirc_paths`. Code reads it with `Application.compile_env`.
  - One macro for edition-only code, used only in `router.ex` and `application.ex`.
  - Behaviours for every other seam, for example `Geared.Entitlements`. The Community implementation allows everything.
  - CI builds and tests both editions with all checks.
  - No license key at first. The behaviours keep a license key or a private Hex package possible later.
- The name of the SaaS billing unit. `Geared.Seats` already means the paid seats of each coding agent.
- The license of the core and of the Enterprise and Cloud code. Enterprise and Cloud code uses a commercial license, and customers pay for it. There are two ways to ship it. A lawyer must decide the license text.
  - Source available: the code is in the public repository, in its own directory, under a license that grants no rights without a paid key. Plausible (`extra/`), PostHog (`ee/`) and GitLab (`ee/`) do this. Customers can read and audit the code. One repository and one CI.
  - Private: the code is in a private repository or a private Hex package, and only customers get it. Oban Pro, the Grafana Enterprise build and the Mattermost Enterprise build do this. Nobody outside can read it. Two repositories to keep in sync.
- A contributor license agreement. If the core uses AGPL and Geared keeps Enterprise or Cloud code under another license, Geared needs the rights to every outside contribution. The agreement must be in place before the first outside pull request. A lawyer must decide this.
- Whether the license key works offline. Self-hosted installs that cannot reach the internet need an offline key.
- Whether Sign in with Google and GitHub need a public callback URL on self-hosted installs, and how the setup page explains this.
