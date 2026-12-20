defmodule OctoFetch.Archive do
  @moduledoc false

  # Internal helpers for turning a verified download into files on disk. Everything in here
  # assumes the artifact checksum has already been verified, but still treats archive entry
  # names as untrusted input since a pinned checksum only proves that the archive is the one
  # the downloader author reviewed, not that every entry in it is safe to write.

  require Logger

  @type file_entry() :: {relative_path :: String.t(), contents :: binary()}

  @doc """
  Returns the files contained in the artifact. `.zip` and `.tar.gz`/`.tgz` artifacts are
  extracted in memory, anything else is returned as a single file named after the artifact.
  """
  @spec extract(artifact_contents :: binary(), artifact_name :: String.t()) ::
          {:ok, [{String.t() | charlist(), binary()}]} | {:error, String.t()}
  def extract(artifact_contents, artifact_name) do
    cond do
      String.ends_with?(artifact_name, ".zip") ->
        # :zip.extract/2 silently rewrites unsafe names (e.g. `../x` becomes `x`), so look at the
        # raw names first in order to reject hostile archives the same way as tarballs.
        with :ok <- check_zip_entry_names(artifact_contents, artifact_name) do
          artifact_contents
          |> :zip.extract([:memory])
          |> normalize_extract_result(artifact_name)
        end

      String.ends_with?(artifact_name, [".tar.gz", ".tgz"]) ->
        {:binary, artifact_contents}
        |> :erl_tar.extract([:memory, :compressed])
        |> normalize_extract_result(artifact_name)

      true ->
        {:ok, [{artifact_name, artifact_contents}]}
    end
  end

  @doc """
  Validates that every entry name is a relative path that stays inside the output directory.
  If any entry is unsafe the whole artifact is rejected and nothing is written.
  """
  @spec validate_entries([{String.t() | charlist(), binary()}]) :: {:ok, [file_entry()]} | {:error, String.t()}
  def validate_entries(entries) do
    entries
    |> Enum.reduce_while({:ok, []}, fn {name, contents}, {:ok, acc} ->
      case safe_relative_path(name) do
        {:ok, relative_path} ->
          {:cont, {:ok, [{relative_path, contents} | acc]}}

        :error ->
          {:halt, {:error, "Refusing to extract artifact: it contains an unsafe file path #{inspect(to_string(name))}"}}
      end
    end)
    |> case do
      {:ok, validated} -> {:ok, Enum.reverse(validated)}
      error -> error
    end
  end

  @doc """
  Writes the provided files under `output_dir`. Each file is written to a temporary file in
  the destination directory and then renamed into place, so a crash part way through never
  leaves a truncated binary behind under its final name.
  """
  @spec write_files([file_entry()], output_dir :: String.t(), post_write_hook :: (String.t() -> any())) ::
          {successful_files :: [String.t()], failed_files :: [String.t()]}
  def write_files(files, output_dir, post_write_hook) do
    Enum.reduce(files, {[], []}, fn {relative_path, file_contents}, {successful_acc, failed_acc} ->
      file_write_path = Path.join(output_dir, relative_path)
      file_write_dir = Path.dirname(file_write_path)

      with {:make_directory, :ok} <- {:make_directory, File.mkdir_p(file_write_dir)},
           {:write_file, :ok} <- {:write_file, write_file_atomically(file_write_path, file_contents)} do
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

  defp check_zip_entry_names(artifact_contents, artifact_name) do
    case :zip.list_dir(artifact_contents) do
      {:ok, entries} ->
        entries
        |> Enum.filter(&(elem(&1, 0) == :zip_file))
        |> Enum.map(&{elem(&1, 1), <<>>})
        |> validate_entries()
        |> case do
          {:ok, _} -> :ok
          error -> error
        end

      # Not just {:error, reason}: some OTP versions return a bare :error for non-zip data
      _error ->
        {:error, "Failed to extract #{artifact_name}: the archive is corrupt or not in the expected format"}
    end
  end

  defp normalize_extract_result({:ok, entries}, _artifact_name), do: {:ok, entries}

  defp normalize_extract_result({:error, {:EXIT, _}}, artifact_name) do
    {:error, "Failed to extract #{artifact_name}: the archive is corrupt or not in the expected format"}
  end

  defp normalize_extract_result({:error, reason}, artifact_name) do
    {:error, "Failed to extract #{artifact_name}: #{inspect(reason)}"}
  end

  # Only allow plain relative paths that contain no `..` segments. This is deliberately
  # stricter than "resolves to somewhere inside output_dir" so that the rule is easy to
  # reason about and does not depend on what already exists on disk.
  # `.` segments (as in `./bin/tool`, which `tar -C dir .` produces) are harmless and dropped.
  defp safe_relative_path(name) do
    name = to_string(name)
    segments = name |> Path.split() |> Enum.reject(&(&1 == "."))

    cond do
      String.contains?(name, <<0>>) -> :error
      Path.type(name) != :relative -> :error
      segments == [] -> :error
      ".." in segments -> :error
      true -> {:ok, Path.join(segments)}
    end
  end

  defp write_file_atomically(path, contents) do
    # The temporary file name deliberately does not contain the target file name. Downloaders
    # commonly detect a finished download by matching file names in the output directory (e.g. in
    # pre_download_hook/2), and a temporary file left behind by a crash must never look like one.
    tmp_path = temp_path(path)

    # File.rename/2 replaces an existing file on every platform, including Windows where the
    # BEAM emulates the POSIX semantics
    with :ok <- File.write(tmp_path, contents, [:exclusive]),
         :ok <- copy_existing_permissions(path, tmp_path),
         :ok <- File.rename(tmp_path, path) do
      :ok
    else
      error ->
        _ = File.rm(tmp_path)
        error
    end
  end

  @doc false
  def temp_path(path) do
    Path.join(Path.dirname(path), ".octo_fetch-#{random_suffix()}.tmp")
  end

  # Overwriting a file in place keeps its permissions (e.g. an executable bit that a previous
  # post_write_hook/1 set), so carry them over to the replacement file. Only the rwx bits are
  # copied so that setuid/setgid bits never carry over to new contents.
  defp copy_existing_permissions(path, tmp_path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} -> File.chmod(tmp_path, Bitwise.band(mode, 0o777))
      _ -> :ok
    end
  end

  defp random_suffix do
    8
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end
end
