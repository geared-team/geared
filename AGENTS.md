# Geared

Geared measures AI coding sessions, developer time, agent time, token spend and GitHub pull requests. Start with README.md and the guides in docs/.

## Editions

- Keep shared Phoenix and Ecto code in lib/. Community uses the Functional Source License in LICENSE.
- Keep Cloud features, migrations and deployment settings in cloud/. See cloud/LICENSE for the separate terms.
- Use GEARED_EDITION=cloud to select the Cloud build. Community is the default.
- Keep the Community build independent of Cloud services and credentials. Run scripts/test/editions.sh to check the packaged modules and migrations.
- Keep the source and release installation paths in sync. Run scripts/ci-assets in the repository root after changing Compose files.

## Product and code

- Count each merged, agent-assisted pull request once. Show opened pull requests separately.
- Use plain words in the UI. Show units, data coverage and estimates. See .agents/skills/geared-ui for dashboard conventions.
- Use .agents/skills/persona-review to check workflows from a customer perspective.
- Keep business logic in Phoenix contexts. Use Ecto for database access and Req for HTTP.
- Start LiveView templates with the app layout. Use the shared form and icon components. Keep JavaScript hooks in assets/js or colocated hooks.
- Increase Geared.Rollups.version/0 when stored rollup rows change. Do not set rollup_state.backfill_before in a migration. See docs/rollups.md.
- Update the relevant guide with each behavior change. Write short sentences in Simplified Technical English.

## Verification

- Run mix test.community or mix test.cloud for one edition. Run mix test for both.
- Test business rules and boundaries with synthetic data and recorded public fixtures. Do not use mocks or private transcripts.
- Keep tests that contact real services under the external tag. Run them only with explicit approval.
- Run mix precommit before each commit. Fix warnings, formatting errors and test failures.

## Collaboration

- Read CONTRIBUTING.md and SECURITY.md. Work on one change per branch. Use a separate Git worktree for each concurrent session.
- Coordinate edits to shared files. Do not use git stash across worktrees. Use separate agents for independent research and review.
- Use a subject such as "fix: Count each merged pull request once". Explain the reason in the body. Omit AI attribution and session links.
- Fetch the latest main before pushing. Never force-push main.
- Get approval before publishing a release, pushing an image, changing secrets or production data, or sending external messages.
