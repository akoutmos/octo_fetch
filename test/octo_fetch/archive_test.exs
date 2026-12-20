defmodule OctoFetch.ArchiveTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias OctoFetch.Archive

  @moduletag :tmp_dir

  @windows match?({:win32, _}, :os.type())

  describe "extract/3" do
    test "extracts nested files from a .tar.gz archive", %{tmp_dir: tmp_dir} do
      archive = build_tar_gz(tmp_dir, [{"bin/tool", "binary"}, {"./LICENSE", "license"}])
      extract_dir = Path.join(tmp_dir, "extracted")

      assert {:ok, files} = Archive.extract(archive, "tool.tar.gz", extract_dir)
      assert files == [{"bin/tool", Path.join(extract_dir, "bin/tool")}, {"LICENSE", Path.join(extract_dir, "LICENSE")}]
      assert contents(files) == ["binary", "license"]
    end

    test "extracts .tgz archives", %{tmp_dir: tmp_dir} do
      archive = build_tar_gz(tmp_dir, [{"tool", "binary"}])

      assert {:ok, [{"tool", _source}] = files} = Archive.extract(archive, "tool.tgz", Path.join(tmp_dir, "out"))
      assert contents(files) == ["binary"]
    end

    test "extracts archives built from a directory, which contain a ./ entry", %{tmp_dir: tmp_dir} do
      # Like `tar -C dir -czf tool.tar.gz .`, which produces ./, ./bin/ and ./bin/tool entries.
      # erl_tar only writes directory entries for empty directories.
      empty_dir = Path.join(tmp_dir, "empty")
      File.mkdir_p!(empty_dir)

      archive = Path.join(tmp_dir, "tool.tar.gz")
      {:ok, tar} = :erl_tar.open(String.to_charlist(archive), [:write, :compressed])
      :ok = :erl_tar.add(tar, String.to_charlist(empty_dir), ~c".", [])
      :ok = :erl_tar.add(tar, String.to_charlist(empty_dir), ~c"./bin", [])
      :ok = :erl_tar.add(tar, "binary", ~c"./bin/tool", [])
      :ok = :erl_tar.close(tar)

      {:ok, table} = :erl_tar.table(String.to_charlist(archive), [:compressed, :verbose])

      assert [{_, :directory, _, _, _, _, _}, {_, :directory, _, _, _, _, _}, {~c"./bin/tool", :regular, _, _, _, _, _}] =
               table

      assert {:ok, [{"bin/tool", _source}] = files} = Archive.extract(archive, "tool.tar.gz", Path.join(tmp_dir, "out"))
      assert contents(files) == ["binary"]
    end

    test "extracts nested files from a .zip archive and skips directory entries", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "source")
      File.mkdir_p!(Path.join(source, "dir/empty"))
      File.write!(Path.join(source, "dir/tool"), "ok")
      File.write!(Path.join(source, "README"), "hi")

      archive = Path.join(tmp_dir, "tool.zip")
      {:ok, _} = :zip.create(String.to_charlist(archive), [~c"dir", ~c"README"], cwd: String.to_charlist(source))

      assert {:ok, files} = Archive.extract(archive, "tool.zip", Path.join(tmp_dir, "out"))
      assert files |> Enum.map(&elem(&1, 0)) |> Enum.sort() == ["README", "dir/tool"]
      assert files |> Enum.sort() |> contents() == ["hi", "ok"]
    end

    test "non-archive artifacts are returned as a single file", %{tmp_dir: tmp_dir} do
      artifact = Path.join(tmp_dir, "artifact")
      File.write!(artifact, "binary")

      assert {:ok, [{"tool-linux-amd64", ^artifact}]} = Archive.extract(artifact, "tool-linux-amd64", "unused")
    end

    test "rejects unsafe non-archive artifact names", %{tmp_dir: tmp_dir} do
      for name <- ["../tool", "", "tool\0.sh", "/usr/local/bin/tool", "."] do
        assert {:error, "Refusing to extract artifact: it contains an unsafe file path" <> _} =
                 Archive.extract(Path.join(tmp_dir, "artifact"), name, "unused")
      end
    end

    test "rejects tar entries that traverse out of the output directory", %{tmp_dir: tmp_dir} do
      for evil_name <- ["../escape", "nested/../../escape", "/etc/cron.d/evil"] do
        archive = build_tar_gz(tmp_dir, [{"good", "ok"}, {evil_name, "pwned"}])
        extract_dir = Path.join(tmp_dir, "out-#{System.unique_integer([:positive])}")

        assert {:error, "Refusing to extract artifact: it contains an unsafe file path" <> _} =
                 Archive.extract(archive, "tool.tar.gz", extract_dir)

        refute File.exists?(extract_dir)
      end
    end

    test "rejects zip entries that traverse out of the output directory", %{tmp_dir: tmp_dir} do
      # (:zip.create/3 refuses to write absolute names, so those are covered by the tar test)
      for evil_name <- [~c"../escape", ~c"nested/../../escape"] do
        archive = Path.join(tmp_dir, "tool-#{System.unique_integer([:positive])}.zip")
        {:ok, _} = :zip.create(String.to_charlist(archive), [{~c"dir/tool", "ok"}, {evil_name, "pwned"}])

        assert {:error, "Refusing to extract artifact: it contains an unsafe file path" <> _} =
                 Archive.extract(archive, "tool.zip", Path.join(tmp_dir, "out"))
      end
    end

    @tag skip: @windows && "Creating symlinks requires extra privileges on Windows"
    test "never creates symbolic links from an archive", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "source")
      File.mkdir_p!(source)
      File.write!(Path.join(source, "tool"), "binary")
      File.ln_s!("/etc/passwd", Path.join(source, "passwd"))

      archive = Path.join(tmp_dir, "tool.tar.gz")
      {:ok, tar} = :erl_tar.open(String.to_charlist(archive), [:write, :compressed])
      :ok = :erl_tar.add(tar, String.to_charlist(Path.join(source, "tool")), ~c"tool", [])
      :ok = :erl_tar.add(tar, String.to_charlist(Path.join(source, "passwd")), ~c"passwd", [])
      :ok = :erl_tar.close(tar)

      extract_dir = Path.join(tmp_dir, "out")

      log =
        capture_log([level: :debug], fn ->
          assert {:ok, [{"tool", _source}]} = Archive.extract(archive, "tool.tar.gz", extract_dir)
        end)

      assert log =~ "Skipping passwd in tool.tar.gz: it is a symlink, and only regular files are extracted"
      assert {:error, :enoent} = File.lstat(Path.join(extract_dir, "passwd"))
    end

    @tag skip: @windows && "Creating symlinks requires extra privileges on Windows"
    test "rejects archives that contain a name more than once", %{tmp_dir: tmp_dir} do
      # A link followed by a regular file of the same name would otherwise both be extracted
      source = Path.join(tmp_dir, "source")
      File.mkdir_p!(source)
      File.ln_s!("/etc/passwd", Path.join(source, "link"))

      archive = Path.join(tmp_dir, "tool.tar.gz")
      {:ok, tar} = :erl_tar.open(String.to_charlist(archive), [:write, :compressed])
      :ok = :erl_tar.add(tar, String.to_charlist(Path.join(source, "link")), ~c"tool", [])
      :ok = :erl_tar.add(tar, "pwned", ~c"./tool", [])
      :ok = :erl_tar.close(tar)

      extract_dir = Path.join(tmp_dir, "out")

      assert {:error, "Refusing to extract artifact: it contains \"./tool\" more than once"} =
               Archive.extract(archive, "tool.tar.gz", extract_dir)

      refute File.exists?(extract_dir)
    end

    test "rejects regular files that appear more than once", %{tmp_dir: tmp_dir} do
      archive = build_tar_gz(tmp_dir, [{"tool", "first"}, {"./tool", "second"}])
      extract_dir = Path.join(tmp_dir, "out")

      assert {:error, "Refusing to extract artifact: it contains \"./tool\" more than once"} =
               Archive.extract(archive, "tool.tar.gz", extract_dir)

      refute File.exists?(extract_dir)
    end

    test "allows the same directory to be listed more than once", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "source/bin")
      File.mkdir_p!(source)

      archive = Path.join(tmp_dir, "tool.tar.gz")
      {:ok, tar} = :erl_tar.open(String.to_charlist(archive), [:write, :compressed])
      :ok = :erl_tar.add(tar, String.to_charlist(source), ~c"bin", [])
      :ok = :erl_tar.add(tar, String.to_charlist(source), ~c"./bin", [])
      :ok = :erl_tar.add(tar, "binary", ~c"bin/tool", [])
      :ok = :erl_tar.close(tar)

      {:ok, table} = :erl_tar.table(String.to_charlist(archive), [:compressed, :verbose])
      assert Enum.count(table, &(elem(&1, 1) == :directory)) == 2

      assert {:ok, [{"bin/tool", _source}]} = Archive.extract(archive, "tool.tar.gz", Path.join(tmp_dir, "out"))
    end

    test "returns a string error for corrupt archives", %{tmp_dir: tmp_dir} do
      garbage = Path.join(tmp_dir, "garbage")
      File.write!(garbage, "not an archive")

      assert {:error, "Failed to extract tool.zip: the archive is corrupt" <> _} =
               Archive.extract(garbage, "tool.zip", Path.join(tmp_dir, "out"))

      assert {:error, "Failed to extract tool.tar.gz: " <> _} =
               Archive.extract(garbage, "tool.tar.gz", Path.join(tmp_dir, "out"))
    end

    test "returns a string error for zips with a valid directory but corrupt contents", %{tmp_dir: tmp_dir} do
      contents = 4096 |> :crypto.strong_rand_bytes() |> Base.encode64() |> String.duplicate(4)
      {:ok, {_name, archive}} = :zip.create(~c"tool.zip", [{~c"tool", contents}], [:memory])

      # Zero out part of the compressed data, leaving the central directory at the end intact
      <<header::binary-size(60), _data::binary-size(200), rest::binary>> = archive
      corrupt_archive = Path.join(tmp_dir, "corrupt.zip")
      File.write!(corrupt_archive, header <> :binary.copy(<<0>>, 200) <> rest)

      assert {:error, "Failed to extract tool.zip: the archive is corrupt or not in the expected format"} =
               Archive.extract(corrupt_archive, "tool.zip", Path.join(tmp_dir, "out"))
    end

    @tag skip: @windows && "Directory permissions cannot prevent writes on Windows"
    test "returns a string error when a directory cannot be created during extraction", %{tmp_dir: tmp_dir} do
      extract_dir = Path.join(tmp_dir, "read-only")
      File.mkdir_p!(extract_dir)
      File.chmod!(extract_dir, 0o555)
      on_exit(fn -> File.chmod(extract_dir, 0o755) end)

      # Permissions do not stop root, so there is nothing to test when running as root
      if File.mkdir(Path.join(extract_dir, "probe")) != :ok do
        tarball = build_tar_gz(tmp_dir, [{"bin/tool", "binary"}])

        # OTP 29's erl_tar raises here, earlier versions return the error
        assert {:error, "Failed to extract tool.tar.gz: " <> reason} =
                 Archive.extract(tarball, "tool.tar.gz", extract_dir)

        assert reason =~ "eacces"
      end
    end

    test "returns a string error when an archive cannot be extracted to disk", %{tmp_dir: tmp_dir} do
      # A regular file where the extraction directory should be
      blocked_dir = Path.join(tmp_dir, "blocked")
      File.write!(blocked_dir, "")

      tarball = build_tar_gz(tmp_dir, [{"tool", "binary"}])
      assert {:error, "Failed to extract tool.tar.gz: " <> _} = Archive.extract(tarball, "tool.tar.gz", blocked_dir)

      zip = Path.join(tmp_dir, "tool.zip")
      {:ok, _} = :zip.create(String.to_charlist(zip), [{~c"tool", "binary"}])
      assert {:error, "Failed to extract tool.zip: " <> reason} = Archive.extract(zip, "tool.zip", blocked_dir)

      # A disk problem is reported as such rather than as a corrupt archive
      refute reason =~ "corrupt"
    end
  end

  describe "write_files/3" do
    test "moves files into place, calls the hook and leaves nothing else behind", %{tmp_dir: tmp_dir} do
      output_dir = Path.join(tmp_dir, "output")
      File.mkdir_p!(output_dir)
      File.write!(Path.join(output_dir, "tool"), "old version")
      sources = sources(tmp_dir, [{"tool", "new version"}, {"share/doc.txt", "docs"}])
      test_pid = self()

      assert {successful, []} = Archive.write_files(sources, output_dir, &send(test_pid, {:post_write_hook, &1}))

      assert Enum.sort(successful) == Enum.sort([Path.join(output_dir, "tool"), Path.join(output_dir, "share/doc.txt")])
      assert File.read!(Path.join(output_dir, "tool")) == "new version"
      assert File.read!(Path.join(output_dir, "share/doc.txt")) == "docs"
      assert_received {:post_write_hook, _}
      assert_received {:post_write_hook, _}

      assert output_dir |> File.ls!() |> Enum.sort() == ["share", "tool"]
    end

    @tag skip: @windows && "POSIX permissions only"
    test "never keeps permissions from the archive, such as executable bits", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "source")
      File.mkdir_p!(source)
      File.write!(Path.join(source, "tool"), "binary")
      File.chmod!(Path.join(source, "tool"), 0o6755)

      archive = Path.join(tmp_dir, "tool.tar.gz")
      {:ok, tar} = :erl_tar.open(String.to_charlist(archive), [:write, :compressed])
      :ok = :erl_tar.add(tar, String.to_charlist(Path.join(source, "tool")), ~c"tool", [])
      :ok = :erl_tar.close(tar)

      output_dir = Path.join(tmp_dir, "output")
      File.mkdir_p!(output_dir)
      {:ok, files} = Archive.extract(archive, "tool.tar.gz", Path.join(tmp_dir, "extracted"))
      assert {[tool], []} = Archive.write_files(files, output_dir, fn _ -> :ok end)

      # The same permissions as any newly created file in that directory
      new_file = Path.join(output_dir, "new_file")
      File.write!(new_file, "")
      assert mode(tool) == mode(new_file)
      assert Bitwise.band(mode(tool), 0o7111) == 0
    end

    @tag skip: @windows && "POSIX permissions only"
    test "keeps the permissions of a file that is being replaced, without setuid or setgid bits", %{tmp_dir: tmp_dir} do
      output_dir = Path.join(tmp_dir, "output")
      File.mkdir_p!(output_dir)

      for {existing_mode, expected_mode} <- [{0o755, 0o755}, {0o6750, 0o750}] do
        tool = Path.join(output_dir, "tool")
        File.write!(tool, "old version")
        File.chmod!(tool, existing_mode)

        assert {[^tool], []} =
                 Archive.write_files(sources(tmp_dir, [{"tool", "new version"}]), output_dir, fn _ -> :ok end)

        assert File.read!(tool) == "new version"
        assert Bitwise.band(File.stat!(tool).mode, 0o7777) == expected_mode
      end
    end

    @tag skip: @windows && "Creating symlinks requires extra privileges on Windows"
    test "refuses to move anything but regular files into place", %{tmp_dir: tmp_dir} do
      output_dir = Path.join(tmp_dir, "output")
      File.mkdir_p!(output_dir)
      link = Path.join(tmp_dir, "link")
      File.ln_s!("/etc/passwd", link)

      log =
        capture_log(fn ->
          assert {[], [failed]} = Archive.write_files([{"tool", link}], output_dir, fn _ -> flunk("hook called") end)
          assert failed == Path.join(output_dir, "tool")
        end)

      assert log =~ "not_a_regular_file"
      refute File.exists?(Path.join(output_dir, "tool"))
    end

    test "reports files that could not be written", %{tmp_dir: tmp_dir} do
      output_dir = Path.join(tmp_dir, "output")
      File.mkdir_p!(output_dir)
      # A regular file where a directory is expected makes mkdir_p fail, and a directory where
      # a file should go makes the rename fail
      File.write!(Path.join(output_dir, "share"), "")
      File.mkdir_p!(Path.join(output_dir, "tool"))
      sources = sources(tmp_dir, [{"share/doc.txt", "docs"}, {"tool", "binary"}])

      log =
        capture_log(fn ->
          assert {[], failed} = Archive.write_files(sources, output_dir, fn _ -> flunk("hook called") end)
          assert Enum.sort(failed) == [Path.join(output_dir, "share/doc.txt"), Path.join(output_dir, "tool")]
        end)

      assert log =~ "Failed to create directory"
      assert log =~ "Failed to extract"
      assert output_dir |> File.ls!() |> Enum.sort() == ["share", "tool"]
    end

    test "handles an output directory that does not exist yet", %{tmp_dir: tmp_dir} do
      missing_dir = Path.join(tmp_dir, "missing")

      capture_log(fn ->
        assert {[], [_failed]} =
                 Archive.write_files([{"tool", Path.join(tmp_dir, "nope")}], missing_dir, fn _ -> :ok end)
      end)
    end
  end

  describe "create_staging_dir/1 and temp_path/1" do
    test "creates a private, hidden directory in the output directory", %{tmp_dir: tmp_dir} do
      assert {:ok, staging_dir} = Archive.create_staging_dir(tmp_dir)
      assert File.dir?(staging_dir)
      assert Path.dirname(staging_dir) == tmp_dir
      assert String.starts_with?(Path.basename(staging_dir), ".octo_fetch-")
    end

    test "returns an error when the output directory does not exist", %{tmp_dir: tmp_dir} do
      assert {:error, "Failed to create a temporary directory in " <> _} =
               Archive.create_staging_dir(Path.join(tmp_dir, "missing"))
    end

    test "temporary names never contain the name of the file being written", %{tmp_dir: tmp_dir} do
      # Downloaders detect finished downloads by file name, so anything left behind by a crash
      # must not match patterns such as ~r/grafana-agent-linux-amd64/
      path = Path.join(tmp_dir, "grafana-agent-linux-amd64")
      temp_path = Archive.temp_path(path)

      assert Path.dirname(temp_path) == tmp_dir
      assert String.starts_with?(Path.basename(temp_path), ".octo_fetch-")
      refute temp_path =~ "grafana-agent"
      refute temp_path == Archive.temp_path(path)
    end
  end

  defp build_tar_gz(tmp_dir, entries) do
    path = Path.join(tmp_dir, "archive-#{System.unique_integer([:positive])}.tar.gz")
    {:ok, tar} = :erl_tar.open(String.to_charlist(path), [:write, :compressed])

    Enum.each(entries, fn {name, contents} ->
      :ok = :erl_tar.add(tar, contents, String.to_charlist(name), [])
    end)

    :ok = :erl_tar.close(tar)
    path
  end

  # Source files as extract/3 would return them
  defp sources(tmp_dir, entries) do
    source_dir = Path.join(tmp_dir, "sources-#{System.unique_integer([:positive])}")

    Enum.map(entries, fn {relative_path, contents} ->
      source_path = Path.join(source_dir, relative_path)
      File.mkdir_p!(Path.dirname(source_path))
      File.write!(source_path, contents)
      {relative_path, source_path}
    end)
  end

  defp contents(files), do: Enum.map(files, fn {_relative_path, source_path} -> File.read!(source_path) end)

  defp mode(path), do: Bitwise.band(File.stat!(path).mode, 0o7777)
end
