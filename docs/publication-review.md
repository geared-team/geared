# Publication review

Keep the existing Git history private until the owner approves the material below. A source release without Git history excludes the earlier files and commit records.

## Scope

The local review on 2026-12-27 covered the tracked working files and all 843 reachable commits. At revision `a2278de`, 792 commits belonged to the history of `main`. The checkout had 142 local branches, seven remote references and no tags. Fourteen local branches contained 51 additional commits in total.

The review used pattern searches across reachable files and commit messages, plus targeted checks of samples, documents and workflow definitions. It excluded untracked files, unreachable objects and remote changes absent from the checkout. Repeat the checks on the final release files and references.

## Current source

- Gitleaks scanned the tracked source and Git history, including merge diffs. It flagged only the development and test keys. Production uses a separate key.
- The [analytics study](spikes/analytics-study.md) now reports only local tests with generated data. The two prototype author filters use `GEARED_GIT_AUTHOR`. Keep prototype output private because the scripts read local sessions and repositories.
- The GitHub samples use synthetic identifiers. The [Claude tool study](spikes/mcp-context-cost.md) describes the scratch project and test tools. The capture now uses example identifiers and shifted timestamps.
- The Codex shell example runs `git status --short` in `/workspace/example`. The OpenTelemetry library confirmed that all four binary samples match their source and decoded JSON files.
- The tracked images contain icons and no dashboard screenshots. The raster icons retain file timestamps. The project includes notices for topbar, Heroicons and all four font families.

## Decisions before a source release

1. Approve the remaining recorded telemetry in `test/support/fixtures/claude*` and `test/support/fixtures/codex*`, or replace it with generated samples. Exact times, usage, platform versions and tool sequences can identify a session in other logs. Some ingestion tests check exact times and costs.
2. Confirm the deployment names in `fly.toml`, the image owner in `compose.yaml` and the reporting address in `SECURITY.md`. Confirm that the product and commercial plans in `docs/plan.md`, `docs/vision.md` and `docs/editions.md` can become public.
3. Add the server license before publication. Keep `NOTICE` and the license files in `priv/static` with the source.

The Heroicons notice matches the [v2.2.0 license](https://github.com/tailwindlabs/heroicons/blob/0435d4ca364a608cc75e2f8683d374e55abbae26/LICENSE). The Tailwind plugin in `assets/vendor/heroicons.js` matches the [Phoenix 1.8.17 template](https://github.com/phoenixframework/phoenix/blob/v1.8.17/installer/templates/phx_assets/heroicons.js.eex) for a project outside an umbrella. `NOTICE` includes the [Phoenix MIT license](https://github.com/phoenixframework/phoenix/blob/v1.8.17/LICENSE.md).

## Additional checks before publishing the existing repository

- Approve the author and committer identity, contact details, time zones and personal references in commit messages. The local history has one distinct name and email pair.
- Earlier commits on `main` retain production observations in the analytics study, original telemetry identifiers, personal prototype filters and deployment addresses. Older GitHub samples include contributor profiles and commit metadata. Review the embedded prompts, commands and output in `client/tests/fixtures/*_hooks.jsonl` and `test/support/fixtures/transcripts/**/*.jsonl`.
- The histories of `clickhouse`, `clickhouse-foundation`, `clickhouse-overview` and `parallel-overview` include `docs/design/clickhouse.md`. This document contains personal references and operational measurements. Versions of `docs/design/ux-fixes.md` outside `main` also contain personal references.

## GitHub review

On 2026-12-27, the GitHub API reported that `geared-team/geared` was private. Hosted `main` ended at `9624f5e6`, two commits behind the local review.

- All 6 branch tips and all 134 workflow runs referenced commits in the 790 commits on hosted `main`. GitHub listed no tags, releases, forks, issues or pull requests.
- GitHub reported no protected branches. The rulesets request returned HTTP 403. The single environment had no protection rules or branch restrictions. GitHub listed 1 deployment.
- GitHub listed 4 active workflows. Pushes started 131 CI runs and 2 deployment runs. A manual trigger started 1 image run. The platform workflow runs when another workflow calls it.
- One run retained 5 client artifacts (8,541,125 bytes). GitHub listed their expiry date as 2027-03-01. Actions also held 1 cache.

[Changing visibility to public](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/managing-repository-settings/setting-repository-visibility) exposes Actions history and logs. The review covered metadata only. Log output, artifact contents and cache contents remain unverified. Review these records and deployment details before any visibility change. Artifact expiry alone leaves the Git history and workflow records.

## Recommended publication path

Keep the existing repository private. After the source decisions above, export only the approved files to a new repository without Git history. Scan the exact export before publication. Check the initial commit identity and the repository permissions.

Keep Actions disabled during import. A push to `main` triggers a Fly.io deployment. A `v*` tag triggers image and release publication. Review these triggers, destinations and environment protections before enabling workflows or adding credentials.
