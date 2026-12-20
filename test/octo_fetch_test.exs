defmodule OctoFetchTest do
  use ExUnit.Case

  import ExUnit.CaptureLog

  defmodule Litestream.Fetcher do
    use OctoFetch,
      latest_version: "0.3.9",
      github_repo: "benbjohnson/litestream",
      download_versions: %{
        "0.3.9" => [
          {:linux, :amd64, "806e1cca4a2a105a36f219a4c212a220569d50a8f13f45f38ebe49e6699ab99f"},
          {:darwin, :amd64, "74599a34dc440c19544f533be2ef14cd4378ec1969b9b4fcfd24158946541869"},
          {:darwin, :arm64, "74599a34dc440c19544f533be2ef14cd4378ec1969b9b4fcfd24158946541869"}
        ],
        "0.3.8" => [
          {:linux, :amd64, "530723d95a51ee180e29b8eba9fee8ddafc80a01cab7965290fb6d6fc31381b3"}
        ]
      }

    @impl true
    def download_name(version, :darwin, _arch), do: "litestream-v#{version}-darwin-amd64.zip"
    def download_name(version, :linux, arch), do: "litestream-v#{version}-linux-#{arch}.tar.gz"
  end

  defmodule UppercaseSha.Fetcher do
    use OctoFetch,
      latest_version: "0.3.9",
      github_repo: "benbjohnson/litestream",
      download_versions: %{
        "0.3.9" => [
          {:linux, :amd64, "806E1CCA4A2A105A36F219A4C212A220569D50A8F13F45F38EBE49E6699AB99F"}
        ]
      }

    @impl true
    def download_name(version, :linux, arch), do: "litestream-v#{version}-linux-#{arch}.tar.gz"
  end

  defmodule WrongSha.Fetcher do
    use OctoFetch,
      latest_version: "0.3.9",
      github_repo: "benbjohnson/litestream",
      download_versions: %{
        "0.3.9" => [
          {:linux, :amd64, "0000000000000000000000000000000000000000000000000000000000000000"}
        ]
      }

    @impl true
    def download_name(version, :linux, arch), do: "litestream-v#{version}-linux-#{arch}.tar.gz"
  end

  defmodule PlainHttp.Fetcher do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{
        "1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]
      }

    @impl true
    def base_url(_github_repo, version), do: "http://downloads.example.com/#{version}/"

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"
  end

  defmodule BadHook.Fetcher do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{
        "1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]
      }

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"

    @impl true
    def pre_download_hook(_artifact_name, _output_dir), do: :ok
  end

  defmodule SkipHook.Fetcher do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{
        "1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]
      }

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"

    @impl true
    def pre_download_hook(artifact_name, output_dir), do: {:skip, Path.join(output_dir, artifact_name)}
  end

  defmodule SkipAtomHook.Fetcher do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{
        "1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]
      }

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"

    @impl true
    def pre_download_hook(_artifact_name, _output_dir), do: :skip
  end

  defmodule BadName.Fetcher do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{
        "1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]
      }

    @impl true
    def download_name(_version, _os, _arch), do: nil
  end

  @linux_amd64 [override_operating_system: :linux, override_architecture: :amd64]
  @valid_sha String.duplicate("a", 64)

  describe "downloading from GitHub" do
    @describetag :network

    test "Should download all of the specified versions" do
      OctoFetch.Test.test_all_supported_downloads(Litestream.Fetcher)
    end

    @tag skip: match?({:win32, _}, :os.type()) && "Litestream 0.3.9 has no Windows build"
    test "Should download the specified version on the current platform" do
      OctoFetch.Test.test_version_for_current_platform(Litestream.Fetcher, "0.3.9")
    end

    @tag :tmp_dir
    test "Should return an :ok tuple with the archive files", %{tmp_dir: tmp_dir} do
      expected_output = Path.join(tmp_dir, "litestream")
      assert {:ok, [^expected_output], []} = Litestream.Fetcher.download(tmp_dir, @linux_amd64)
    end

    @tag :tmp_dir
    test "Should accept upper case SHA256 checksums", %{tmp_dir: tmp_dir} do
      assert {:ok, [_], []} = UppercaseSha.Fetcher.download(tmp_dir, @linux_amd64)
    end

    @tag :tmp_dir
    test "Should not write anything if the checksum does not match", %{tmp_dir: tmp_dir} do
      capture_log(fn ->
        assert {:error, "Invalid SHA256 value computed for" <> _} = WrongSha.Fetcher.download(tmp_dir, @linux_amd64)
      end)

      assert File.ls!(tmp_dir) == []
    end
  end

  test "Should return an error if an invalid version is provided" do
    capture_log(fn ->
      assert {:error, "invalid is not a supported version"} =
               Litestream.Fetcher.download(".", override_version: "invalid")
    end) =~ "invalid is not a supported version"
  end

  test "Should return an error for non-string versions instead of crashing" do
    capture_log(fn ->
      assert {:error, "{:not, :a_version} is not a supported version"} =
               Litestream.Fetcher.download(".", override_version: {:not, :a_version})
    end)
  end

  test "Should return an error if an invalid output directory is provided" do
    capture_log(fn ->
      assert {:error, "Output directory ./this/dir/does/not/exist does not exist"} =
               Litestream.Fetcher.download("./this/dir/does/not/exist")
    end) =~ "Output directory ./this/dir/does/not/exist does not exist"
  end

  @tag :tmp_dir
  test "Should return an error if the output directory is a file", %{tmp_dir: tmp_dir} do
    file = Path.join(tmp_dir, "not_a_dir")
    File.write!(file, "")

    capture_log(fn ->
      assert {:error, "Output directory " <> _} = Litestream.Fetcher.download(file)
    end)
  end

  test "Should return an error if an invalid architecture is provided" do
    capture_log(fn ->
      assert {:error, "Your platform is not supported for the provided version" <> _} =
               Litestream.Fetcher.download(".", override_architecture: :bad_arch)
    end) =~ "Your platform is not supported for the provided version"
  end

  test "Should return an error if an invalid OS is provided" do
    capture_log(fn ->
      assert {:error, "Your platform is not supported for the provided version" <> _} =
               Litestream.Fetcher.download(".", override_operating_system: :bad_os)
    end) =~ "Your platform is not supported for the provided version"
  end

  describe "security" do
    test "Should refuse to download over plain HTTP" do
      capture_log(fn ->
        assert {:error, "Refusing to download http://downloads.example.com/1.0.0/tool.tar.gz" <> _} =
                 PlainHttp.Fetcher.download(".", @linux_amd64)
      end)
    end

    test "Should not allow the GitHub repo or checksums to be overridden at runtime" do
      assert_raise ArgumentError, ~r/can only be configured via `use OctoFetch`/, fn ->
        Litestream.Fetcher.download(".", github_repo: "attacker/litestream")
      end

      assert_raise ArgumentError, ~r/can only be configured via `use OctoFetch`/, fn ->
        Litestream.Fetcher.download(".", download_versions: %{"0.3.9" => []})
      end
    end

    test "Should reject checksums that are not SHA256 hex digests at compile time" do
      for bad_sha <- ["", "TODO", String.duplicate("a", 63), String.duplicate("g", 64)] do
        assert_raise ArgumentError, ~r/invalid OctoFetch configuration/, fn ->
          compile_downloader(github_repo: "example/tool", download_versions: %{"1.0.0" => [{:linux, :amd64, bad_sha}]})
        end
      end
    end

    test "Should reject malformed GitHub repos at compile time" do
      for bad_repo <- ["example", "example/tool/extra", "../example/tool", "../tool", "example/..", "example/tool?x=1"] do
        assert_raise ArgumentError, ~r/:github_repo must be in the form/, fn ->
          compile_downloader(
            github_repo: bad_repo,
            download_versions: %{"1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]}
          )
        end
      end
    end

    test "Should require :latest_version, :github_repo and :download_versions" do
      for missing <- [:latest_version, :github_repo, :download_versions] do
        opts =
          Keyword.delete(
            [latest_version: "1.0.0", github_repo: "example/tool", download_versions: %{}],
            missing
          )

        message = "#{inspect(missing)} is a required option when calling `use OctoFetch`"

        assert_raise ArgumentError, message, fn ->
          Code.compile_quoted(
            quote do
              defmodule unquote(Module.concat(__MODULE__, "Missing#{System.unique_integer([:positive])}")) do
                use OctoFetch, unquote(Macro.escape(opts))
              end
            end
          )
        end
      end
    end

    test "Should reject invalid configuration types" do
      invalid_configs = [
        {[github_repo: :not_a_string, download_versions: %{}], ":github_repo must be a string"},
        {[github_repo: "example/tool", download_versions: [], latest_version: 1], ":latest_version must be a string"},
        {[github_repo: "example/tool", download_versions: []], ":download_versions must be a map"},
        {[github_repo: "example/tool", download_versions: %{1 => []}], "invalid :download_versions entry for 1"},
        {[github_repo: "example/tool", download_versions: %{"1.0.0" => [{:linux, @valid_sha}]}],
         "invalid entry for version \"1.0.0\""}
      ]

      for {opts, expected_error} <- invalid_configs do
        capture_log(fn ->
          assert {:error, error} = OctoFetch.download(Litestream.Fetcher, ".", [override_version: "1.0.0"] ++ opts)
          assert error =~ expected_error
        end)
      end
    end

    test "Should validate configuration passed directly to OctoFetch.download/3" do
      capture_log(fn ->
        assert {:error, "invalid entry for version \"1.0.0\"" <> _} =
                 OctoFetch.download(
                   Litestream.Fetcher,
                   ".",
                   github_repo: "example/tool",
                   download_versions: %{"1.0.0" => [{:linux, :amd64, "not-a-sha"}]},
                   override_version: "1.0.0"
                 )
      end)
    end
  end

  describe "pre_download_hook/2" do
    test "Should return an error when the hook returns an unexpected value" do
      capture_log(fn ->
        assert {:error, "OctoFetchTest.BadHook.Fetcher.pre_download_hook/2 must return" <> _} =
                 BadHook.Fetcher.download(".", @linux_amd64)
      end)
    end

    test "Should pass through skip tuples" do
      assert {:skip, "./tool.tar.gz"} = SkipHook.Fetcher.download(".", @linux_amd64)
    end

    test "Should pass through :skip" do
      assert :skip = SkipAtomHook.Fetcher.download(".", @linux_amd64)
    end
  end

  test "Should return an error when download_name/3 does not return a string" do
    capture_log(fn ->
      assert {:error, "OctoFetchTest.BadName.Fetcher.download_name/3 must return a non-empty string, got: nil"} =
               BadName.Fetcher.download(".", @linux_amd64)
    end)
  end

  defp compile_downloader(opts) do
    module = Module.concat(__MODULE__, "Dynamic#{System.unique_integer([:positive])}")
    opts = Keyword.put(opts, :latest_version, "1.0.0")

    Code.compile_quoted(
      quote do
        defmodule unquote(module) do
          use OctoFetch, unquote(Macro.escape(opts))

          @impl true
          def download_name(_version, _os, _arch), do: "tool.tar.gz"
        end
      end
    )
  end
end
