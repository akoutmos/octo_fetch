defmodule Mix.Tasks.OctoFetch.ChecksumsTest do
  # Mix.shell/1 is global, so these tests cannot run concurrently
  use ExUnit.Case, async: false

  alias Mix.Tasks.OctoFetch.Checksums

  defmodule Litestream do
    use OctoFetch,
      latest_version: "0.5.9",
      github_repo: "benbjohnson/litestream",
      download_versions: %{
        "0.5.9" => [
          {:linux, :arm64, "330e290f98ecf00ac3b8b2e2f038d81ada2712da86a9466d3187f02ded269821"},
          {:linux, :amd64, "e8612ef5424802723e8cfa2d07a182df60f9af71839b5ff5ef1e80dff38efbdd"}
        ]
      }

    @impl true
    def download_name(version, :linux, :amd64), do: "litestream-#{version}-linux-x86_64.tar.gz"
    def download_name(version, :linux, arch), do: "litestream-#{version}-linux-#{arch}.tar.gz"
  end

  defmodule NoDefaultPlatforms do
    use OctoFetch,
      latest_version: "2.0.0",
      github_repo: "example/tool",
      download_versions: %{"1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]}

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"
  end

  defmodule Misbehaving do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{"1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]}

    @impl true
    def download_name(_version, :linux, :amd64), do: nil
    # The type checker cannot see the value, so this compiles without warnings
    def download_name(_version, :linux, :arm64), do: helper(Application.get_env(:octo_fetch, :unset, :unexpected))

    defp helper(:expected), do: "tool.tar.gz"
  end

  defmodule PlainHttp do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{"1.0.0" => [{:linux, :amd64, String.duplicate("a", 64)}]}

    @impl true
    def base_url(_github_repo, _version), do: "http://downloads.example.com/"

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"
  end

  setup do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
  end

  describe "argument validation" do
    test "requires a downloader module and a version" do
      for args <- [[], [inspect(Litestream)], [inspect(Litestream), "0.5.9", "extra"]] do
        assert_raise Mix.Error, ~r/Expected a downloader module and a version/, fn -> Checksums.run(args) end
      end
    end

    test "rejects unknown options and modules that are not downloaders" do
      assert_raise Mix.Error, ~r/Invalid option\(s\): --os/, fn ->
        Checksums.run([inspect(Litestream), "0.5.10", "--os", "linux"])
      end

      assert_raise Mix.Error, ~r/String is not an OctoFetch downloader/, fn -> Checksums.run(["String", "1.0.0"]) end
    end

    test "rejects platforms that are not os/arch pairs of known atoms" do
      unknown = "unknown_os_#{System.unique_integer([:positive])}"

      for platform <- ["linux", "linux/", "/amd64", "linux/amd64/extra", "#{unknown}/amd64"] do
        assert_raise Mix.Error, ~r/Invalid --platform/, fn ->
          Checksums.run([inspect(Litestream), "0.5.10", "--platform", platform])
        end
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(unknown) end
    end

    test "needs --platform when the default version pins no platforms" do
      assert_raise Mix.Error, ~r/pins no platforms for its default version. Use --platform/, fn ->
        Checksums.run([inspect(NoDefaultPlatforms), "2.0.0"])
      end
    end
  end

  test "reports every artifact it cannot work out before downloading anything" do
    error =
      assert_raise Mix.Error, fn ->
        Checksums.run([
          inspect(Misbehaving),
          "1.0.0",
          "--platform",
          "linux/amd64",
          "--platform",
          "darwin/amd64"
        ])
      end

    assert error.message =~ "Could not work out what to download"
    assert error.message =~ "linux/amd64: #{inspect(Misbehaving)}.download_name/3 returned nil"
    assert error.message =~ "darwin/amd64: #{inspect(Misbehaving)}.download_name/3 does not handle this platform"
    refute_received {:mix_shell, :info, ["Downloaded " <> _]}
  end

  test "does not hide errors raised by other functions in download_name/3" do
    assert_raise FunctionClauseError, ~r/Misbehaving.helper\/1/, fn ->
      Checksums.run([inspect(Misbehaving), "1.0.0", "--platform", "linux/arm64"])
    end
  end

  test "refuses download URLs that are not HTTPS" do
    assert_raise Mix.Error, ~r"linux/amd64: Refusing to download http://downloads.example.com/tool.tar.gz", fn ->
      Checksums.run([inspect(PlainHttp), "1.0.0"])
    end
  end

  describe "downloading from GitHub" do
    @describetag :network

    test "prints the entry to pin, verified against the published checksums file" do
      Checksums.run([inspect(Litestream), "0.5.9", "--checksums-file", "checksums.txt"])

      assert_received {:mix_shell, :info, ["Downloaded litestream-0.5.9-linux-arm64.tar.gz"]}
      assert_received {:mix_shell, :info, ["Downloaded litestream-0.5.9-linux-x86_64.tar.gz"]}
      assert_received {:mix_shell, :info, [entry]}

      assert entry == """

             Checksums for Mix.Tasks.OctoFetch.ChecksumsTest.Litestream 0.5.9, verified against checksums.txt:

                 "0.5.9" => [
                   {:linux, :arm64, "330e290f98ecf00ac3b8b2e2f038d81ada2712da86a9466d3187f02ded269821"},
                   {:linux, :amd64, "e8612ef5424802723e8cfa2d07a182df60f9af71839b5ff5ef1e80dff38efbdd"}
                 ]
             """

      refute_received {:mix_shell, :info, [_note]}
    end

    test "reminds you to cross-check the checksums without a checksums file" do
      Checksums.run([inspect(Litestream), "0.5.9", "--platform", "linux/amd64"])

      assert_received {:mix_shell, :info, ["Downloaded litestream-0.5.9-linux-x86_64.tar.gz"]}
      assert_received {:mix_shell, :info, [entry]}
      assert entry =~ ~s({:linux, :amd64, "e8612ef5424802723e8cfa2d07a182df60f9af71839b5ff5ef1e80dff38efbdd"})
      assert_received {:mix_shell, :info, [note]}
      assert note =~ "Compare them with the checksums the project publishes"
    end

    test "fails when an artifact cannot be downloaded" do
      assert_raise Mix.Error, ~r/Failed to download:\n  litestream-0.0.0-linux-x86_64.tar.gz: .*HTTP status 404/, fn ->
        Checksums.run([inspect(Litestream), "0.0.0", "--platform", "linux/amd64"])
      end
    end

    test "fails when the checksums file cannot be downloaded" do
      assert_raise Mix.Error, ~r/Could not get NO_SUCH_FILE: .*HTTP status 404/, fn ->
        Checksums.run([inspect(Litestream), "0.5.9", "--platform", "linux/amd64", "--checksums-file", "NO_SUCH_FILE"])
      end
    end

    test "fails when the downloads are not listed in the checksums file" do
      # A real release asset that contains no checksums at all
      checksums_file = "litestream-0.5.9-darwin-arm64.tar.gz.sbom.json"

      assert_raise Mix.Error,
                   ~r/do not match #{checksums_file}:\n  litestream-0.5.9-linux-x86_64.tar.gz is not listed/,
                   fn ->
                     Checksums.run([
                       inspect(Litestream),
                       "0.5.9",
                       "--platform",
                       "linux/amd64",
                       "--checksums-file",
                       checksums_file
                     ])
                   end
    end
  end
end
