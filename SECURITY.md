# Security Policy

## Supported versions

Security fixes are made for the latest released minor version of OctoFetch. Please upgrade to
the latest release before reporting an issue.

## Reporting a vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report it privately through GitHub's
[private vulnerability reporting](https://github.com/akoutmos/octo_fetch/security/advisories/new)
("Report a vulnerability" on the repository's Security tab). Please include:

- The OctoFetch, Elixir, and Erlang/OTP versions you are using
- A description of the issue and its impact
- Steps or a minimal downloader module that reproduces it

You should receive an acknowledgement within a few days. Once a fix is released, an advisory
will be published crediting the reporter (unless you would prefer to remain anonymous).

## Security model

OctoFetch is designed so that a downloader module only ever writes artifacts whose SHA256
checksums were pinned by the downloader author:

- Artifacts are downloaded over HTTPS only, with certificate and hostname verification enabled.
- The SHA256 checksum is verified before anything is extracted or written to disk.
- Archive entries with absolute paths or `..` segments, or names that appear more than once, cause
  the whole artifact to be rejected.
- Only regular files are extracted and no permissions are taken from archives: symbolic links are
  never created and nothing is made executable unless the downloader's `post_write_hook/1` does so.
- The GitHub repository and pinned checksums can only be set at compile time via `use OctoFetch`.

The checksums are only as trustworthy as the process used to collect them. When adding a new
version to `:download_versions`, use `mix octo_fetch.checksums` with `--checksums-file` to verify
them against the checksums published by the upstream project, or cross-check them by hand.
