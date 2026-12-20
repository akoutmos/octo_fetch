# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `mix octo_fetch.checksums` task, which downloads the artifacts of a new version and prints the `:download_versions`
  entry to pin them. With `--checksums-file` every checksum is verified against the checksums file the project
  publishes with the release (both `sha256sum` style and name-first formats are supported).

### Changed

- Downloads are streamed to disk, in a private staging directory inside the output directory, instead of being held
  in memory along with their extracted contents. Memory use no longer grows with the size of the artifact.
- The documentation now spells out that only file contents are taken from archives: files get default permissions
  (nothing is made executable), symbolic links and other special entries are skipped, and every regular file is
  written. Downloaders set permissions and delete unneeded files in `post_write_hook/1`. This matches how 0.6.0
  already behaved.
- CI also runs the tests on Windows and on Erlang/OTP 26.

### Security

- Archives that contain the same name more than once are rejected, as a link and a regular file with the same name
  could otherwise both be extracted.

## [0.6.0] - 2026-12-20

### Security

- Archive entries with absolute paths or `..` segments are now rejected before anything is written. Previously a
  `.tar.gz` entry such as `../file` would be written outside of the output directory.
- Only `https://` download URLs are accepted (relevant if `base_url/2` is overridden).
- `:download_versions` checksums are validated when the downloader module is compiled, so a placeholder or
  truncated checksum is caught immediately.
- `:github_repo`, `:download_versions` and `:latest_version` can no longer be overridden via the runtime `opts` of
  `download/2`, which previously allowed pinned checksums to be swapped out at runtime.
- Proxy credentials are no longer written to the logs, and proxy settings are applied to a dedicated `:httpc`
  profile instead of the global default profile shared with the rest of the application.
- `OctoFetch.Test` helpers now use unique, exclusively created temporary directories.
- Removed the unused `:ssl_verify_fun` dependency and dropped support for `castore` 0.1.x.
- CI hardening: least-privilege `GITHUB_TOKEN` permissions, actions pinned to commit SHAs, Dependabot updates,
  and a `SECURITY.md` with vulnerability reporting instructions.

### Fixed

- Downloads no longer fail with `{:header_too_long, {:max, 10240}}` on Erlang/OTP versions whose `:httpc` limits
  response headers to 10 KB by default (OTP 27.3.4.17+, 28.5.0.6+, 29.0.6+ and Linux distribution builds with the
  backported fix), as GitHub's release redirects can exceed that. The higher `:max_header_size` limit is only
  requested after `:httpc` reports the limit, so OTP versions without it don't log
  `Invalid option {max_header_size,65536} ignored`.
- A non-string `:override_version` now returns an `{:error, String.t()}` instead of raising while building the error
  message.

### Added

- `mix octo_fetch.download` task for downloading an artifact for a given version and platform ahead of time, for
  example while building a Docker image, so that applications don't need to download it at boot.
- `:connect_timeout` and `:download_timeout` options (previously requests could hang indefinitely).
- Support for `.tgz` archives.
- `NO_PROXY`/`no_proxy` is honoured, and credentials in `HTTPS_PROXY`/`HTTP_PROXY` URLs are now sent to the proxy
  (previously they were ignored, so authenticating proxies rejected every download).

### Changed

- Requires Elixir 1.19 or later.
- Files are written to a temporary file and renamed into place, so an interrupted download never leaves a truncated
  binary behind under its final name. Replaced files keep their permissions, as before.
- SHA256 checksums are compared case-insensitively.
- `OctoFetch.download/3` returns `{:error, String.t()}` for corrupt archives, an output path that is not a directory,
  and invalid `pre_download_hook/2` or `download_name/3` return values (some of these previously raised).

## [0.5.0] - 2026-03-24

### Added

- The `download/2` callback of `OctoFetch.Downloader` can now return `{:skip, any()}` tuple so that downstream
  consumers can receive additional metadata (like perhaps a path to an already downloaded binary).

## [0.4.0] - 2023-11-14

### Fixed

- Fixed issue when extracting Zip files with directories [#2](https://github.com/akoutmos/octo_fetch/pull/2)

## [0.3.0] - 2023-03-30

### Changed

- Relaxed the `:castore` version requirement

## [0.2.0] - 2022-10-08

### Added

- Support for FreeBSD
- `post_write_hook` callback that is invoked whenever a file is written
- `pre_download_hook` callback that is invoked prior to starting a download

### Changed

- Switched from `:macos` to `:darwin`

## [0.1.0] - 2022-10-08

### Added

- Initial release
