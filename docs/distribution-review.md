# Internal review of third-party material

**27 December 2026.** I reviewed the tracked files and local build inputs in the main checkout before the history rewrite. Keep item A1 in [the self-hosting checklist](self-hosting-todos.md) open. The Manrope dates differ, and the packaging scripts leave gaps in the evidence for the CLI and runtime dependencies.

This review covers the current source tree and packaging instructions. I did not inspect published images, remote CLI files or earlier revisions. The findings describe files and metadata. They do not establish license compliance or permission to publish.

## Source files

[NOTICE](../NOTICE) identifies the Community server, the separate [Cloud terms](../cloud/LICENSE), the CLI and the following third-party assets.

| Material | Evidence | Finding |
| --- | --- | --- |
| Heroicons | [MIT text](../priv/static/heroicons-LICENSE.txt) and [mix.lock](../mix.lock) | The text matches the license in the local Heroicons checkout at `0435d4c` byte for byte. Mix pins v2.2.0. |
| Phoenix plugin for Heroicons | [Plugin](../assets/vendor/heroicons.js) and NOTICE | NOTICE attributes the plugin to Phoenix 1.8.17 and includes the MIT text with Chris McCord's 2014 copyright. |
| Topbar | [Source](../assets/vendor/topbar.js) and [MIT text](../priv/static/topbar-LICENSE.txt) | The header identifies version 3.0.0. The author and 2024 date match the separate text. |
| Site icons | [Static directory](../priv/static) | The tree contains an SVG, an ICO and three PNG files. I found no separate attribution for these files. Confirm their origin before classifying them as third-party material. |

The tracked file inventory contains no native CLI executable. The four binary files under `test/support/fixtures` with the `.pb` extension contain telemetry test data. The Docker build excludes the test directory.

## Font files

I compared the seven WOFF2 files in [the font directory](../priv/static/fonts) with the references in [app.css](../assets/css/app.css). Each file has a CSS reference. Each family has a separate SIL Open Font License 1.1 text. I read the embedded family, version and copyright records with FontTools.

| Family | Files | Embedded version | Embedded year | Year in the accompanying file |
| --- | ---: | --- | ---: | ---: |
| Azeret Mono | 2 | 1.002 | 2021 | 2021 |
| Familjen Grotesk | 2 | 2.002 | 2021 | 2021 |
| Inter | 2 | 4.001, revision `9221beed3` | 2016 | 2016 |
| Manrope | 1 | 4.505 | 2019 | 2018 |

**Manrope needs a source check.** The six-glyph `manrope-logo.woff2` names the same project as [manrope-OFL.txt](../priv/static/fonts/manrope-OFL.txt). The years differ. The font has no embedded license description or license URL. Locate the exact input font and its notice. Record the source revision and the steps that produced the logo subset before changing either date.

The Azeret Mono and Familjen Grotesk notices repeat the copyright line with an italic TTF filename. Compare those headers with the original packages. The CSS comment calls Inter 4.1. Record the upstream release that corresponds to the embedded version before treating those labels as different releases.

## What the builds distribute

**Browser assets.** [app.js](../assets/js/app.js) imports Phoenix 1.8.17, Phoenix HTML 4.4.0 and Phoenix LiveView 1.2.15. The local dependency licenses credit Chris McCord in 2014, 2014 and 2018, respectively. NOTICE identifies only the Phoenix plugin. It does not identify the three browser libraries or the Tailwind CSS output. Inspect the production bundles for retained notices, including the LiveView 2018 credit.

The [static path list](../lib/geared_web.ex) includes `fonts`. It omits the two top-level Heroicons and Topbar license filenames. The [endpoint](../lib/geared_web/endpoint.ex) uses that list, so the static plug does not serve those two paths directly. Their presence in the source tree is a separate check.

**CLI downloads.** [The pin](../.github/client.json) selects `0.6.1+c33687c2d461`. The [download script](../.github/scripts/download-client.sh) verifies the manifest and four binaries for macOS and Linux on ARM64 and x86-64. It fetches no separate license, notice or dependency list. The [platform build](../.github/workflows/platform.yml) runs this script before Docker copies `priv`. A local build can omit the client.

NOTICE names Apache 2.0 and refers to the CLI repository. The [download controller](../lib/geared_web/controllers/client_controller.ex) serves the manifest and four executable names without a license download. The checkout had no `priv/client` directory. Embedded notices and linked libraries remain unverified. Inspect all four pinned artifacts and compare them with the matching CLI source, license and dependency notices.

**Server and image.** [Mix](../mix.exs) copies LICENSE and NOTICE into both releases and adds `cloud/LICENSE` to Cloud. [The edition check](../scripts/test-editions.sh) compares those files. It does not compare the font or vendor notices. The [Dockerfile](../Dockerfile) copies the release into a Debian image with runtime packages, including PostgreSQL client 17. The root notices do not inventory the runtime, Mix dependencies or Debian packages.

**Release downloads.** [The asset script](../scripts/ci-assets) stages Compose files, supporting files, release notes and the client manifest. It does not stage LICENSE or NOTICE. [The release workflow](../.github/workflows/image.yml) adds CycloneDX inventories for the lockfile and both image architectures. [The validation script](../scripts/check-release-assets) checks hashes, format and nonempty component lists. It does not check license fields or notice coverage.

## Evidence needed to finish A1

1. Record the font and icon sources. Resolve the Manrope date difference against the exact input files.
2. Inspect both final images and the minified browser assets. Compare the shipped components with their license texts and credits.
3. Check the four CLI binaries separately. Record where recipients can find the corresponding notices for each download.
4. Save the results by artifact digest. Add release checks for the notice files that maintainers select for each distribution.
