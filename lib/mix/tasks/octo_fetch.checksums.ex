defmodule Mix.Tasks.OctoFetch.Checksums do
  @shortdoc "Computes the SHA256 checksums to pin for a new version of a downloader"

  @moduledoc """
  Downloads the artifacts of a version that a downloader module doesn't pin yet, and prints the
  `:download_versions` entry with their SHA256 checksums, ready to paste into the module.

      $ mix octo_fetch.checksums DOWNLOADER VERSION [--platform OS/ARCH ...] [--checksums-file NAME]

  `DOWNLOADER` is the name of a module that calls `use OctoFetch`, from your project or from one
  of its dependencies. The artifact names and URLs come from its `download_name/3` and
  `base_url/2` callbacks, exactly as they will when the version is downloaded later.

  ## Options

    * `--platform` - an `os/arch` pair to compute a checksum for, such as `linux/arm64`. Can be
      given more than once. Defaults to the platforms pinned for the downloader's default version.
    * `--checksums-file` - the name of a checksums file published alongside the release
      artifacts, such as `checksums.txt` or `SHA256SUMS`. Every checksum must then match the one
      the project published, otherwise the task fails without printing anything to pin.

  ## Trusting the checksums

  Pinning a checksum protects against an artifact changing after it was pinned. It cannot
  tell whether the artifact was already tampered with when it was downloaded to compute the
  checksum. Use `--checksums-file` when the project publishes one, or otherwise compare the
  printed checksums with the ones the project announces before pinning them.

  ## Example

      $ mix octo_fetch.checksums Litestream.Downloader 0.5.10 --checksums-file checksums.txt
      Downloaded litestream-0.5.10-linux-x86_64.tar.gz
      ...
      Checksums for Litestream.Downloader 0.5.10, verified against checksums.txt:

          "0.5.10" => [
            {:linux, :amd64, "..."},
            ...
          ]
  """

  use Mix.Task

  alias OctoFetch.Archive
  alias OctoFetch.Checksum
  alias OctoFetch.HTTP

  @switches [platform: :keep, checksums_file: :string]

  @usage "mix octo_fetch.checksums DOWNLOADER VERSION [--platform OS/ARCH ...] [--checksums-file NAME]"

  @impl Mix.Task
  def run(args) do
    {opts, downloader_name, version} = parse_args!(args)
    downloader = Mix.OctoFetch.load_downloader!(downloader_name)
    init_opts = downloader.init_opts()
    github_repo = Keyword.fetch!(init_opts, :github_repo)

    platforms = platforms!(downloader, Keyword.fetch!(init_opts, :download_versions), opts)

    # Work out every artifact name and URL before downloading anything
    artifacts = artifacts!(downloader, github_repo, version, platforms)
    checksums = download_checksums!(artifacts)

    verification =
      case opts[:checksums_file] do
        nil ->
          nil

        checksums_file ->
          verify_against_published!(downloader, github_repo, version, checksums_file, artifacts, checksums)
          checksums_file
      end

    print_entry(downloader, version, platforms, checksums, verification)
  end

  defp parse_args!(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [downloader_name, version], []} ->
        {opts, downloader_name, version}

      {_opts, _positional, [_ | _] = invalid} ->
        invalid_options = Enum.map_join(invalid, ", ", fn {option, _value} -> option end)
        Mix.raise("Invalid option(s): #{invalid_options}. Usage: #{@usage}")

      {_opts, _positional, []} ->
        Mix.raise("Expected a downloader module and a version. Usage: #{@usage}")
    end
  end

  defp platforms!(downloader, download_versions, opts) do
    case Keyword.get_values(opts, :platform) do
      [] ->
        default_version = downloader.default_version()

        case Map.fetch(download_versions, default_version) do
          {:ok, builds} -> Enum.map(builds, fn {os, arch, _sha} -> {os, arch} end)
          :error -> Mix.raise("#{inspect(downloader)} pins no platforms for its default version. Use --platform.")
        end

      platforms ->
        Enum.map(platforms, &parse_platform!/1)
    end
  end

  # Downloaders pattern match on atoms, so the values have to become atoms. Only existing atoms
  # are accepted, which every OS and architecture a downloader handles is.
  defp parse_platform!(platform) do
    with [os, arch] <- String.split(platform, "/"),
         {:ok, os} <- existing_atom(os),
         {:ok, arch} <- existing_atom(arch) do
      {os, arch}
    else
      _ -> Mix.raise("Invalid --platform #{inspect(platform)}. Expected an os/arch pair such as linux/amd64.")
    end
  end

  defp existing_atom(""), do: :error

  defp existing_atom(value) do
    {:ok, String.to_existing_atom(value)}
  rescue
    ArgumentError -> :error
  end

  defp artifacts!(downloader, github_repo, version, platforms) do
    {artifacts, errors} =
      Enum.reduce(platforms, {[], []}, fn {os, arch} = platform, {artifacts, errors} ->
        with {:ok, artifact_name} <- artifact_name(downloader, version, os, arch),
             {:ok, url} <- OctoFetch.download_url(downloader, github_repo, version, artifact_name) do
          {[{platform, artifact_name, url} | artifacts], errors}
        else
          {:error, reason} -> {artifacts, ["#{Mix.OctoFetch.platform_name(platform)}: #{reason}" | errors]}
        end
      end)

    case errors do
      [] -> Enum.reverse(artifacts)
      errors -> Mix.raise("Could not work out what to download:\n  " <> Enum.join(Enum.reverse(errors), "\n  "))
    end
  end

  defp artifact_name(downloader, version, os, arch) do
    case downloader.download_name(version, os, arch) do
      artifact_name when is_binary(artifact_name) and artifact_name != "" -> {:ok, artifact_name}
      other -> {:error, "#{inspect(downloader)}.download_name/3 returned #{inspect(other)}"}
    end
  rescue
    error in FunctionClauseError ->
      if error.module == downloader and error.function == :download_name do
        {:error, "#{inspect(downloader)}.download_name/3 does not handle this platform"}
      else
        reraise error, __STACKTRACE__
      end
  end

  defp download_checksums!(artifacts) do
    {:ok, staging_dir} = Archive.create_staging_dir(System.tmp_dir!())

    try do
      {checksums, errors} =
        Enum.reduce(artifacts, {%{}, []}, fn {platform, artifact_name, url}, {checksums, errors} ->
          path = Archive.temp_path(Path.join(staging_dir, "artifact"))

          with :ok <- HTTP.download(url, path),
               {:ok, sha} <- Checksum.sha256_file(path) do
            Mix.shell().info("Downloaded #{artifact_name}")
            _ = File.rm(path)
            {Map.put(checksums, platform, sha), errors}
          else
            {:error, reason} -> {checksums, ["#{artifact_name}: #{reason}" | errors]}
          end
        end)

      case errors do
        [] -> checksums
        errors -> Mix.raise("Failed to download:\n  " <> Enum.join(Enum.reverse(errors), "\n  "))
      end
    after
      File.rm_rf(staging_dir)
    end
  end

  defp verify_against_published!(downloader, github_repo, version, checksums_file, artifacts, checksums) do
    published =
      with {:ok, url} <- OctoFetch.download_url(downloader, github_repo, version, checksums_file),
           {:ok, contents} <- HTTP.get(url) do
        Checksum.parse_checksums_file(contents)
      else
        {:error, reason} -> Mix.raise("Could not get #{checksums_file}: #{reason}")
      end

    downloaded =
      Enum.map(artifacts, fn {platform, artifact_name, _url} -> {artifact_name, Map.fetch!(checksums, platform)} end)

    case Checksum.compare(downloaded, published, checksums_file) do
      [] -> :ok
      problems -> Mix.raise("The downloads do not match #{checksums_file}:\n  " <> Enum.join(problems, "\n  "))
    end
  end

  defp print_entry(downloader, version, platforms, checksums, verification) do
    builds =
      Enum.map_join(platforms, ",\n", fn {os, arch} = platform ->
        "      {#{inspect(os)}, #{inspect(arch)}, #{inspect(Map.fetch!(checksums, platform))}}"
      end)

    heading =
      case verification do
        nil -> "Checksums for #{inspect(downloader)} #{version}:"
        checksums_file -> "Checksums for #{inspect(downloader)} #{version}, verified against #{checksums_file}:"
      end

    Mix.shell().info("""

    #{heading}

        #{inspect(version)} => [
    #{builds}
        ]
    """)

    if is_nil(verification) do
      Mix.shell().info(
        "These are the checksums of the files downloaded just now. Compare them with the checksums " <>
          "the project publishes before pinning them, or use --checksums-file."
      )
    end
  end
end
