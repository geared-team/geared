# Pull requests, delivery and reporting

## Pull request outcomes

The delivery page shows what happened to the pull requests that agents opened: merged, closed or open, the time to merge and the cost.

Geared links a session to a pull request in these ways:

- An agent hook. After each shell command, a PostToolUse hook in Claude Code or Codex calls the Geared client (`geared hook`). The client sends events to `POST /v1/hooks/batch`. Each event has its own repository, `HEAD` and team headers. The client sends only the pull request URL of `gh pr create` and the commit SHA of `git commit`. The command and its output stay on the machine. Geared keeps the URL, and the commit SHA with the repository. It drops the rest of the JSON. The setup page shows the hook next to the OpenTelemetry settings.
- The sync asks GitHub which pull requests contain each agent commit. This finds pull requests that a person opened from agent commits, also after a squash merge.

Geared writes nothing into commits or repositories. A commit that a person rewrites before the push, for example with a rebase, loses its link.

Use the same server address and token for hooks and OpenTelemetry. Provision the client on each machine before you distribute managed hooks.

### Human baseline

The delivery page shows agent pull requests next to human pull requests in the same repositories and the same range. A human pull request is a pull request that no agent session is linked to. Geared does not keep pull requests that bots open, for example Dependabot. A pull request from a machine without the agent hook counts as human.

The sync reads the pull request list of each repository that has agent pull requests. Each sync reads at most 3 list pages (300 pull requests) for each repository, and at most 30 human pull requests that were opened in the last 30 days. When a sync links a pull request to an agent session later, the pull request becomes an agent pull request.

For each pull request, the sync reads the pull request, its commits, reviews and files, and the check runs of its last 5 commits. That is about 10 requests for each pull request, so a sync makes at most about 330 baseline requests for each repository. Human pull requests that were open at the last read are read again, under the same cap of 30. A merged pull request is not read again after Geared has its signals.

A GitHub token allows 5,000 requests an hour.

The baseline has the same numbers for both groups: merge rate, time to merge, commits after open, reviews, time to first review and changes requested. The numbers show what happened, not why.

### Verification signals

- Test files: the share of pull requests that change a path with `test/`, `tests/`, `spec/`, `__tests__`, `_test.`, `.test.` or `_spec.`.
- CI failures: the share of pull requests with check runs where a run failed or timed out before the merge, on one of the last 5 commits. A cancelled run does not count, because a new push cancels the runs of the earlier commit.
- Rubber stamps: the share of approved pull requests with an approval and no review comments (no inline comments and no review text), or an approval at most 5 minutes after the last commit before it.

### Issue keys

Geared reads issue keys from the title, the body and the head branch of each pull request: Linear and Jira keys such as `ENG-123`, and GitHub references such as `#123`, `fixes #123` and `owner/repo#123`. A key in a branch can use small letters (`eng-123-fix`). A bare `#123` gets the repository of the pull request. The "Token cost by issue" card shows the pull requests, the merged pull requests and the token cost for each key. The cost of a session is split evenly across the keys of its pull requests.

## Deliveries

A delivery is a merged AI-assisted pull request: an agent created it, or it contains an agent commit. Its commit is the merge commit, which is the squash commit for a squash merge.

An agent commit pushed to the default branch without a pull request is not a delivery. Commits and pull requests are different units: five commits pushed directly would count five times, and the same commits in one pull request would count once. So Geared counts one unit, the pull request. Geared stores each commit without a pull request in `direct_deliveries` only so that it does not ask GitHub about that commit again.

### GitHub requests

On each sync, Geared asks GitHub for the pull requests of each agent commit that has no link yet (1 request for each commit). When the answer is empty and the commit is older than 7 days, Geared stores the commit in `direct_deliveries` and does not ask again. A younger commit is asked again on the next sync, because a person can still open a pull request for it.

The sync button on the delivery page and `mix geared.outcomes` read the commit links after the pull requests.

## Weekly digest, budgets and alerts

Open http://localhost:4000/settings to set a monthly budget in USD and a Slack incoming webhook for each team, and for all teams.

- **Weekly digest:** each Monday at 09:00 in the dashboard time zone (`GEARED_TIMEZONE`), Geared sends a digest to each webhook. The digest of a team goes to the webhook of that team. The webhook for all teams gets the digest of all teams. The digest has the Leverage and Cost sentences of the home page for the last 7 days. Each sentence shows the change from the 7 days before. The digest also has the top 3 trim findings and a link to the overview.
- **Budget alerts:** Geared sends an alert when the estimated token cost of a team in the current calendar month passes 80% and 100% of its budget. The month is in the dashboard time zone. Geared uses the same token cost estimate as Home. An alert goes to the webhook of its team, else to the webhook for all teams. A team without a webhook and without a webhook for all teams gets no alert.
- **No double sends:** a process checks every 5 minutes for a digest or alert that is due. Geared keeps each sent message in the `notify_sent` table, so a restart does not send a message again. If Geared was stopped on Monday at 09:00, it sends the digest of that week when it starts again. A failed Slack post is tried again 5 minutes later.
- **Slack errors:** Slack can refuse a webhook for good, for example with 404 `no_service` or 410 `channel_is_archived`. Geared then sends nothing more to that webhook, also no alerts of teams that use it. The settings page shows the error. Save a new webhook to send again. After a 429, Geared waits for the time in the `Retry-After` header. Other errors, such as a 5xx, are tried again 5 minutes later.
- **Test digest:** the "Send a test digest" button builds the digest and shows it on the page. It sends the digest to Slack only when the setting has a webhook, also after a Slack error. A test digest does not replace the weekly digest.
- **Plain text:** `mix geared.digest [--team NAME]` prints the digest. It sends nothing.

Geared accepts only webhook URLs that start with `https://hooks.slack.com/`. The page shows only the last 4 characters of a stored webhook. Geared keeps the webhooks out of the logs.

Geared encrypts each webhook before it writes it to Postgres:

- The cipher is AES-256-GCM from Erlang `:crypto`, with a new 12-byte nonce for each write.
- The key comes from `SECRET_KEY_BASE` through `Plug.Crypto.KeyGenerator`, with the salt `geared webhook v1`.
- The column holds base64 of a version byte, the nonce, the 16-byte tag and the ciphertext.

If `SECRET_KEY_BASE` changes or is lost, Geared cannot decrypt the stored webhooks. The settings page then shows an error for each webhook, and Geared sends nothing to it. Save each webhook again.

Older versions stored the webhooks as plain URLs. Geared still reads a plain URL, and it encrypts the URL on the next save of the setting. To encrypt all of them at once:

1. Run `mix geared.encrypt_webhooks`.
2. In a release, run `bin/geared rpc "Geared.Notify.encrypt_webhooks()"` while the server runs.

The task prints the number of webhooks that it encrypted. A second run encrypts nothing. Only an admin can open the settings page. On an install without people, everyone who can open Geared is an admin, so everyone can change the budgets and the webhooks.
