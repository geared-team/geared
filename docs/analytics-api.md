# Read instance totals from Geared Community

A business intelligence tool can read one JSON report per request. The report covers all teams. It contains no person names, session IDs, prompts or individual events. Small groups can still reveal individual activity. Give the token only to readers who can see totals for the whole instance.

## Configure access

1. Generate a separate token with `openssl rand -hex 32`.
2. Set `GEARED_ANALYTICS_TOKEN` in the Geared server environment.
3. Restart the server with the new environment.
4. Store the same token in the client secret store.

The bundled Compose file passes the variable to the Geared service. Recreate the container after a change. To revoke access, remove the variable and restart the server without it.

The token must contain at least 32 characters. Use only letters A to Z, letters a to z, digits, underscores and hyphens. Geared rejects tokens with the ingestion prefixes `gt_` and `gto_`. It also rejects the configured metrics token.

## Request a report

Send one `Authorization` header over HTTPS. Keep the token out of the URL. This example reads November 2026.

```sh
curl --fail --silent --show-error \
  -H "Authorization: Bearer $GEARED_ANALYTICS_TOKEN" \
  'https://geared.example.org/api/v1/analytics/totals?from=2026-11-01&to=2026-12-01'
```

Use `GET /api/v1/analytics/totals` with only `from` and `to`. Both dates use `YYYY-MM-DD`. The period includes `from` and excludes `to`. Both dates start at midnight UTC. Request 1 to 366 days. For consecutive periods, use the previous end date as the next start date.

## Read the response

An empty period returns HTTP 200 with zero totals.

```json
{
  "from": "2026-11-01",
  "to": "2026-12-01",
  "totals": {
    "deliveries": 0,
    "human_hours": 0.0,
    "agent_hours": 0.0,
    "spend_usd": 0,
    "sessions": 0,
    "tokens": 0,
    "commits": 0
  }
}
```

| Field | Meaning |
| --- | --- |
| `deliveries` | AI-assisted pull requests that merged during the period. |
| `human_hours` | Hours of human attention. Geared counts overlapping time once per person. |
| `agent_hours` | Hours in interactive turns for sessions with a known person. Geared counts overlapping turns once per person, as on the Attention page. |
| `spend_usd` | Estimated token cost in USD. Missing prices can reduce this total. Geared excludes enterprise billing reports. |
| `sessions` | Distinct root sessions with activity. A session can count in more than one period. |
| `tokens` | Input, output, cache read and cache creation tokens. |
| `commits` | Commits from agent events. |

Geared uses the dashboard calculations. Recent totals can change after analytics refreshes or GitHub synchronization.

| HTTP status | JSON error | Action |
| --- | --- | --- |
| 400 | `invalid_period` | Check the dates and remove extra parameters. |
| 401 | `unauthorized` | Send one bearer token that matches the server token. |
| 404 | `not_found` | Check the server token configuration. The API stays disabled without a valid token. |
