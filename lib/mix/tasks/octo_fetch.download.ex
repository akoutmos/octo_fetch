defmodule Mix.Tasks.OctoFetch.Download do
  @shortdoc "Downloads a release artifact with an OctoFetch downloader module"

  @moduledoc """
  Downloads a release artifact with an OctoFetch downloader module, for example while building a
  Docker image, so that the application does not need to download it when it boots.

      $ mix octo_fetch.download DOWNLOADER --output DIR [--version VERSION] [--os OS] [--arch ARCH]
      $ mix octo_fetch.download DOWNLOADER --list

  `DOWNLOADER` is the name of a module that calls `use OctoFetch`, from your project or from one
  of its dependencies. The project is compiled first so that the module is available.

  The artifact goes through the same checksum verification, extraction and hooks as calling
  `download/2` on the downloader. When the downloader's `pre_download_hook/2` reports that the
  artifact is already present, the task prints that and succeeds. Any failure, including a
  checksum mismatch or a file that could not be written, exits with a non-zero status so that
  build scripts stop.

  ## Options

    * `--output` (`-o`) - the directory to write to. It is created if it does not exist. Required
      unless `--list` is given.
    * `--version` - the version to download. Defaults to the downloader's default version.
    * `--os` - the operating system to download for, such as `linux` or `darwin`. Defaults to
      the operating system of the machine running the task.
    * `--arch` - the architecture to download for, such as `amd64` or `arm64`. Defaults to the
      architecture of the machine running the task.
    * `--list` - prints the versions and platforms the downloader supports, then exits.

  ## Docker builds

  Docker's `TARGETOS` and `TARGETARCH` build arguments use the same names as OctoFetch, so a
  multi-platform image can download the binary for the platform being built rather than the
  platform the build happens to run on (they differ when cross-building with `docker buildx`):

      ARG TARGETOS
      ARG TARGETARCH
      RUN mix compile
      RUN mix octo_fetch.download PromEx.GrafanaAgent.Downloader \\
            --output priv/grafana_agent/bin --os $TARGETOS --arch $TARGETARCH
      RUN mix release

  Downloading into the application's `priv` directory before `mix release` puts the artifact in
  the release. Whether the application then skips its own download at boot depends on the
  downloader's `pre_download_hook/2`, so check where that hook looks for an existing artifact.
  """

  use Mix.Task

  alias OctoFetch.Platform

  @switches [output: :string, version: :string, os: :string, arch: :string, list: :boolean]
  @aliases [o: :output]

  @usage "mix octo_fetch.download DOWNLOADER --output DIR [--version VERSION] [--os OS] [--arch ARCH] [--list]"

  @impl Mix.Task
  def run(args) do
    {opts, downloader_name} = parse_args!(args)

    # Compile the project (and load its configuration) so that the downloader module exists
    Mix.Task.run("app.config")

    downloader = load_downloader!(downloader_name)
    download_versions = Keyword.fetch!(downloader.init_opts(), :download_versions)

    if opts[:list] do
      print_supported_downloads(downloader, download_versions)
    else
      download!(downloader, download_versions, opts)
    end
  end

  defp parse_args!(args) do
    case OptionParser.parse(args, strict: @switches, aliases: @aliases) do
      {opts, [downloader_name], []} ->
        if is_nil(opts[:output]) and not Keyword.get(opts, :list, false) do
          Mix.raise("The --output option is required. Usage: #{@usage}")
        end

        {opts, downloader_name}

      {_opts, _positional, [_ | _] = invalid} ->
        invalid_options = Enum.map_join(invalid, ", ", fn {option, _value} -> option end)
        Mix.raise("Invalid option(s): #{invalid_options}. Usage: #{@usage}")

      {_opts, _positional, []} ->
        Mix.raise("Expected exactly one downloader module. Usage: #{@usage}")
    end
  end

  defp load_downloader!(downloader_name) do
    downloader = Module.concat([downloader_name])

    cond do
      not match?({:module, _}, Code.ensure_loaded(downloader)) ->
        Mix.raise("Could not find the module #{inspect(downloader)}. Check the name and that it is compiled.")

      not octo_fetch_downloader?(downloader) ->
        Mix.raise("#{inspect(downloader)} is not an OctoFetch downloader. Downloader modules call `use OctoFetch`.")

      true ->
        downloader
    end
  end

  defp octo_fetch_downloader?(downloader) do
    behaviours = downloader.module_info(:attributes) |> Keyword.get_values(:behaviour) |> List.flatten()
    OctoFetch.Downloader in behaviours and function_exported?(downloader, :init_opts, 0)
  end

  defp print_supported_downloads(downloader, download_versions) do
    default_version = downloader.default_version()

    Mix.shell().info("#{inspect(downloader)} supports:")

    download_versions
    |> Map.keys()
    |> Enum.sort(&version_newer_or_equal?/2)
    |> Enum.each(fn version ->
      platforms = download_versions |> Map.fetch!(version) |> Enum.map_join(", ", &platform_name/1)
      default_marker = if version == default_version, do: " (default)", else: ""
      Mix.shell().info("  #{version}#{default_marker}: #{platforms}")
    end)
  end

  defp download!(downloader, download_versions, opts) do
    version = opts[:version] || downloader.default_version()

    builds =
      case Map.fetch(download_versions, version) do
        {:ok, builds} ->
          builds

        :error ->
          supported = download_versions |> Map.keys() |> Enum.sort(&version_newer_or_equal?/2) |> Enum.join(", ")
          Mix.raise("#{inspect(downloader)} does not support version #{version}. Supported versions: #{supported}")
      end

    {os, arch} = resolve_platform!(downloader, version, builds, opts)

    output_dir = Keyword.fetch!(opts, :output)
    File.mkdir_p!(output_dir)

    downloader.download(output_dir,
      override_version: version,
      override_operating_system: os,
      override_architecture: arch
    )
    |> report_result!(downloader, "#{version} #{os}/#{arch}", output_dir)
  end

  # Values from the command line are matched against the platforms pinned for the version rather
  # than converted to atoms, so that typos produce a helpful error instead of new atoms
  defp resolve_platform!(downloader, version, builds, opts) do
    os = opts[:os] || current_platform!(Platform.current_os())
    arch = opts[:arch] || current_platform!(Platform.current_architecture())

    case Enum.find(builds, fn {build_os, build_arch, _sha} ->
           "#{build_os}" == "#{os}" and "#{build_arch}" == "#{arch}"
         end) do
      {build_os, build_arch, _sha} ->
        {build_os, build_arch}

      nil ->
        available = Enum.map_join(builds, ", ", &platform_name/1)

        Mix.raise(
          "#{inspect(downloader)} has no #{version} download for #{os}/#{arch}. Available platforms: #{available}. " <>
            "Use --os and --arch to choose one."
        )
    end
  end

  defp current_platform!({:ok, value}), do: value
  defp current_platform!({:error, reason}), do: Mix.raise("#{reason}. Use --os and --arch to choose a platform.")

  defp report_result!({:ok, files, []}, downloader, description, _output_dir) do
    Mix.shell().info("Downloaded #{inspect(downloader)} #{description}:")
    Enum.each(files |> Enum.reverse(), &Mix.shell().info("  #{&1}"))
  end

  defp report_result!({:ok, _files, failed_files}, downloader, description, _output_dir) do
    Mix.raise(
      "Downloaded #{inspect(downloader)} #{description} but could not write: " <>
        Enum.join(Enum.reverse(failed_files), ", ")
    )
  end

  defp report_result!(:skip, downloader, description, output_dir) do
    Mix.shell().info("Skipped #{inspect(downloader)} #{description}: it is already present in #{output_dir}")
  end

  defp report_result!({:skip, metadata}, downloader, description, output_dir) do
    Mix.shell().info(
      "Skipped #{inspect(downloader)} #{description}: it is already present in #{output_dir} (#{inspect(metadata)})"
    )
  end

  defp report_result!({:error, reason}, downloader, description, _output_dir) do
    Mix.raise("Failed to download #{inspect(downloader)} #{description}: #{reason}")
  end

  defp platform_name({os, arch, _sha}), do: "#{os}/#{arch}"

  # Newest first for versions that parse as SemVer, falling back to plain string ordering
  defp version_newer_or_equal?(left, right) do
    case {Version.parse(left), Version.parse(right)} do
      {{:ok, left_version}, {:ok, right_version}} -> Version.compare(left_version, right_version) != :lt
      _ -> left >= right
    end
  end
end
