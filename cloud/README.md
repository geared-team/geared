# Geared Cloud authentication

Use the WorkOS Production environment for the Fly application named `geared`. Use Staging for local tests. Keep public registration off in both environments.

| WorkOS setting | Production | Staging |
| --- | --- | --- |
| Redirect URI | `https://app.geared.team/cloud/workos/callback` | `http://localhost:4000/cloud/workos/callback` |
| User invitation URL | `https://app.geared.team/cloud/workos/invitation` | `http://localhost:4000/cloud/workos/invitation` |
| Sign-in URL and sign-out return URL | `https://app.geared.team/cloud/login` | `http://localhost:4000/cloud/login` |

Enable Magic Auth and Google in AuthKit. Configure Google credentials for Production. Keep invitation delivery enabled in WorkOS.

Set `GEARED_WORKOS_CLIENT_ID` and `GEARED_WORKOS_API_KEY` from the same environment. Store the API key in Fly secrets. Never pass it as a Docker build argument.

The Fly build selects the Cloud edition. The Fly app requires the Geared Production client ID and a secret key that starts with `sk_`. It rejects `sk_test_` keys. Check the environment in WorkOS because the prefix alone cannot identify it.

Send invitations from Geared. Invitations from the WorkOS dashboard have no matching Geared membership grant. Geared requires the verified recipient address and a valid invitation at sign-in. Each link expires after 48 hours. Revocation in Geared blocks membership even if WorkOS still accepts the link.

Before rollout, test a new owner and an invited member. Check sign-in with Google and email. Verify that each account can open only its own organizations. Revoke a pending invitation and check that the link cannot grant access.

## Cloud waitlist

Deploy the Cloud migration and the server before enabling delivery. The endpoint returns HTTP 404 without a signing secret.

1. Check the existing [Loops webhook settings](https://loops.so/docs/webhooks). Loops supports one endpoint per account. Keep any existing destination.
2. Route signed requests to `https://app.geared.team/cloud/loops`. Preserve the original request body and signature headers.
3. Store the signing secret in `GEARED_LOOPS_WEBHOOK_SECRET` or use `GEARED_LOOPS_WEBHOOK_SECRET_FILE`.
4. Enable `contact.mailingList.subscribed`, `contact.mailingList.unsubscribed`, `contact.unsubscribed` and `contact.deleted`.
5. Check a new Cloud signup in `/operator/requests`. The public Cloud form uses list `cmy5u8lkbs9lp0lx84rgq4r23`.
6. Enter the organization name. Select **Approve and invite** to submit the owner invitation. Retry failed submissions under **Owner invitations**.

Only new Cloud subscriptions enter the queue. Use **New request** for earlier signups after you check their current subscription. A withdrawal removes a waiting address. Revoke issued invitations separately.
