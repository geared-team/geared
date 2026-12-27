# Changelog

## Unreleased

- The source checkout builds a local image without bundled client binaries.
- The release workflow builds Linux images for AMD64 and ARM64. Each Compose bundle selects the image by its SHA-256 digest.
- Setup requires a CLI that reads tokens from standard input. The target is Geared CLI 0.6.0+6d0e9ca0328d. Version 0.5.0 lacks this option.
- The server applies database migrations at startup. Back up the stopped database, password and server key together before an upgrade.
- Restore the previous backup and its matching release files for rollback. The server does not reverse migrations.
