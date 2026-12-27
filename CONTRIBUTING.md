# Contribute to Geared

Read [SECURITY.md](SECURITY.md) before reporting a security issue. Use synthetic sessions, pull requests, email addresses and credentials in examples and tests.

## Run the application

1. Install Elixir, Erlang and PostgreSQL. See [CI](.github/workflows/ci.yml) for the tested versions.
2. Run `mix setup`.
3. Run `mix phx.server`.
4. Open http://localhost:4000.

Local development permits anonymous access before the first account exists. Use a private development machine. See the [README](README.md) for the production setup with Docker Compose.

## Submit a change

1. Describe the user problem and the expected result.
2. Add a regression test for a changed rule or failure case.
3. Run `mix precommit`.
4. Open a pull request against `main`. Include migration and rollback instructions for database changes.

The server builds without client binaries. Pull request checks do not need production credentials. See [release procedures](docs/releases.md) for the distribution checks.
