defmodule OctoFetch.Downloader do
  @moduledoc """
  This module defines the callbacks that a GitHub downloader needs
  to implement in order to fetch artifacts from GitHub. `base_url/2` and
  `default_version/0` are automatically implemented for you when you use
  the `OctoFetch` module, but you always have the option to
  override their default implementations.
  """

  @type os() :: :linux | :darwin | :freebsd | :windows
  @type arch() :: :arm64 | :amd64
  @type download_result() ::
          {:ok, successful_files :: list(), failed_files :: list()} | {:error, String.t()} | :skip | {:skip, any()}
  @type pre_download_hook_result() :: :cont | :skip | {:skip, any()}

  @doc """
  This callback generates the base URL for the artifact based on the provided GitHub repo
  and the requested version. Only `https://` URLs are accepted. The default implementation
  from `OctoFetch` is:

  ```elixir
  def base_url(github_repo, version) do
    "https://github.com/\#{github_repo}/releases/download/v\#{version}/"
  end
  ```
  """
  @callback base_url(github_repo :: String.t(), version :: String.t()) :: String.t()

  @doc """
  This callback returns the default version that should be downloaded if the
  user does not override the version. It will default to the value of `:latest_version`
  as provided to the `OctoFetch` `__using__/1` macro.
  """
  @callback default_version :: String.t()

  @doc """
  This function must be implemented by your downloader module and is used to
  dynamically generate the name of the download artifact based on the user's
  running environment. If the artifact is not an archive, the name is also used
  as the file name that is written to the output directory. For example, for
  Litestream you would do something like so to ensure that users download the
  proper artifact:

  ```elixir
  def download_name(version, :darwin, arch), do: "litestream-v\#{version}-darwin-\#{arch}.zip"
  def download_name(version, :linux, arch), do: "litestream-v\#{version}-linux-\#{arch}.tar.gz"
  ```
  """
  @callback download_name(version :: String.t(), operating_system :: os(), architecture :: arch()) ::
              String.t()

  @doc """
  This callback is invoked whenever a file is written to the filesystem as
  a result of the download. This callback may be invoked several times
  if the download was an archive file and contained multiple files.

  OctoFetch deliberately never carries anything over from an archive except file contents,
  so that every permission a downloaded file ends up with was granted explicitly here:

  - Files are written with the same permissions as any other newly created file (based on
    the umask), whatever permissions they had in the archive. In particular, executables are
    **not** executable until you make them so. A file that replaces an existing one keeps the
    permissions of the file it replaces.
  - Only regular files are extracted. Symbolic links, hard links and devices in an archive are
    skipped. (Zip archives store symbolic links in a way the BEAM cannot tell apart from regular
    files, so a link in a zip archive is written as a small file containing the link's target.)
  - Every regular file in an archive is written, including ones you may not need, such as
    READMEs, licenses and configuration examples.

  Use this callback to set the permissions you need and to delete the files you don't:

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
  """
  @callback post_write_hook(file :: String.t()) :: :ok

  @doc """
  This callback is invoked prior to a file being downloaded. This gives you
  the opportunity to skip the download if you so choose by returning `:skip` or `{:skip, any()}`.
  Otherwise, return `:cont` to continue with the download. If you return the `{:skip, any()}` tuple,
  you can use the second element in the tuple to provide your downstream consumers information about
  why the download was skipped. The most obvious case for this is to skip downloading because the
  file/directory already exists on disk and the `:skip` tuple can contain the absolute path to that
  download.
  """
  @callback pre_download_hook(file :: String.t(), output_dir :: String.t()) :: pre_download_hook_result()

  @doc """
  This callback acts as a pass through to the `OctoFetch` module for the
  downloader implementation. See `OctoFetch.download/3` for supported `opts`.
  """
  @callback download(output_dir :: String.t(), opts :: Keyword.t()) :: download_result()
end
