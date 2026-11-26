# Geared client

Sends Claude Code and Codex hook events to a Geared server. The hook writes each event to a local queue, and a background process sends the queue with retries. See the "The Geared client" section in the main README.

```sh
cargo install --path .
geared hook --agent claude_code --server http://localhost:4000 --token gt_... < event.json
geared sync
geared status
```

`--token` is an ingest token from the admin page of Geared. The client stores it with each queued event and sends it as `Authorization: Bearer <token>`. The token decides the team. `--team` sets the team only on a server without tokens.

Set `GEARED_HOME` to use a folder other than `~/.geared`.

## License

The client is licensed under the Apache License, Version 2.0. See `LICENSE`.
