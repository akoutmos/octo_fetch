defmodule Mix.OctoFetch do
  @moduledoc false

  # Helpers shared by the octo_fetch Mix tasks

  @doc """
  Compiles the project and returns the downloader module with the given name, raising a
  `Mix.Error` if it does not exist or is not an OctoFetch downloader.
  """
  @spec load_downloader!(String.t()) :: module()
  def load_downloader!(downloader_name) do
    # Compile the project (and load its configuration) so that the downloader module exists
    Mix.Task.run("app.config")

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

  @doc """
  Formats a `{os, arch, sha}` build or an `{os, arch}` platform as `os/arch`.
  """
  @spec platform_name(tuple()) :: String.t()
  def platform_name({os, arch, _sha}), do: "#{os}/#{arch}"
  def platform_name({os, arch}), do: "#{os}/#{arch}"

  @doc """
  Sorts versions newest first. Versions that parse as SemVer are compared as such, anything
  else falls back to plain string ordering.
  """
  @spec sort_versions([String.t()]) :: [String.t()]
  def sort_versions(versions), do: Enum.sort(versions, &version_newer_or_equal?/2)

  defp version_newer_or_equal?(left, right) do
    case {Version.parse(left), Version.parse(right)} do
      {{:ok, left_version}, {:ok, right_version}} -> Version.compare(left_version, right_version) != :lt
      _ -> left >= right
    end
  end

  defp octo_fetch_downloader?(downloader) do
    behaviours = downloader.module_info(:attributes) |> Keyword.get_values(:behaviour) |> List.flatten()
    OctoFetch.Downloader in behaviours and function_exported?(downloader, :init_opts, 0)
  end
end
