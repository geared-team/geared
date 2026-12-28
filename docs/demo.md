# Try Geared with synthetic data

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

## Isolation

Each run uses a random Compose project and only `ops/demo/compose.demo.yaml`. The launcher skips the project `.env` file. The demo uses its own application key and a temporary PostgreSQL database in memory. It mounts no host files or installation volumes. It stops if the demo database already exists.

Geared and PostgreSQL use an internal network. Caddy exposes the demo at `http://127.0.0.1:4400` only. The demo disables scheduled GitHub sync and has no mail credentials.

If the launcher stops before cleanup, find the project name in its first startup message. Replace the example name with that exact name.

```sh
docker compose --env-file /dev/null -p geared-demo-EXAMPLE -f ops/demo/compose.demo.yaml down
```
