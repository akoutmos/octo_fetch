defmodule OctoFetch.Checksum do
  @moduledoc false

  # SHA256 helpers shared by downloads and `mix octo_fetch.checksums`. Files are hashed in chunks
  # so that large artifacts never have to be held in memory.

  @chunk_size 1_048_576

  @doc """
  Returns the lowercase hex encoded SHA256 checksum of the file at `path`.
  """
  @spec sha256_file(Path.t()) :: {:ok, String.t()} | {:error, String.t()}
  def sha256_file(path) do
    result =
      case File.open(path, [:read, :binary, :raw]) do
        {:ok, file} ->
          try do
            hash_chunks(file, :crypto.hash_init(:sha256))
          after
            File.close(file)
          end

        {:error, _reason} = error ->
          error
      end

    case result do
      {:ok, sha} -> {:ok, sha}
      {:error, reason} -> {:error, "Failed to read #{path}: #{inspect(reason)}"}
    end
  end

  @doc """
  Parses a checksums file published with a release. Both the `sha256sum` format
  (`<sha256>  <file name>`, where the name may be prefixed with `*`) and the reversed
  `<file name> <sha256>` format are supported. Returns a map of file names (without any
  directories) to lowercase checksums. Lines that contain no checksum are ignored.
  """
  @spec parse_checksums_file(String.t()) :: %{String.t() => String.t()}
  def parse_checksums_file(contents) do
    contents
    |> String.split(["\r\n", "\n"])
    |> Enum.flat_map(fn line ->
      line = String.trim(line)

      cond do
        match = Regex.run(~r/\A([0-9a-fA-F]{64})\s+\*?(.+)\z/, line) ->
          [_line, sha, file_name] = match
          [checksum_entry(sha, file_name)]

        match = Regex.run(~r/\A(.+?)\s+([0-9a-fA-F]{64})\z/, line) ->
          [_line, file_name, sha] = match
          [checksum_entry(sha, file_name)]

        true ->
          []
      end
    end)
    |> Map.new()
  end

  @doc """
  Compares downloaded artifacts (`{file_name, sha256}`) with the checksums parsed from a
  checksums file, returning a list of problems (empty when everything matches).
  """
  @spec compare([{String.t(), String.t()}], %{String.t() => String.t()}, String.t()) :: [String.t()]
  def compare(artifacts, published_checksums, checksums_file_name) do
    Enum.flat_map(artifacts, fn {file_name, sha} ->
      case Map.fetch(published_checksums, file_name) do
        {:ok, ^sha} -> []
        {:ok, published} -> ["#{file_name} has checksum #{sha}, but #{checksums_file_name} lists #{published}"]
        :error -> ["#{file_name} is not listed in #{checksums_file_name}"]
      end
    end)
  end

  defp checksum_entry(sha, file_name), do: {Path.basename(file_name), String.downcase(sha)}

  defp hash_chunks(file, hash) do
    case IO.binread(file, @chunk_size) do
      :eof -> {:ok, hash |> :crypto.hash_final() |> Base.encode16(case: :lower)}
      {:error, _reason} = error -> error
      chunk -> hash_chunks(file, :crypto.hash_update(hash, chunk))
    end
  end
end
