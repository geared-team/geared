# Contribute to Geared

Read [SECURITY.md](SECURITY.md) before reporting a security issue. Use synthetic sessions, pull requests, email addresses and credentials in examples and tests.

## Contributor License Agreement

Read the [Geared Contributor License Agreement](docs/legal/CLA.md) before you submit a contribution. By submitting a contribution, you agree to its terms. You keep your rights and allow Geared to use and sublicense your work, including in commercial products.

Check the agreement box in the pull request. Each additional contributor must confirm the same version in a separate comment from their own account. If you submit work for an organization, name it and confirm your authority to represent it.

### Before merging an external contribution

1. Check that each contributor confirmed the agreement in the pull request or a comment.
2. Verify that the linked version matches the agreement in the base branch at submission.
3. Review any third-party licenses and notices.
4. Wait for missing confirmations before you merge.

When you change the agreement, give it a new version and update the pull request template. Keep previous versions in Git.

## Run the application

1. Install [Elixir, Erlang and PostgreSQL](docs/development.md#run-geared-with-elixir). See [CI](.github/workflows/ci.yml) for the tested versions.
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
