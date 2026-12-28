# Geared Community distribution review

Keep [A1](self-hosting-todos.md) open. Verify the notices in both signed images before closing the review. Review the license choice and the distribution of third-party components separately.

## Scope

The review on 27 December 2026 covered the server files at `f4083915`, site files at `d9c422c` and CLI v0.6.1 at `c33687c2d461`. The local Linux ARM64 image ID was `sha256:83fe6cdab09f1637658d8de19a8722290a9ad939223a4bfb848561ac61a8002f`. This image had no bundled CLI. The review checked the four CLI downloads separately. It did not inspect a final signed image or the AMD64 server image.

The [inventory procedure](supply-chain.md#inspect-the-software-bill-of-materials) describes the subsequent build changes. Repeat this review on both signed images. The inventory alone cannot establish compliance with all distribution terms.

## Checks after the review

The [CLI 0.6.2 release](https://github.com/geared-team/geared-cli/releases/tag/v0.6.2) includes four inventories and notice files. Cosign verified the signature on the checksum list. All 18 checksums matched the downloaded files.

The local ARM64 Community image uses the published CLI. An isolated installation verified the client notices and the administrator download of the server inventory. The server inventory covers 37 Hex packages, 15 runtime applications and the Erlang runtime. The build includes the five license sections from package README files and the Dayoff, IDNA, Telemetry and Telemetry Poller notices.

The Debian package lists matched 119 installed packages on each architecture. The local AMD64 build used emulation. Both image inventories passed CycloneDX schema validation. Verify both published images and corresponding source access before closing the review.

The ARM64 preview includes the server license, server notices and CLI license. These files match the repository and the CLI 0.6.2 release. The image contains no compiled GearedCloud modules.

The following findings describe the earlier builds.

## Project licenses

- [LICENSE](../LICENSE) matches the [FSL 1.1 template](https://fsl.software/FSL-1.1-ALv2.template.md) except for the copyright line. Each version receives an additional Apache 2.0 license on its second anniversary. Record the first availability date for each version. Describe Community as Fair Source.
- [Cloud terms](../cloud/LICENSE) reserve the rights to the Cloud directory. Confirm that each Community image excludes Cloud code. Review which source files will be visible before changing repository access.
- The [CLI](https://github.com/geared-team/geared-cli/blob/v0.6.1/LICENSE) uses Apache 2.0. The website repository has no root distribution license. Decide whether to grant reuse rights before making that repository public.
- The [contributor agreement](../CLA.md) covers all three projects. Only the server had the agreement, contribution guide and pull request template on the remote main branch. The other two projects had local drafts.

## Server image

The image contained 53 applications. These included Geared, 15 runtime applications and 37 Hex packages. All 37 versions matched local Hex metadata. The packages declare 20 Apache 2.0, 15 MIT, one ISC and one BSD 2-Clause license.

The image included the root LICENSE and NOTICE. None of the 37 packages had a root license file in the release. Include the applicable license texts, copyright notices and attributions for Elixir, Erlang and the packages below. Check the [Apache redistribution conditions](https://www.apache.org/licenses/LICENSE-2.0#redistribution) and the [MIT conditions](https://opensource.org/license/mit).

Four package notices were absent. Dayoff includes holiday data under [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/). Its data license refers to a missing ISC notice. IDNA credits Ericsson separately for one module. Preserve the notices for Telemetry and Telemetry Poller too.

All 119 Debian packages had readable copyright files. They represent 81 source package and version pairs. Verify access to corresponding sources for the exact shipped binaries, including Bash, Coreutils and glibc. Review [GPLv3 section 6](https://spdx.org/licenses/GPL-3.0-only.html) and [LGPL 2.1](https://spdx.org/licenses/LGPL-2.1-only.html) against the actual distribution method.

## Browser and fonts

The production JavaScript retained the Topbar credit. I found no Chris McCord credit or full MIT permission text in that bundle. The CSS identified Tailwind 4.3.3 and MIT. Include notices for Phoenix, Phoenix HTML, LiveView, Heroicons, Topbar and Tailwind. The static file allowlist excludes the two top-level vendor license text files.

The two projects ship 14 font files in total. Keep the [OFL notices](https://openfontlicense.org/open-font-license-official-text/) with the fonts.

- Manrope 4.505 has five mapped letters. The upstream font contains the 2019 copyright. The [upstream notice](https://github.com/google/fonts/blob/main/ofl/manrope/OFL.txt) uses 2018. Keep both intact. The exact subset command remains unknown.
- Inter matches the [4.1 release](https://github.com/rsms/inter/blob/v4.1/LICENSE.txt). Azeret Mono, Familjen Grotesk and Bitter match Fontsource 5.3.0 files.
- The website Bitter notice omits the reserved name in the [upstream notice](https://github.com/google/fonts/blob/main/ofl/bitter/OFL.txt). Restore that notice. The website uses Bitter, not the reserved name Bitter Pro.

## CLI

The [pinned manifest](../.github/client.json) and all four executables passed checksum verification. Each [release archive](https://github.com/geared-team/geared-cli/releases/tag/v0.6.1) contained the matching executable, README and Apache license. The archives had no separate dependency notices. A text search of the executable files did not find the tested license texts.

The four targets each have 55 normal dependency candidates after excluding procedural macros. The build graph alone cannot prove which code reached a binary. Review aws-lc-sys, webpki-roots, subtle and the remaining permissive dependencies. Include the [CDLA agreement](https://cdla.dev/permissive-2-0/) with covered certificate data. Check the [BSD 3-Clause conditions](https://opensource.org/license/bsd-3-clause) for binary distribution.

The [server downloader](../.github/scripts/download-client.sh) gets raw executables without license files. Check direct downloads, Homebrew and the server installer separately.

## Release checks

1. Collect notices from the exact source versions. Resolve the five missing package texts below.
2. Include the notices with each distribution. Make browser and CLI notices accessible to recipients.
3. Include the applicable terms and notices in the signed release checksums. Check both image architectures and the four CLI targets.
4. Verify corresponding source access and review the final artifacts with counsel.

## Hex inventory

The last two columns describe the source package. They do not describe the final image.

| Package | Version | Declared license | License file | NOTICE file |
| --- | --- | --- | --- | --- |
| bandit | 1.15.0 | MIT | LICENSE | Absent |
| dayoff | 0.2.2 | Apache-2.0 | LICENSE | NOTICE |
| db_connection | 2.10.3 | Apache-2.0 | Absent | Absent |
| decimal | 3.2.0 | Apache-2.0 | LICENSE.txt | Absent |
| dns_cluster | 0.2.0 | MIT | LICENSE.md | Absent |
| ecto | 3.14.3 | Apache-2.0 | Absent | Absent |
| ecto_sql | 3.14.0 | Apache-2.0 | Absent | Absent |
| finch | 0.25.0 | MIT | LICENSE.md | Absent |
| gen_smtp | 1.3.0 | BSD-2-Clause | LICENSE | Absent |
| hpax | 1.1.0 | Apache-2.0 | LICENSE.txt | Absent |
| idna | 8.0.0 | MIT | LICENSE | NOTICE |
| jason | 1.4.5 | Apache-2.0 | LICENSE | Absent |
| jose | 1.11.13 | MIT | LICENSE.md | Absent |
| mime | 2.0.7 | Apache-2.0 | LICENSE | Absent |
| mint | 1.11.0 | Apache-2.0 | LICENSE.txt | Absent |
| nimble_options | 1.2.0 | Apache-2.0 | LICENSE.md | Absent |
| nimble_pool | 1.2.0 | Apache-2.0 | Absent | Absent |
| oidcc | 3.9.2 | Apache-2.0 | LICENSE, LICENSES | Absent |
| phoenix | 1.8.17 | MIT | LICENSE.md | Absent |
| phoenix_ecto | 4.7.0 | MIT | LICENSE | Absent |
| phoenix_html | 4.4.0 | MIT | LICENSE | Absent |
| phoenix_live_view | 1.2.15 | MIT | LICENSE.md | Absent |
| phoenix_pubsub | 2.4.1 | MIT | LICENSE.md | Absent |
| phoenix_template | 1.1.0 | MIT | LICENSE.md | Absent |
| plug | 1.20.4 | Apache-2.0 | LICENSE | Absent |
| plug_crypto | 2.2.1 | Apache-2.0 | LICENSE | Absent |
| postgrex | 0.23.0 | Apache-2.0 | Absent | Absent |
| ranch | 2.4.0 | ISC | LICENSE | Absent |
| req | 0.7.5 | Apache-2.0 | LICENSE.md | Absent |
| swoosh | 1.30.0 | MIT | LICENSE.txt | Absent |
| telemetry | 1.4.3 | Apache-2.0 | LICENSE | NOTICE |
| telemetry_metrics | 1.2.0 | Apache-2.0 | LICENSE | Absent |
| telemetry_poller | 1.3.0 | Apache-2.0 | LICENSE | NOTICE |
| telemetry_registry | 0.3.2 | Apache-2.0 | LICENSE | Absent |
| thousand_island | 1.6.0 | MIT | LICENSE | Absent |
| websock | 0.5.3 | MIT | LICENSE | Absent |
| websock_adapter | 0.7.2 | MIT | LICENSE | Absent |
