# OpenID Connect sign-in for Community

Geared Community can use one OpenID Connect (OIDC) provider. This option is off by default. Magic links remain available.

## Configure the provider

1. Set `PHX_HOST` to the public Geared hostname. Use HTTPS.
2. Register Geared as a confidential web client with the provider.
3. Register the exact callback address, for example `https://geared.example.org/users/oidc/callback`.
4. Enable the authorization code flow with Proof Key for Code Exchange (PKCE). The discovery document must list `S256`.
5. Allow the `openid` and `email` scopes. Include `sub`, `email` and the boolean `email_verified` in the signed ID token.
6. Invite each person in Geared. Get the subject identifier (`sub`) for this client from the provider administrator.

## Configure Geared

Set these environment variables on the `geared` service. Keep the client secret and the account list out of source control.

| Variable | Value |
| --- | --- |
| `GEARED_OIDC_ISSUER` | The exact HTTPS issuer, including any tenant path, for example `https://id.example.org/realms/team`. |
| `GEARED_OIDC_CLIENT_ID` | The client ID from the provider. |
| `GEARED_OIDC_CLIENT_SECRET` | The secret from the provider. |
| `GEARED_OIDC_SUBJECTS` | A JSON object that maps each exact invited email address to its subject, for example `{"alex@example.org":"42"}`. |

Recreate the server container after you change these settings. Open the login page in a private browser window. Select **Log in with OpenID Connect**. Complete sign-in within 5 minutes. Check that Geared shows the correct local role.

Geared requires a verified email address and a matching subject from the configured issuer. Geared does not create accounts, link by email alone or import provider roles. Review all subject identifiers when you change the issuer or client. Remove stale entries before you reuse an address.

## Discovery and recovery

Only configure a provider that you trust. Geared uses [Oidcc](https://hexdocs.pm/oidcc/) to discover the provider and validate tokens. The provider can publish HTTPS endpoints on other hosts. Restrict outbound access to the provider's hosts if your network requires it. Geared rejects redirects on server requests and limits each response to 1 MiB.

If sign-in fails, use a magic link. Check the callback address, issuer, subject, email spelling and verification status. Keep callback query strings out of proxy logs.

To disable OIDC, remove the four settings and recreate the server container. This change does not end existing sessions or remove access through magic links. Remove the Geared account to revoke local access.
