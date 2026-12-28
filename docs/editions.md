# Geared editions

Geared has two builds. Both use the same ingestion, analytics and reporting code. The [original edition proposal](archive/editions.md) describes an Enterprise license key. Geared has no Enterprise build.

## Community

Run Community on your own servers with PostgreSQL. One installation serves one organization with any number of teams. You do not need a Geared Cloud account.

- [Create the first administrator](installation.md#add-the-first-admin) and invite users. Configure SMTP for email invitations and login links. Production never writes login emails to the log.
- You can [configure one OpenID Connect provider](oidc.md). Email login remains available.
- Assign the admin, lead or member role. [Access by role](access.md) covers reports, downloads and the audit log. Team filters do not restrict access.

## Cloud

Geared runs Cloud for approved organizations. A user can have different roles in different organizations. Each new organization has a separate PostgreSQL schema. The original installation keeps its data in the public schema.

Cloud adds an operator console, organization selection, owner invitations and member management. See [Cloud authentication](../cloud/README.md) for WorkOS settings and [Cloud organizations](design/cloud-organizations.md) for access checks and storage.

## Build and license

| Build | Selection | Source |
| --- | --- | --- |
| Community | Default or `GEARED_EDITION=community` | Shared code under the [Community license](../LICENSE) |
| Cloud | `GEARED_EDITION=cloud` | Shared code plus `cloud/` under [separate terms](../cloud/LICENSE) |

Set the variable before Mix compiles the application. For Docker, pass it as a build argument. Changing the variable at runtime cannot add Cloud modules. Use separate databases for the two builds.

The Community server uses the Functional Source License 1.1 with Apache 2.0 as the future license. The CLI uses Apache 2.0. See the [distribution checks](supply-chain.md#review-the-distribution) before publishing a release.
