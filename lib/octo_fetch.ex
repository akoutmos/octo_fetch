defmodule OctoFetch do
  @moduledoc """
  This library allows you to download release artifacts from GitHub. By using this library
  you get the following functionality for your GitHub downloader client:

  - Automatic SHA256 validation for downloaded artifacts (security measure to ensure that
    users download valid copies of artifacts)
  - Automatic archive extraction for `.zip` and `.tar.gz` downloads, with protection against
    archive entries that try to write outside of the output directory
  - Dynamic artifact downloading based on user's platform
  - Support only specific versions of artifacts from the provided repo

  ## Sample usage

  If you want to make a downloader for the Litestream binary for example, you can define
  a downloader module like so:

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
    def download_name(version, :darwin, arch), do: "litestream-v\#{version}-darwin-\#{arch}.zip"
    def download_name(version, :linux, arch), do: "litestream-v\#{version}-linux-\#{arch}.tar.gz"
  end
  ```

  You would then be able to download the release artifact by doing the following:

  ```elixir
  Litestream.Downloader.download(".")
  ```

  If you are on an ARM based Mac, the above snippet won't work since Litestream does not currently
  build ARM artifacts. But you can always override what OctoFetch dynamically resolves
  by doing the following:

  ```elixir
  Litestream.Downloader.download(".", override_architecture: :amd64)
  ```

  Be sure to look at the `OctoFetch.download/3` docs for supported options and
  `OctoFetch.Downloader` to see what behaviour callbacks you can override.

  ## Security model

  - Every artifact must have a pinned SHA256 checksum in `:download_versions`. The checksum is
    verified before anything is extracted or written to disk, so a release asset that was
    swapped out upstream after you pinned it will be rejected.
  - Downloads are only performed over HTTPS with peer and hostname verification enabled.
  - Archive entries with absolute paths or `..` segments, or names that appear more than once,
    cause the whole artifact to be rejected.
  - Only regular files are extracted, and no permissions are taken from archives: symbolic
    links are never created and nothing is made executable unless your
    `c:OctoFetch.Downloader.post_write_hook/1` does it (see its documentation).
  - Artifacts are streamed to disk in a private staging directory inside the output directory
    rather than held in memory, and finished files are renamed into place so that a partially
    written binary is never left behind under its final name.
  - `:github_repo` and `:download_versions` can only be set via `use OctoFetch`, and cannot be
    overridden when calling `download/2` at runtime.
  """

  require Logger

  alias OctoFetch.Archive
  alias OctoFetch.Checksum
  alias OctoFetch.HTTP
  alias OctoFetch.Platform

  @required_opts [:latest_version, :github_repo, :download_versions]

  # These options determine *what* gets downloaded and *what checksum it must have*, so they can
  # only be provided at compile time via `use OctoFetch`.
  @compile_time_only_opts [:latest_version, :github_repo, :download_versions]

  defmacro __using__(opts) do
    # Validate that the required options are provided
    Enum.each(@required_opts, fn key ->
      unless Keyword.has_key?(opts, key) do
        raise ArgumentError, "#{inspect(key)} is a required option when calling `use OctoFetch`"
      end
    end)

    latest_version = Keyword.fetch!(opts, :latest_version)

    quote do
      @behaviour OctoFetch.Downloader

      # Validates the downloader configuration (checksum formats, etc) once the module is compiled
      @after_compile OctoFetch

      @impl true
      def base_url(github_repo, version) do
        "https://github.com/#{github_repo}/releases/download/v#{version}/"
      end

      @impl true
      def default_version do
        unquote(latest_version)
      end

      @impl true
      def download_name(_, _, _) do
        raise "#{__MODULE__} must implement the download_name/3 callback"
      end

      @impl true
      def post_write_hook(_) do
        :ok
      end

      @impl true
      def pre_download_hook(_, _) do
        :cont
      end

      @impl true
      def download(output_dir, opts \\ []) do
        opts = OctoFetch.__merge_runtime_opts__(__MODULE__, unquote(opts), opts)
        OctoFetch.download(__MODULE__, output_dir, opts)
      end

      @doc false
      def init_opts do
        unquote(opts)
      end

      defoverridable OctoFetch.Downloader
    end
  end

  @doc false
  def __after_compile__(env, _bytecode) do
    case validate_config(env.module.init_opts()) do
      :ok ->
        :ok

      {:error, reason} ->
        raise ArgumentError, "invalid OctoFetch configuration in #{inspect(env.module)}: #{reason}"
    end
  end

  @doc false
  def __merge_runtime_opts__(downloader_module, compile_time_opts, runtime_opts) do
    case Keyword.take(runtime_opts, @compile_time_only_opts) do
      [] ->
        Keyword.merge(compile_time_opts, runtime_opts)

      forbidden ->
        raise ArgumentError,
              "#{inspect(Keyword.keys(forbidden))} can only be configured via `use OctoFetch` and cannot be " <>
                "overridden when calling #{inspect(downloader_module)}.download/2"
    end
  end

  @doc """
  Download the GitHub release artifact and write it to the specified location.

  The supported `opts` arguments are:

  - `override_version`: By default, the latest version (as specified by the downloader module) will
    be downloaded. But you can also specify any additional versions that are also supported by the
    `:download_versions` map.

  - `override_operating_system`: By default, the operating system is dynamically determined based on
    what the BEAM reports. If you would like to override those results, you can pass
    `:windows`, `:darwin`, `:linux`, or `:freebsd`.

  - `override_architecture`: By default, the architecture is dynamically determined based on
    what the BEAM reports. If you would like to override those results, you can pass `:amd64`
    or `:arm64`.

  - `connect_timeout`: How long (in milliseconds) to wait to establish a connection. Defaults to 30 seconds.

  - `download_timeout`: How long (in milliseconds) to wait for the whole download to complete.
    Defaults to 10 minutes.
  """
  @spec download(downloader_module :: module(), output_dir :: String.t(), opts :: Keyword.t()) ::
          OctoFetch.Downloader.download_result()
  def download(downloader_module, output_dir, opts) do
    version_download_matrix = Keyword.fetch!(opts, :download_versions)
    github_repo = Keyword.fetch!(opts, :github_repo)

    version =
      Keyword.get_lazy(opts, :override_version, fn ->
        downloader_module.default_version()
      end)

    with :ok <- validate_config(opts),
         :ok <- check_output_dir(output_dir),
         {:ok, version_downloads} <- check_requested_version(version, version_download_matrix),
         {:ok, operating_system} <- get_platform_os(opts),
         {:ok, architecture} <- get_platform_architecture(opts),
         {:ok, sha_checksum} <-
           get_sha_for_platform(operating_system, architecture, version_downloads),
         {:ok, artifact_name} <-
           generate_artifact_name(downloader_module, version, operating_system, architecture),
         {:ok, full_download_url} <-
           generate_download_url(downloader_module, github_repo, version, artifact_name),
         :cont <- run_pre_download_hook(downloader_module, artifact_name, output_dir),
         {:ok, successful_files, failed_files} <-
           fetch_and_write(downloader_module, output_dir, artifact_name, sha_checksum, full_download_url, opts) do
      {:ok, successful_files, failed_files}
    else
      {:error, reason} ->
        Logger.warning("Failed to download release from GitHub. #{reason}")
        {:error, reason}

      {:skip, _metadata} = skip_tuple ->
        skip_tuple

      :skip ->
        :skip
    end
  end

  @doc false
  @spec validate_config(Keyword.t()) :: :ok | {:error, String.t()}
  def validate_config(opts) do
    with :ok <- validate_github_repo(Keyword.get(opts, :github_repo)),
         :ok <- validate_latest_version(Keyword.get(opts, :latest_version)) do
      validate_download_versions(Keyword.get(opts, :download_versions))
    end
  end

  defp validate_github_repo(github_repo) when is_binary(github_repo) do
    valid_format? = Regex.match?(~r/\A[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\z/, github_repo)
    dot_segments? = github_repo |> String.split("/") |> Enum.any?(&(&1 in [".", ".."]))

    if valid_format? and not dot_segments? do
      :ok
    else
      {:error, ":github_repo must be in the form \"owner/repo\", got: #{inspect(github_repo)}"}
    end
  end

  defp validate_github_repo(github_repo) do
    {:error, ":github_repo must be a string in the form \"owner/repo\", got: #{inspect(github_repo)}"}
  end

  # :latest_version is not passed when OctoFetch.download/3 is called directly
  defp validate_latest_version(nil), do: :ok
  defp validate_latest_version(version) when is_binary(version), do: :ok
  defp validate_latest_version(version), do: {:error, ":latest_version must be a string, got: #{inspect(version)}"}

  defp validate_download_versions(download_versions) when is_map(download_versions) do
    Enum.reduce_while(download_versions, :ok, fn
      {version, builds}, :ok when is_binary(version) and is_list(builds) ->
        case Enum.find(builds, &(not valid_build?(&1))) do
          nil ->
            {:cont, :ok}

          invalid_build ->
            {:halt,
             {:error,
              "invalid entry for version #{inspect(version)} in :download_versions: #{inspect(invalid_build)}. " <>
                "Entries must be {os :: atom(), arch :: atom(), sha256 :: String.t()} where sha256 is " <>
                "the 64 character hex encoded SHA256 checksum of the artifact"}}
        end

      {version, _builds}, :ok ->
        {:halt,
         {:error,
          "invalid :download_versions entry for #{inspect(version)}. Expected a string version mapped to a list"}}
    end)
  end

  defp validate_download_versions(download_versions) do
    {:error, ":download_versions must be a map, got: #{inspect(download_versions)}"}
  end

  defp valid_build?({os, arch, sha}) when is_atom(os) and is_atom(arch) and is_binary(sha) do
    Regex.match?(~r/\A[0-9a-fA-F]{64}\z/, sha)
  end

  defp valid_build?(_), do: false

  defp check_output_dir(output_dir) do
    if File.dir?(output_dir) do
      :ok
    else
      {:error, "Output directory #{output_dir} does not exist"}
    end
  end

  defp run_pre_download_hook(downloader_module, artifact_name, output_dir) do
    case downloader_module.pre_download_hook(artifact_name, output_dir) do
      :cont ->
        :cont

      :skip ->
        :skip

      {:skip, _metadata} = skip_tuple ->
        skip_tuple

      unexpected ->
        {:error,
         "#{inspect(downloader_module)}.pre_download_hook/2 must return :cont, :skip or {:skip, any()}, " <>
           "got: #{inspect(unexpected)}"}
    end
  end

  # The artifact is streamed into a private staging directory inside the output directory, so
  # that neither it nor its extracted contents are ever held in memory, and so that the finished
  # files can be renamed into place. The staging directory is always removed afterwards.
  defp fetch_and_write(downloader_module, output_dir, artifact_name, sha_checksum, download_url, opts) do
    with {:ok, staging_dir} <- Archive.create_staging_dir(output_dir) do
      try do
        artifact_path = Path.join(staging_dir, "artifact")

        with :ok <- download_artifact(download_url, artifact_path, opts),
             :ok <- verify_artifact_checksum(artifact_path, sha_checksum, download_url),
             {:ok, files_to_write} <- Archive.extract(artifact_path, artifact_name, Path.join(staging_dir, "extracted")) do
          {successful_files, failed_files} =
            Archive.write_files(files_to_write, output_dir, &downloader_module.post_write_hook/1)

          {:ok, successful_files, failed_files}
        end
      after
        _ = File.rm_rf(staging_dir)
      end
    end
  end

  defp download_artifact(download_url, artifact_path, opts) do
    github_repo = Keyword.fetch!(opts, :github_repo)

    Logger.info("Downloading #{github_repo} from #{HTTP.redact_url(download_url)}")

    HTTP.download(download_url, artifact_path, opts)
  end

  defp verify_artifact_checksum(artifact_path, known_sha_checksum, download_url) do
    with {:ok, computed_sha} <- Checksum.sha256_file(artifact_path) do
      if String.downcase(known_sha_checksum) == computed_sha do
        :ok
      else
        {:error, "Invalid SHA256 value computed for #{HTTP.redact_url(download_url)}"}
      end
    end
  end

  defp get_sha_for_platform(operating_system, architecture, version_downloads) do
    version_downloads
    |> Enum.find_value(fn {os_entry, arch_entry, sha} ->
      if os_entry == operating_system and arch_entry == architecture do
        sha
      end
    end)
    |> case do
      nil ->
        {:error,
         "Your platform is not supported for the provided version (os=#{operating_system}, architecture=#{architecture})"}

      sha ->
        {:ok, sha}
    end
  end

  defp check_requested_version(requested_version, supported_versions) do
    case Map.fetch(supported_versions, requested_version) do
      {:ok, sha_checksums} -> {:ok, sha_checksums}
      # String versions keep the plain message (downstream tests match on it); anything else is
      # inspected rather than risking a Protocol.UndefinedError while building the error
      _ when is_binary(requested_version) -> {:error, "#{requested_version} is not a supported version"}
      _ -> {:error, "#{inspect(requested_version)} is not a supported version"}
    end
  end

  @doc false
  # Also used by `mix octo_fetch.checksums`
  def download_url(downloader_module, github_repo, version, artifact_name) do
    generate_download_url(downloader_module, github_repo, version, artifact_name)
  end

  defp generate_download_url(downloader_module, github_repo, version, artifact_name) do
    base_url = downloader_module.base_url(github_repo, version)
    download_url = String.trim_trailing(base_url, "/") <> "/" <> String.trim_leading(artifact_name, "/")

    case URI.parse(download_url) do
      %URI{scheme: "https", host: host} when is_binary(host) and host != "" ->
        {:ok, download_url}

      _ ->
        {:error, "Refusing to download #{HTTP.redact_url(download_url)} as only https:// URLs are supported"}
    end
  end

  defp get_platform_os(opts) do
    case Keyword.fetch(opts, :override_operating_system) do
      {:ok, operating_system} -> {:ok, operating_system}
      :error -> Platform.current_os()
    end
  end

  defp get_platform_architecture(opts) do
    case Keyword.fetch(opts, :override_architecture) do
      {:ok, architecture} -> {:ok, architecture}
      :error -> Platform.current_architecture()
    end
  end

  defp generate_artifact_name(downloader_module, version, operating_system, architecture) do
    case downloader_module.download_name(version, operating_system, architecture) do
      artifact_name when is_binary(artifact_name) and artifact_name != "" ->
        {:ok, artifact_name}

      other ->
        {:error, "#{inspect(downloader_module)}.download_name/3 must return a non-empty string, got: #{inspect(other)}"}
    end
  end
end
