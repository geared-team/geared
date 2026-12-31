# Access by role

The [role policy](installation.md#roles) applies to pages, direct links and CSV downloads. A team filter selects data. Team membership does not grant or limit access.

| Data or action | Admin | Lead | Member |
| --- | --- | --- | --- |
| Organization and team totals, including teams with one person | All | All | All |
| Person pages and personal charts | Everyone | Everyone | Self only |
| Adoption and charts that compare people | Yes | Yes | Geared redirects Adoption to the member's page and blocks comparison charts. |
| Practices | Yes | Yes | No |
| Token cost by person and supervision by person | Everyone | Everyone | No |
| Sessions, timelines, token cost by outcome, waste and tool failures | Everyone | Everyone | Self only |
| Data health rows, device names and installation IDs | Everyone | Everyone | Self only |
| Context savings estimates | All | All | All |
| Session links in Context savings | All | All | Only on the member's personal view |
| Delivery pull requests | All with session links | All with session links | All without session links or person names |
| Changes | Read and edit | Read and edit | Read shared changes and own changes |
| Person page view history | Everyone | Self only | Self only |
| Account, personal tokens and turn labels | Self only | Self only | Self only |
| Enterprise spend and provider connections | Yes | No | No |
| Admin, rollout, settings, integrations and audit log | Yes | No | No |

A member's email must match the recorded email exactly, including case. Geared redirects a member who opens another person's page or session to the home page.

Geared checks the main session and its linked subagent threads together. If the records show conflicting owners, Geared hides the sessions and their devices from the member. A row without an email does not establish ownership. Device names and installation IDs do not grant access.

Geared keeps session facts after it deletes old events and metrics. These facts preserve links between sessions and can identify different owners on separate threads. When Geared deletes events and metrics, it keeps one email digest per session or a permanent conflict marker. Treat this digest as personal data. Geared cannot recover evidence that an earlier version already deleted.

See [ingest tokens](agents.md#ingest-tokens) for the identity rules. Personal tokens set the email. Team tokens set the team and accept the reported email. Organization tokens accept both values from the client.

## CSV downloads

| Path under `/export/` | Admin and lead | Member |
| --- | --- | --- |
| `sessions`, `outcomes`, `waste`, `tool-failures` | Everyone | Self only |
| `people`, `supervision`, `practices`, `cost-lines`, `spend?split=person` | Yes | No |
| `spend` by model, agent, repository, issue, plan or enabled team | Yes | Yes |
| `toolset`, `permissions`, `pull-requests` | Yes | Yes |

The default Token cost export groups rows by person. A member must select an aggregate breakdown, such as `/export/spend?split=model`. The pull request file omits person names and session IDs for all roles.

Geared returns HTTP 403 for a restricted export or a request for another person on a personal export. Aggregate exports ignore the `person` parameter.

## Audit log

Admins can open **Settings > Audit log** to see the last 50 events. Each entry shows the action, UTC time and current email of the linked account.

- Geared records the numeric token ID when someone creates or revokes an ingestion token. Removing a member also records each active token that Geared revokes.
- A CSV entry identifies the report when Geared starts a permitted export. It cannot confirm that the browser received the file. Geared skips denied requests and sample data.
- The server records when it prepares a person export. The command has no linked Geared account. Use host logs to identify the operator.

These entries omit token names, credentials, filters and exported data. An open installation has no signed-in actor. Deleting an account removes its link to past entries.
