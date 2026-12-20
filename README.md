<p align="center">
  <img align="center" width="100%" src="images/octo_fetch_banner.png" alt="OctoFetch hero banner">
</p>

<p align="center">
  <a href="https://hex.pm/packages/octo_fetch">
    <img alt="Hex.pm" src="https://img.shields.io/hexpm/v/octo_fetch?style=for-the-badge">
  </a>

  <a href="https://github.com/akoutmos/octo_fetch/actions">
    <img alt="GitHub Workflow Status (master)"
    src="https://img.shields.io/github/actions/workflow/status/akoutmos/octo_fetch/main.yml?label=Build&style=for-the-badge&branch=master">
  </a>

  <a href="https://coveralls.io/github/akoutmos/octo_fetch?branch=master">
    <img alt="Coveralls master branch" src="https://img.shields.io/coveralls/github/akoutmos/octo_fetch/master?style=for-the-badge">
  </a>

  <a href="https://github.com/sponsors/akoutmos">
    <img alt="Support OctoFetch" src="https://img.shields.io/badge/Support%20OctoFetch-%E2%9D%A4-lightblue?style=for-the-badge">
  </a>
</p>

<br>

# Contents

- [Installation](#installation)
- [Level Up Your Elixir Skills!](#level-up-your-elixir-skills)
- [Setting Up OctoFetch](#setting-up-octofetch)
- [Permissions and Unneeded Files](#permissions-and-unneeded-files)
- [Adding a New Version](#adding-a-new-version)
- [Downloading at Build Time](#downloading-at-build-time)
- [Security](#security)
- [Proxies](#proxies)
- [Attribution](#attribution)

## Installation

[Available in Hex](https://hex.pm/packages/octo_fetch), the package can be installed by adding
`octo_fetch` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:octo_fetch, "~> 0.6.0"}
  ]
end
```

Documentation can be found at [https://hexdocs.pm/octo_fetch](https://hexdocs.pm/octo_fetch).

## Level Up Your Elixir Skills!

Everything I have learned building production Elixir systems ends up in one of
two places: an open source library on [Hex](https://hex.pm/users/akoutmos), or a
book. The libraries are free and will stay that way. The books are what let me
keep writing them.

If this library has been useful to you, picking up one of my books is the best
way to support this library and the many others that I maintain. You'll also
gain knowledge that took me years to attain!

<p align="center">
  <a target="_blank" href="https://financialelixir.dev"><img src="images/elixir_for_finance.png" width="180" /></a>
  <a target="_blank" href="https://elixirpatterns.dev"><img src="images/elixir_patterns.png" width="180" /></a>
  <a target="_blank" href="https://programmingnerves.dev"><img src="images/programming_nerves.png" width="180" /></a>
  <a target="_blank" href="https://pragprog.com/titles/passweather/build-a-weather-station-with-elixir-and-nerves"><img
  src="images/weather_station.png" width="180" /></a>
</p>

**[Elixir For Finance](https://www.financialelixir.dev)** — Learn how to
navigate markets and trading without leaving the BEAM. Livebook for exploration,
Explorer for dataframes, VegaLite for visualizations. This book goes through it
all!

**[Elixir Patterns](https://elixirpatterns.dev)** — The essential BEAM handbook
for the busy developer. The patterns and mental models covered in this book
teach you how to build scalable systems that can handle whatever production
throws at them.

**[Programming Nerves](https://www.programmingnerves.dev/)** — The best place to
start if you are looking to get your own hardware projects up and running with
Elixir and Nerves. I doubt you'll find a more fun and enjoyable hardware book
out there!

**[Build a Weather Station with Elixir and Nerves](https://pragprog.com/titles/passweather/build-a-weather-station-with-elixir-and-nerves/)**
— A project-based introduction to Nerves. Wire up the sensors, capture readings
and then pipe the data into a time series database that can be visualized with
Grafana.

## Setting Up OctoFetch

If you want to create a downloader utility for a particular GitHub repository, you can use this library
to take care of all of the boilerplate, validation, and archive extraction. For example, if you want to create
a downloader for Litestream, you can do the following:

```elixir
defmodule Litestream.Downloader do
  use OctoFetch,
    latest_version: "0.3.9",
    github_repo: "benbjohnson/litestream",
    download_versions: %{
      "0.3.9" => [
        {:darwin, :amd64, "74599a34dc440c19544f533be2ef14cd4378ec1969b9b4fcfd24158946541869"},
        {:linux, :amd64, "806e1cca4a2a105a36f219a4c212a220569d50a8f13f45f38ebe49e6699ab99f"},
        {:linux, :arm64, "61acea9d960633f6df514972688c47fa26979fbdb5b4e81ebc42f4904394c5c5"}
      ],
      "0.3.8" => [
        {:darwin, :amd64, "d359a4edd1cb98f59a1a7c787bbd0ed30c6cc3126b02deb05a0ca501ff94a46a"},
        {:linux, :amd64, "530723d95a51ee180e29b8eba9fee8ddafc80a01cab7965290fb6d6fc31381b3"},
        {:linux, :arm64, "1d6fb542c65b7b8bf91c8859d99f2f48b0b3251cc201341281f8f2c686dd81e2"}
      ]
    }

  # You must implement this function to generate the names of the downloads based on the
  # user's current running environment
  @impl true
  def download_name(version, :darwin, arch), do: "litestream-v#{version}-darwin-#{arch}.zip"
  def download_name(version, :linux, arch), do: "litestream-v#{version}-linux-#{arch}.tar.gz"
end
```

You would then be able to download the release artifact by doing the following:

```elixir
iex (1) > Litestream.Downloader.download(".")
{:ok, ["./litestream"], []}
```

## Permissions and Unneeded Files

OctoFetch only takes file contents from archives. Downloaded files get the same permissions as any other new file
(based on your umask), so **binaries are not executable until you make them so**, symbolic links and other special
entries in archives are skipped, and every regular file in an archive is written, including READMEs and licenses you
may not need. This keeps every permission a downloaded file ends up with an explicit decision in your code. Use the
`post_write_hook/1` callback to set permissions and to clean up:

```elixir
@impl true
def post_write_hook(file) do
  if Path.basename(file) in ["litestream", "litestream.exe"] do
    File.chmod!(file, 0o755)
  else
    File.rm!(file)
  end

  :ok
end
```

## Adding a New Version

`mix octo_fetch.checksums` downloads the artifacts of a new version and prints the entry to add to
`:download_versions`. When the project publishes a checksums file with its releases, pass its name so that every
checksum is verified against it:

```shell
$ mix octo_fetch.checksums Litestream.Downloader 0.5.10 --checksums-file checksums.txt
```

The platforms default to those of the downloader's default version, and `--platform linux/arm64` (which can be given
more than once) picks them explicitly. Without `--checksums-file`, compare the printed checksums with the ones the
project announces before pinning them.

## Downloading at Build Time

Instead of downloading when your application boots, you can download the artifact while building it, for example in
a Dockerfile. Your production environment then never needs to reach GitHub, and a missing build or checksum mismatch
fails the image build rather than a deploy:

```shell
$ mix octo_fetch.download Litestream.Downloader --output priv/litestream --version 0.3.9 --os linux --arch arm64
```

The task compiles your project, runs the same checksum verification, extraction and hooks as `download/2`, and exits
with a non-zero status on any failure. `--version`, `--os` and `--arch` default to the downloader's default version
and the platform running the task, and `mix octo_fetch.download Litestream.Downloader --list` prints everything the
downloader supports.

Docker's `TARGETOS` and `TARGETARCH` build arguments use the same names as OctoFetch, so multi-platform builds (which
may run on a different platform than the one they build for) download the right binary:

```dockerfile
ARG TARGETOS
ARG TARGETARCH
RUN mix compile
RUN mix octo_fetch.download Litestream.Downloader --output priv/litestream --os $TARGETOS --arch $TARGETARCH
RUN mix release
```

Downloading into your application's `priv` directory before `mix release` includes the artifact in the release. Make
sure the downloader's `pre_download_hook/2` looks in the same place at runtime, so that it skips the download. Also
note that OctoFetch only knows about operating systems and architectures: a Linux build linked against glibc will not
run on musl based images such as Alpine.

## Security

OctoFetch only writes artifacts whose SHA256 checksums you pinned in `:download_versions`. Downloads happen over
HTTPS with certificate verification, the checksum is verified before anything touches the disk, and archives that
contain absolute paths or `..` entries are rejected outright. See [SECURITY.md](SECURITY.md) for the full security
model and for how to report a vulnerability.

Pinned checksums are only as trustworthy as the process used to collect them, so when adding a new version check
them against the checksums the upstream project publishes, for example with `mix octo_fetch.checksums`'s
`--checksums-file` option (see [Adding a New Version](#adding-a-new-version)).

## Proxies

Downloads go through the proxy in the `HTTPS_PROXY` (or `https_proxy`) environment variable when it is set. Credentials
in the proxy URL (`http://user:password@proxy.example.com:3128`) are sent to the proxy, never to GitHub, and are never
logged. Hosts listed in `NO_PROXY` (or `no_proxy`) bypass the proxy, where `example.com` and `.example.com` both cover
the domain and its subdomains and `*` disables the proxy entirely. CIDR ranges in `NO_PROXY` are not supported.

## Attribution

It wouldn't be right to not include somewhere in this project a "thank you" to the various projects and people that
helped make this possible:

- The logo for the project is an edited version of an SVG image from the [unDraw project](https://undraw.co/)
- The work done in [Phoenix Tailwind](https://github.com/phoenixframework/tailwind) served as a baseline for how to
  structure this library.
