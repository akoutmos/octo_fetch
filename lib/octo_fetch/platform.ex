defmodule OctoFetch.Platform do
  @moduledoc false

  # Platform detection. The pure `os/1` and `architecture/3` functions hold all of the logic so
  # that every OS/architecture combination can be tested from any machine, while
  # `current_os/0` and `current_architecture/0` only gather what the running BEAM reports.

  @issue_url "https://github.com/akoutmos/octo_fetch"

  @spec current_os() :: {:ok, OctoFetch.Downloader.os()} | {:error, String.t()}
  def current_os do
    os(:os.type())
  end

  @spec current_architecture() :: {:ok, OctoFetch.Downloader.arch()} | {:error, String.t()}
  def current_architecture do
    architecture(:os.type(), :erlang.system_info(:system_architecture), :erlang.system_info(:wordsize) * 8)
  end

  @doc """
  Maps the value of `:os.type/0` to an OctoFetch operating system.
  """
  @spec os({atom(), atom()}) :: {:ok, OctoFetch.Downloader.os()} | {:error, String.t()}
  def os({:win32, _}), do: {:ok, :windows}
  def os({:unix, :darwin}), do: {:ok, :darwin}
  def os({:unix, :linux}), do: {:ok, :linux}
  def os({:unix, :freebsd}), do: {:ok, :freebsd}

  def os(unknown_os) do
    {:error, "Open up an issue at #{@issue_url} as OS could not be derived for: os=#{inspect(unknown_os)}"}
  end

  @doc """
  Maps the values of `:os.type/0`, `:erlang.system_info(:system_architecture)` and the word size
  in bits to an OctoFetch architecture.
  """
  @spec architecture({atom(), atom()}, charlist() | String.t(), pos_integer()) ::
          {:ok, OctoFetch.Downloader.arch()} | {:error, String.t()}
  def architecture(os_type, system_architecture, wordsize) do
    [arch | _] = system_architecture |> to_string() |> String.split("-")

    case {os_type, arch, wordsize} do
      {{:win32, _}, _arch, 64} ->
        {:ok, :amd64}

      {_os, arch, 64} when arch in ~w(arm aarch64) ->
        {:ok, :arm64}

      {_os, arch, 64} when arch in ~w(amd64 x86_64) ->
        {:ok, :amd64}

      {os, arch, _wordsize} ->
        {:error,
         "Open up an issue at #{@issue_url} as architecture could not be derived for: " <>
           "os=#{inspect(os)}, arch=#{inspect(arch)}"}
    end
  end
end
