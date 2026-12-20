defmodule Mix.Tasks.OctoFetch.DownloadTest do
  # Mix.shell/1 is global, so these tests cannot run concurrently
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Mix.Tasks.OctoFetch.Download

  defmodule Litestream do
    use OctoFetch,
      latest_version: "0.3.9",
      github_repo: "benbjohnson/litestream",
      download_versions: %{
        "0.3.9" => [
          {:linux, :amd64, "806e1cca4a2a105a36f219a4c212a220569d50a8f13f45f38ebe49e6699ab99f"},
          {:darwin, :amd64, "74599a34dc440c19544f533be2ef14cd4378ec1969b9b4fcfd24158946541869"}
        ],
        "0.3.8" => [
          {:linux, :amd64, "530723d95a51ee180e29b8eba9fee8ddafc80a01cab7965290fb6d6fc31381b3"}
        ],
        "0.3.10" => [
          {:linux, :arm64, String.duplicate("b", 64)}
        ]
      }

    @impl true
    def download_name(version, :darwin, _arch), do: "litestream-v#{version}-darwin-amd64.zip"
    def download_name(version, :linux, arch), do: "litestream-v#{version}-linux-#{arch}.tar.gz"
  end

  defmodule AlreadyPresent do
    # Every platform, so that the default (current) platform is always supported
    @all_platforms for os <- [:linux, :darwin, :freebsd, :windows],
                       arch <- [:amd64, :arm64],
                       do: {os, arch, String.duplicate("a", 64)}

    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{"1.0.0" => @all_platforms}

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"

    @impl true
    def pre_download_hook(_artifact_name, _output_dir), do: :skip
  end

  defmodule AlreadyPresentWithPath do
    use OctoFetch,
      latest_version: "1.0.0",
      github_repo: "example/tool",
      download_versions: %{"1.0.0" => [{:linux, :arm64, String.duplicate("a", 64)}]}

    @impl true
    def download_name(_version, _os, _arch), do: "tool.tar.gz"

    @impl true
    def pre_download_hook(_artifact_name, output_dir), do: {:skip, Path.join(output_dir, "tool")}
  end

  defmodule DateVersioned do
    use OctoFetch,
      latest_version: "2026-11-02",
      github_repo: "example/tool",
      download_versions: %{
        "2026-11-02" => [{:linux, :amd64, String.duplicate("a", 64)}],
        "2026-12-01" => [{:linux, :amd64, String.duplicate("b", 64)}],
        "2025-06-30" => [{:linux, :amd64, String.duplicate("c", 64)}]
      }

    @impl true
    def download_name(version, _os, _arch), do: "tool-#{version}.tar.gz"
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
    test "requires exactly one downloader module" do
      assert_raise Mix.Error, ~r/Expected exactly one downloader module/, fn -> Download.run(["--output", "out"]) end

      assert_raise Mix.Error, ~r/Expected exactly one downloader module/, fn ->
        Download.run(["One", "Two", "--output", "out"])
      end
    end

    test "requires --output unless --list is given" do
      assert_raise Mix.Error, ~r/The --output option is required/, fn -> Download.run([inspect(Litestream)]) end
    end

    test "rejects unknown options" do
      assert_raise Mix.Error, ~r/Invalid option\(s\): --platform/, fn ->
        Download.run([inspect(Litestream), "--output", "out", "--platform", "linux"])
      end
    end

    test "rejects modules that do not exist or are not OctoFetch downloaders" do
      assert_raise Mix.Error, ~r/Could not find the module Does.Not.Exist/, fn ->
        Download.run(["Does.Not.Exist", "--list"])
      end

      assert_raise Mix.Error, ~r/String is not an OctoFetch downloader/, fn -> Download.run(["String", "--list"]) end
    end
  end

  test "--list prints the supported versions and platforms, newest first" do
    Download.run([inspect(Litestream), "--list"])

    assert_received {:mix_shell, :info, ["Mix.Tasks.OctoFetch.DownloadTest.Litestream supports:"]}
    assert_received {:mix_shell, :info, ["  0.3.10: linux/arm64"]}
    assert_received {:mix_shell, :info, ["  0.3.9 (default): linux/amd64, darwin/amd64"]}
    assert_received {:mix_shell, :info, ["  0.3.8: linux/amd64"]}
  end

  test "--list orders versions that are not SemVer as strings, newest first" do
    Download.run([inspect(DateVersioned), "--list"])

    assert_received {:mix_shell, :info, [_header]}
    assert_received {:mix_shell, :info, ["  2026-12-01: linux/amd64"]}
    assert_received {:mix_shell, :info, ["  2026-11-02 (default): linux/amd64"]}
    assert_received {:mix_shell, :info, ["  2025-06-30: linux/amd64"]}
  end

  describe "choosing what to download" do
    @describetag :tmp_dir

    test "rejects versions the downloader does not pin", %{tmp_dir: tmp_dir} do
      assert_raise Mix.Error, ~r/does not support version 9.9.9. Supported versions: 0.3.10, 0.3.9, 0.3.8/, fn ->
        Download.run([inspect(Litestream), "--output", tmp_dir, "--version", "9.9.9"])
      end
    end

    test "rejects platforms the version has no download for, without creating atoms", %{tmp_dir: tmp_dir} do
      message = ~r"has no 0.3.9 download for plan9/sparc. Available platforms: linux/amd64, darwin/amd64"

      assert_raise Mix.Error, message, fn ->
        Download.run([inspect(Litestream), "-o", tmp_dir, "--version", "0.3.9", "--os", "plan9", "--arch", "sparc"])
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom("plan9") end
    end

    test "defaults to the downloader's default version and the current platform", %{tmp_dir: tmp_dir} do
      {:ok, os} = OctoFetch.Platform.current_os()
      {:ok, arch} = OctoFetch.Platform.current_architecture()

      Download.run([inspect(AlreadyPresent), "--output", tmp_dir])

      assert_received {:mix_shell, :info, [message]}
      assert message == "Skipped #{inspect(AlreadyPresent)} 1.0.0 #{os}/#{arch}: it is already present in #{tmp_dir}"
    end

    test "creates the output directory and reports skip metadata", %{tmp_dir: tmp_dir} do
      output_dir = Path.join(tmp_dir, "priv/bin")

      Download.run([inspect(AlreadyPresentWithPath), "-o", output_dir, "--os", "linux", "--arch", "arm64"])

      assert File.dir?(output_dir)
      assert_received {:mix_shell, :info, [message]}
      assert message =~ "Skipped #{inspect(AlreadyPresentWithPath)} 1.0.0 linux/arm64"
      assert message =~ inspect(Path.join(output_dir, "tool"))
    end

    test "exits with an error when the download fails", %{tmp_dir: tmp_dir} do
      capture_log(fn ->
        assert_raise Mix.Error, ~r"Failed to download .*PlainHttp 1.0.0 linux/amd64: Refusing to download", fn ->
          Download.run([inspect(PlainHttp), "--output", tmp_dir, "--os", "linux", "--arch", "amd64"])
        end
      end)
    end
  end

  describe "downloading from GitHub" do
    @describetag :network
    @describetag :tmp_dir

    test "downloads, verifies and extracts the artifact", %{tmp_dir: tmp_dir} do
      output_dir = Path.join(tmp_dir, "bin")

      capture_log(fn ->
        Download.run([
          inspect(Litestream),
          "--output",
          output_dir,
          "--version",
          "0.3.8",
          "--os",
          "linux",
          "--arch",
          "amd64"
        ])
      end)

      assert_received {:mix_shell, :info, ["Downloaded Mix.Tasks.OctoFetch.DownloadTest.Litestream 0.3.8 linux/amd64:"]}
      binary = Path.join(output_dir, "litestream")
      assert_received {:mix_shell, :info, ["  " <> ^binary]}
      assert File.regular?(binary)
    end

    test "exits with an error when files could not be written", %{tmp_dir: tmp_dir} do
      # A directory where the binary should go makes the write fail
      File.mkdir_p!(Path.join(tmp_dir, "litestream"))

      capture_log(fn ->
        assert_raise Mix.Error, ~r"0.3.9 linux/amd64 but could not write: .*litestream", fn ->
          Download.run([inspect(Litestream), "--output", tmp_dir, "--os", "linux", "--arch", "amd64"])
        end
      end)
    end
  end
end
