# Geared client

Sends Claude Code and Codex hook events to a Geared server. The hook writes each event to a local queue, and a background process sends the queue with retries. See the "The Geared client" section in the main README.

```sh
cargo install --path .
geared hook --agent claude_code --server http://localhost:4000 --team platform < event.json
geared sync
geared status
```

Set `GEARED_HOME` to use a folder other than `~/.geared`.
