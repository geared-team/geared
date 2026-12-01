# Geared client

Sends Claude Code and Codex hook events to a Geared server. The hook writes each event to a local queue, and a background process sends the queue with retries. See the "The Geared client" section in the main README.

## Install from a Geared server

Each Geared server serves its own client. Run this command on the laptop, with an ingest token from the Setup page:

```sh
curl -fsSL https://app.geared.team/install.sh | sh -s -- gt_...
```

The script puts the client in `~/.local/bin/geared`, checks its SHA-256 and runs `geared install`. Restart Claude Code after it. Run `geared update` to get the newest client from the same server.

## Commands

```sh
geared install --server https://app.geared.team --token gt_...
geared hook --agent claude_code < event.json
geared sync
geared status
geared update
geared version
```

- `geared install` saves the server and the token in `~/.geared/config.json` (mode 0600). It adds the Geared hooks to `~/.claude/settings.json`, and to `~/.codex/hooks.json` when `~/.codex` exists. For Claude Code it also sets the telemetry variables in the `env` block, so cost and tokens reach the server. It keeps every other hook and key. It replaces only the hooks that run `geared hook`, so a second run gives the same file. The first run saves the old file as `settings.json.before-geared` (or `hooks.json.before-geared`).
- `geared hook` reads the server and the token from the config. The `--server` and `--token` flags of older installs still work and win over the config. `--team` sets the team only on a server without tokens.
- `geared update` reads `<server>/client/latest.json`. When the version differs from its own, it downloads the file for this OS and CPU, checks the SHA-256 and renames the file over the binary. The binary does not change when a step fails.
- `geared version` prints the Cargo version and the git commit of the build, for example `0.1.0+1a2b3c4d5e6f`.

The token is an ingest token from the admin page of Geared. The client stores it with each queued event and sends it as `Authorization: Bearer <token>`. The token decides the team.

Set `GEARED_HOME` to use a folder other than `~/.geared`.

## Build

```sh
cargo install --path .
```

CI builds `aarch64-apple-darwin` and `x86_64-apple-darwin` on macOS, and `x86_64-unknown-linux-musl` and `aarch64-unknown-linux-musl` with `cross`. The deploy job puts the binaries and `latest.json` in `priv/client` of the image.

## License

The client is licensed under the Apache License, Version 2.0. See `LICENSE`.
