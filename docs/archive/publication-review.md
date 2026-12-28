# Archived publication review

This record describes the December 2026 review and its limits. It does not authorize publication. See [release controls](../releases.md) and [distribution checks](../supply-chain.md#review-the-distribution).

Keep the repository private until the owner approves publication. The source includes the Cloud directory under its [separate license](../../cloud/LICENSE).

## Review on 28 December 2026

The remote repository has one branch, `main`. The 17 Claude Code and Codex test files now use synthetic telemetry. The review found none of the old sample email addresses or request identifiers in the rewritten history.

The authenticated GitHub API still returned older objects by identifier. Those objects include recorded telemetry and third-party email addresses from public GitHub responses. Review this residual exposure before changing repository visibility. Keep old clones and backups private.

The review of 148 earlier workflow logs found no matches for the selected telemetry markers. The scans cannot exclude every disclosure.

## History cleanup

The 27 December 2026 rewrite preserved the parent relationships of all 855 local commits. The seven remote branches kept their commit counts. The main tree stayed identical across the rewrite. GitHub now uses the author’s no-reply email in these commits. The original signatures no longer apply.

The rewrite removed historical hook captures, transcripts and obsolete GitHub samples. It replaced earlier personal filters, production observations and selected recorded samples with the reviewed versions. The scan of the rewritten history reported only the development and test keys.

## Local evidence before the rewrite

On 2026-12-27, the local checkout before the rewrite contained 726 tracked files. The checkout had 142 local branches, 8 remote references and no tags. Of 855 reachable commits, 803 belonged to `main`. Fourteen local branches contained 52 additional commits in total. The checkout was not shallow.

The history contained 861 distinct file paths, including 135 absent from the reviewed tree. Those paths included four hook captures and three transcript files. A scan of the current files alone cannot cover those records or earlier versions of files that remain.

Gitleaks 8.30.1 ran with full redaction. Each scan reported two generic API key matches in the development and test configurations. Production uses a separate key. No scan reported another match.

| Scan | Scope |
| --- | --- |
| Git history | All local references with `--all --full-history --diff-merges=separate`. Gitleaks reported 853 commits scanned. Git counted 855 reachable commits. |
| Committed source | All 726 files from the reviewed Git tree. |
| Working source | A copy of that tree with tracked local edits at scan time. Other sessions continued editing after the scan. |
| Community candidate | The 619 files from the exclusion trial below. |

The scans excluded unreachable objects, untracked files and remote changes absent from the checkout. The history scan count differs from the Git count by two. Do not treat the scan as proof of complete coverage. Secret detection cannot establish consent to publish telemetry or personal information.

## Source at the time of review

The following observations come from the earlier source review.

- The [analytics study](../research/analytics-study.md) now reports only local tests with generated data. The former prototype author filters used `GEARED_GIT_AUTHOR`. Keep earlier output private because the scripts used local sessions and repositories.
- The GitHub samples use synthetic identifiers. The [Claude tool study](../research/mcp-context-cost.md) describes the scratch project and test tools. The capture now uses example identifiers and shifted timestamps.
- The Codex shell example runs `git status --short` in `/workspace/example`. The OpenTelemetry library confirmed that all four binary samples match their source and decoded JSON files.
- The tracked images contain icons and no dashboard screenshots. The raster icons retain file timestamps. The project includes notices for topbar, Heroicons and all four font families.

## Decisions before a source release

1. Decide whether to accept the residual exposure of older objects and the author address in the rewritten history.
2. Confirm the deployment names in `cloud/deploy/fly.toml`, the image owner in `compose.yaml` and the reporting address in `SECURITY.md`. Confirm that the product and commercial plans in `docs/archive/plan.md`, `docs/archive/vision.md` and `docs/editions.md` can become public.
3. Review the Cloud files under `cloud/` before publication. A Community build does not remove those files from a source archive.
4. Keep `LICENSE`, `NOTICE` and the six license files under `priv/static`. Keep `cloud/LICENSE` with any approved Cloud source.
5. Review internal agent instructions, any retained prototype output and this review document before distributing them.

The Heroicons notice matches the [v2.2.0 license](https://github.com/tailwindlabs/heroicons/blob/0435d4ca364a608cc75e2f8683d374e55abbae26/LICENSE). The Tailwind plugin in `assets/vendor/heroicons.js` matches the [Phoenix 1.8.17 template](https://github.com/phoenixframework/phoenix/blob/v1.8.17/installer/templates/phx_assets/heroicons.js.eex) for a project outside an umbrella. `NOTICE` includes the [Phoenix MIT license](https://github.com/phoenixframework/phoenix/blob/v1.8.17/LICENSE.md).

## Additional checks before publishing the existing repository

- Approve the author and committer identity, contact details, time zones and personal references in commit messages. The local history has one distinct name and email pair.
- Check the historical workflow files and deployment addresses before publishing any branch. Review remaining measurements in design documents.

## Earlier GitHub review

The local follow-up did not query GitHub. The following figures describe the earlier hosted snapshot.

On 2026-12-27, the GitHub API reported that `geared-team/geared` was private. Hosted `main` ended at `9624f5e6`, two commits behind the local review.

- All 6 branch tips and all 134 workflow runs referenced commits in the 790 commits on hosted `main`. GitHub listed no tags, releases, forks, issues or pull requests.
- GitHub reported no protected branches. The rulesets request returned HTTP 403. The single environment had no protection rules or branch restrictions. GitHub listed 1 deployment.
- GitHub listed 4 active workflows. Pushes started 131 CI runs and 2 deployment runs. A manual trigger started 1 image run. The platform workflow runs when another workflow calls it.
- One run retained 5 client artifacts (8,541,125 bytes). GitHub listed their expiry date as 2027-03-01. Actions also held 1 cache.

[Changing visibility to public](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/managing-repository-settings/setting-repository-visibility) exposes Actions history and logs. The review covered metadata only. Log output, artifact contents and cache contents remain unverified. Review these records and deployment details before any visibility change. Artifact expiry alone leaves the Git history and workflow records.

## Recommended publication path

1. Freeze the approved revision after all edits. Record its full object ID privately. Review the complete path list.
2. Export the Git tree into a new empty directory outside the private repository. Use the tree ID to omit the private commit ID from the tar header.
3. Review the candidate against an explicit list of approved paths. Exclude additional private files, including this review, before publication.
4. Replace or approve the recorded samples. Check binary samples and their JSON counterparts together. Check links to excluded files.
5. Adjust the public build and checks for Community. Run `MIX_ENV=test mix test.community` and build the Community release from the exact candidate.
6. Scan the final directory with `gitleaks dir --redact=100`. Investigate every match privately. Compare the final file list and checksums with the approved copy.
7. Keep the reviewed commit history. Use the export for inspection only. Review access and workflow permissions before publication.

The local trial used the following selection. It removed 107 files and produced 619 files without a commit ID in the tar header. This selection is a starting point. The trial did not build or publish the candidate.

```sh
set -eu
tree=$(git rev-parse --verify "${APPROVED_REVISION:?}^{tree}")
export_dir=$(mktemp -d)
git archive --format=tar --output="$export_dir/source.tar" "$tree" -- . \
  ':(exclude)cloud' ':(exclude).agents' ':(exclude).claude' \
  ':(exclude)prototype' ':(exclude)AGENTS.md'
mkdir "$export_dir/source"
tar -xf "$export_dir/source.tar" -C "$export_dir/source"
```

Do not publish the intermediate tar file. Do not copy the working directory, Git references, GitHub logs, artifacts, caches or deployment settings.

The CI matrix, default `mix test` alias and `scripts/test/editions.sh` expect both editions. The Dockerfile has a separate Cloud stage. Check the Community build without the excluded paths. Review Cloud references in the README, notices and edition guide.

A push to `main` starts the deployment workflow. A `v*` tag starts image and release publication. The manual preview workflow can publish a container package. Review triggers, destinations, credentials and environment protections before enabling Actions.
