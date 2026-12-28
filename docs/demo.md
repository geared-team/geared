# Explore sample data in Geared Community

1. Sign in as an administrator and open **Setup**.
2. Select **Explore demo**. Wait for Geared to prepare the reports.
3. Open **Delivery** and select a pull request to see the sessions behind it.
4. Select **Exit demo** to return to **Setup**.

The demo shows 28 days of synthetic activity for 10 people across 3 teams. It includes Claude Code, Codex and Cursor sessions. You can use filters and export CSV files. The demo does not send email or alerts, or sync with GitHub.

Geared keeps the samples in a separate PostgreSQL schema called `geared_demo`. Real agents continue sending events to the regular workspace. Other users stay in their own sessions. The first visit each UTC day refreshes the sample data. Exiting the demo leaves the samples available for the next visit.

## Standalone development demo

Use a local Docker engine with Compose v2.23 or later. Install OpenSSL for the project name. Keep port 4400 free on the loopback interface.

From the repository root, run the launcher.

```sh
scripts/demo.sh
```

The launcher builds the Community image from the checkout. To use a local Community build instead, run this command with its image name.

```sh
GEARED_DEMO_IMAGE=geared:local scripts/demo.sh
```

Wait for the private admin link. Open the link in a private browser window to keep your usual login cookies separate. Confirm the login. The demo shows 28 days of synthetic activity for 22 people in four teams. The first charts can take a minute to finish.

Do not connect real clients or enter credentials. Press Ctrl+C in the terminal to remove the demo. Run the launcher again for a fresh workspace.

### Isolation

Each run uses a random Compose project and only `ops/demo/compose.demo.yaml`. The launcher skips the project `.env` file. The demo uses its own application key and a temporary PostgreSQL database in memory. It mounts no host files or installation volumes. It stops if the demo database already exists.

Geared and PostgreSQL use an internal network. Caddy exposes the demo at `http://127.0.0.1:4400` only. The demo disables scheduled GitHub sync and has no mail credentials.

If the launcher stops before cleanup, find the project name in its first startup message. Replace the example name with that exact name.

```sh
docker compose --env-file /dev/null -p geared-demo-EXAMPLE -f ops/demo/compose.demo.yaml down
```
