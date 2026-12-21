defmodule OctoFetch.Archive do
  @moduledoc false

  # Internal helpers for turning a verified artifact on disk into files in the output directory.
  #
  # Everything in here assumes the artifact checksum has already been verified, but still treats
  # archive contents as untrusted, since a pinned checksum only proves that the archive is the one
  # the downloader author reviewed, not that everything in it is safe to write:
  #
  #   - Entry names must be plain relative paths, and each may only appear once. Otherwise the
  #     whole artifact is rejected and nothing is written.
  #   - Only regular files are extracted. Symbolic links, hard links, devices and FIFOs are never
  #     created.
  #   - Permissions from the archive (such as executable bits) are never kept. New files get the
  #     same permissions as any newly created file, and replaced files keep their own permissions.
  #     Downloader authors set the permissions they need, and delete files they don't, in their
  #     post_write_hook/1.

  require Logger

  @type file_entry() :: {relative_path :: String.t(), source_path :: String.t()}

  @doc """
  Creates a private directory inside `output_dir` for downloading and extracting an artifact.
  Keeping it in the output directory means finished files can be renamed into place, which is
  atomic, instead of copied. The caller removes it once the download is complete.
  """
  @spec create_staging_dir(output_dir :: String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def create_staging_dir(output_dir) do
    staging_dir = temp_path(Path.join(output_dir, "staging"))

    # File.mkdir/1 (rather than mkdir_p/1) fails if the path already exists
    case File.mkdir(staging_dir) do
      :ok -> {:ok, staging_dir}
      {:error, reason} -> {:error, "Failed to create a temporary directory in #{output_dir}: #{inspect(reason)}"}
    end
  end

  @doc """
  Returns the files contained in the artifact at `artifact_path` as `{relative_path, source_path}`
  tuples. `.zip`, `.tar.gz` and `.tgz` artifacts are extracted into `extract_dir`, anything else is
  returned as a single file named after the artifact.
  """
  @spec extract(artifact_path :: String.t(), artifact_name :: String.t(), extract_dir :: String.t()) ::
          {:ok, [file_entry()]} | {:error, String.t()}
  def extract(artifact_path, artifact_name, extract_dir) do
    cond do
      String.ends_with?(artifact_name, ".zip") ->
        extract_zip(artifact_path, artifact_name, extract_dir)

      String.ends_with?(artifact_name, [".tar.gz", ".tgz"]) ->
        extract_tar(artifact_path, artifact_name, extract_dir)

      true ->
        with {:ok, [{relative_path, _raw_name}]} <- select_regular_files([{artifact_name, :regular}], artifact_name) do
          {:ok, [{relative_path, artifact_path}]}
        end
    end
  end

  @doc """
  Moves the extracted files into `output_dir`, calling `post_write_hook` for each file that was
  written. Each file is renamed into place, so a crash part way through never leaves a truncated
  file behind under its final name.
  """
  @spec write_files([file_entry()], output_dir :: String.t(), post_write_hook :: (String.t() -> any())) ::
          {successful_files :: [String.t()], failed_files :: [String.t()]}
  def write_files(files, output_dir, post_write_hook) do
    default_mode = default_file_mode(output_dir)

    Enum.reduce(files, {[], []}, fn {relative_path, source_path}, {successful_acc, failed_acc} ->
      file_write_path = Path.join(output_dir, relative_path)
      file_write_dir = Path.dirname(file_write_path)

      with {:make_directory, :ok} <- {:make_directory, File.mkdir_p(file_write_dir)},
           {:write_file, :ok} <- {:write_file, install_file(source_path, file_write_path, default_mode)} do
        post_write_hook.(file_write_path)
        {[file_write_path | successful_acc], failed_acc}
      else
        {:make_directory, error} ->
          Logger.warning("Failed to create directory for #{file_write_path}: #{inspect(error)}")
          {successful_acc, [file_write_path | failed_acc]}

        {:write_file, error} ->
          Logger.warning("Failed to extract #{file_write_path}: #{inspect(error)}")
          {successful_acc, [file_write_path | failed_acc]}
      end
    end)
  end

  @doc false
  def temp_path(path) do
    # The name deliberately does not contain the target file name. Downloaders commonly detect a
    # finished download by matching file names in the output directory (e.g. in
    # pre_download_hook/2), and anything left behind by a crash must never look like one.
    Path.join(Path.dirname(path), ".octo_fetch-#{random_suffix()}.tmp")
  end

  defp extract_zip(artifact_path, artifact_name, extract_dir) do
    archive = String.to_charlist(artifact_path)

    with {:ok, entries} <- zip_entries(archive, artifact_name),
         {:ok, regular_files} <- select_regular_files(entries, artifact_name),
         {:ok, _extracted} <- unzip(archive, regular_files, extract_dir, artifact_name) do
      {:ok, extracted_paths(regular_files, extract_dir)}
    end
  end

  defp zip_entries(archive, artifact_name) do
    case :zip.list_dir(archive) do
      {:ok, entries} ->
        {:ok,
         for entry <- entries, elem(entry, 0) == :zip_file do
           {elem(entry, 1), File.Stat.from_record(elem(entry, 2)).type}
         end}

      # Not just {:error, reason}: some OTP versions return a bare :error for non-zip data
      _error ->
        corrupt_archive_error(artifact_name)
    end
  end

  defp unzip(archive, regular_files, extract_dir, artifact_name) do
    file_list = Enum.map(regular_files, fn {_relative_path, raw_name} -> raw_name end)

    case :zip.extract(archive, [{:cwd, String.to_charlist(extract_dir)}, {:file_list, file_list}]) do
      {:ok, extracted} -> {:ok, extracted}
      {:error, reason} -> zip_extract_error(reason, artifact_name)
    end
  end

  # :zip reports most failures as {:EXIT, {reason, stacktrace}}. Corrupt data shows up as
  # data_error, anything else (such as a file that cannot be written) is reported as it is.
  defp zip_extract_error({:EXIT, reason}, artifact_name), do: zip_extract_error(reason, artifact_name)

  defp zip_extract_error({reason, stacktrace}, artifact_name) when is_list(stacktrace),
    do: zip_extract_error(reason, artifact_name)

  defp zip_extract_error(:data_error, artifact_name), do: corrupt_archive_error(artifact_name)
  defp zip_extract_error(reason, artifact_name), do: {:error, "Failed to extract #{artifact_name}: #{inspect(reason)}"}

  defp extract_tar(artifact_path, artifact_name, extract_dir) do
    archive = String.to_charlist(artifact_path)

    with {:ok, entries} <- tar_entries(archive, artifact_name),
         {:ok, regular_files} <- select_regular_files(entries, artifact_name),
         :ok <- untar(archive, regular_files, extract_dir, artifact_name) do
      {:ok, extracted_paths(regular_files, extract_dir)}
    end
  end

  defp tar_entries(archive, artifact_name) do
    case :erl_tar.table(archive, [:compressed, :verbose]) do
      {:ok, entries} -> {:ok, for(entry <- entries, do: {elem(entry, 0), elem(entry, 1)})}
      {:error, reason} -> {:error, "Failed to extract #{artifact_name}: #{inspect(reason)}"}
    end
  end

  # Extracting only the names of regular files means that symbolic links, hard links and
  # devices are never created on disk
  defp untar(archive, regular_files, extract_dir, artifact_name) do
    files = Enum.map(regular_files, fn {_relative_path, raw_name} -> raw_name end)

    case erl_tar_extract(archive, [:compressed, {:cwd, String.to_charlist(extract_dir)}, {:files, files}]) do
      :ok -> :ok
      {:error, reason} -> {:error, "Failed to extract #{artifact_name}: #{inspect(reason)}"}
    end
  end

  # On OTP 29, erl_tar raises a MatchError instead of returning an error when it cannot create
  # the directory for a file it extracts (for example {:error, :eacces}, or {:error, :eexist} on
  # Windows when a path component is a file). Earlier OTP versions return the error.
  defp erl_tar_extract(archive, options) do
    :erl_tar.extract(archive, options)
  rescue
    error in MatchError -> {:error, error.term}
  end

  # Validates every entry name and returns `{relative_path, raw_name}` for the regular files.
  # Any unsafe name rejects the whole artifact, and so does a name that appears more than once
  # (unless every entry for it is a directory): a regular file paired with a link of the same name
  # would otherwise both be picked up when extracting by name.
  defp select_regular_files(entries, artifact_name) do
    entries
    |> Enum.reduce_while({:ok, [], %{}}, fn {raw_name, type}, {:ok, regular_files, seen} ->
      case safe_relative_path(raw_name) do
        # A directory entry for the archive root itself, such as "./"
        :root when type == :directory ->
          {:cont, {:ok, regular_files, seen}}

        {:ok, relative_path} when not is_map_key(seen, relative_path) ->
          regular_files = add_if_regular(regular_files, relative_path, raw_name, type, artifact_name)
          {:cont, {:ok, regular_files, Map.put(seen, relative_path, type)}}

        {:ok, relative_path} when type == :directory and :erlang.map_get(relative_path, seen) == :directory ->
          {:cont, {:ok, regular_files, seen}}

        {:ok, _relative_path} ->
          {:halt, {:error, "Refusing to extract artifact: it contains #{inspect(to_string(raw_name))} more than once"}}

        _unsafe ->
          {:halt,
           {:error, "Refusing to extract artifact: it contains an unsafe file path #{inspect(to_string(raw_name))}"}}
      end
    end)
    |> case do
      {:ok, regular_files, _seen} -> {:ok, Enum.reverse(regular_files)}
      error -> error
    end
  end

  defp add_if_regular(regular_files, relative_path, raw_name, :regular, _artifact_name) do
    [{relative_path, raw_name} | regular_files]
  end

  defp add_if_regular(regular_files, _relative_path, _raw_name, :directory, _artifact_name), do: regular_files

  defp add_if_regular(regular_files, relative_path, _raw_name, type, artifact_name) do
    Logger.debug("Skipping #{relative_path} in #{artifact_name}: it is a #{type}, and only regular files are extracted")
    regular_files
  end

  # erl_tar and zip create the extraction directory as needed. install_file/3 checks that each
  # file really is a regular file before moving it, independently of how the OTP version in use
  # extracts archives.
  defp extracted_paths(regular_files, extract_dir) do
    Enum.map(regular_files, fn {relative_path, _raw_name} -> {relative_path, Path.join(extract_dir, relative_path)} end)
  end

  defp corrupt_archive_error(artifact_name) do
    {:error, "Failed to extract #{artifact_name}: the archive is corrupt or not in the expected format"}
  end

  # Only allow plain relative paths that contain no `..` segments. This is deliberately
  # stricter than "resolves to somewhere inside output_dir" so that the rule is easy to
  # reason about and does not depend on what already exists on disk.
  # `.` segments (as in `./bin/tool`, which `tar -C dir .` produces) are harmless and dropped.
  # Returns :root for names that refer to the archive root itself, such as "." or "./".
  defp safe_relative_path(name) do
    name = to_string(name)
    segments = name |> Path.split() |> Enum.reject(&(&1 == "."))

    cond do
      name == "" -> :error
      String.contains?(name, <<0>>) -> :error
      Path.type(name) != :relative -> :error
      ".." in segments -> :error
      segments == [] -> :root
      true -> {:ok, Path.join(segments)}
    end
  end

  # Archive permissions are dropped by setting the permissions explicitly before the rename: the
  # permissions of the file being replaced if there is one, otherwise those of a new file
  defp install_file(source_path, path, default_mode) do
    with {:ok, %File.Stat{type: :regular}} <- File.lstat(source_path),
         :ok <- File.chmod(source_path, mode_for(path, default_mode)),
         :ok <- File.rename(source_path, path) do
      :ok
    else
      {:ok, %File.Stat{type: type}} -> {:error, {:not_a_regular_file, type}}
      error -> error
    end
  end

  # Replaced files keep their permissions (e.g. an executable bit that a previous
  # post_write_hook/1 set). Only the rwx bits are kept so that setuid/setgid bits never carry
  # over to new contents.
  defp mode_for(path, default_mode) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} -> Bitwise.band(mode, 0o777)
      _ -> default_mode
    end
  end

  # The permissions a newly created file gets in this directory, which depend on the umask.
  # Erlang cannot read the umask directly, so create a file and look.
  defp default_file_mode(dir) do
    probe = temp_path(Path.join(dir, "probe"))

    try do
      with :ok <- File.write(probe, "", [:exclusive]),
           {:ok, %File.Stat{mode: mode}} <- File.stat(probe) do
        Bitwise.band(mode, 0o777)
      else
        _ -> 0o644
      end
    after
      _ = File.rm(probe)
    end
  end

  defp random_suffix do
    8
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end
end
