defmodule OctoFetch.ArchiveTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias OctoFetch.Archive

  describe "extract/2 + validate_entries/1" do
    @tag :tmp_dir
    test "extracts nested files from a .tar.gz archive", %{tmp_dir: tmp_dir} do
      archive = build_tar_gz(tmp_dir, [{"bin/tool", "binary"}, {"./LICENSE", "license"}])

      assert {:ok, entries} = Archive.extract(archive, "tool.tar.gz")
      assert {:ok, [{"bin/tool", "binary"}, {"LICENSE", "license"}]} = Archive.validate_entries(entries)
    end

    @tag :tmp_dir
    test "extracts .tgz archives", %{tmp_dir: tmp_dir} do
      archive = build_tar_gz(tmp_dir, [{"tool", "binary"}])

      assert {:ok, entries} = Archive.extract(archive, "tool.tgz")
      assert {:ok, [{"tool", "binary"}]} = Archive.validate_entries(entries)
    end

    @tag :tmp_dir
    test "rejects tar entries that traverse out of the output directory", %{tmp_dir: tmp_dir} do
      for evil_name <- ["../escape", "nested/../../escape", "/etc/cron.d/evil"] do
        archive = build_tar_gz(tmp_dir, [{"good", "ok"}, {evil_name, "pwned"}])

        assert {:ok, entries} = Archive.extract(archive, "tool.tar.gz")

        assert {:error, "Refusing to extract artifact: it contains an unsafe file path" <> _} =
                 Archive.validate_entries(entries)
      end
    end

    test "extracts nested files from a .zip archive" do
      {:ok, {_name, archive}} = :zip.create(~c"tool.zip", [{~c"dir/tool", "ok"}, {~c"README", "hi"}], [:memory])

      assert {:ok, entries} = Archive.extract(archive, "tool.zip")
      assert {:ok, files} = Archive.validate_entries(entries)
      assert Enum.sort(files) == [{"README", "hi"}, {"dir/tool", "ok"}]
    end

    test "rejects zip entries that traverse out of the output directory" do
      # (:zip.create/3 refuses to write absolute names, so those are covered by the tar test)
      for evil_name <- [~c"../escape", ~c"nested/../../escape"] do
        {:ok, {_name, archive}} = :zip.create(~c"tool.zip", [{~c"dir/tool", "ok"}, {evil_name, "pwned"}], [:memory])

        assert {:error, "Refusing to extract artifact: it contains an unsafe file path" <> _} =
                 Archive.extract(archive, "tool.zip")
      end
    end

    test "returns a string error for corrupt archives" do
      assert {:error, "Failed to extract tool.zip: the archive is corrupt" <> _} =
               Archive.extract("not a zip", "tool.zip")

      assert {:error, "Failed to extract tool.tar.gz: " <> _} = Archive.extract("not a tarball", "tool.tar.gz")
    end

    test "returns a string error for zips with a valid directory but corrupt contents" do
      contents = 4096 |> :crypto.strong_rand_bytes() |> Base.encode64() |> String.duplicate(4)
      {:ok, {_name, archive}} = :zip.create(~c"tool.zip", [{~c"tool", contents}], [:memory])

      # Zero out part of the compressed data, leaving the central directory at the end intact
      <<header::binary-size(60), _data::binary-size(200), rest::binary>> = archive
      corrupt_archive = header <> :binary.copy(<<0>>, 200) <> rest

      assert {:error, "Failed to extract tool.zip: the archive is corrupt or not in the expected format"} =
               Archive.extract(corrupt_archive, "tool.zip")
    end

    test "non-archive artifacts are returned as a single file" do
      assert {:ok, [{"tool-linux-amd64", "binary"}]} = Archive.extract("binary", "tool-linux-amd64")
    end

    test "rejects unsafe non-archive artifact names" do
      assert {:error, _} = Archive.validate_entries([{"../tool", "binary"}])
      assert {:error, _} = Archive.validate_entries([{"", "binary"}])
      assert {:error, _} = Archive.validate_entries([{"tool\0.sh", "binary"}])
    end
  end

  describe "write_files/3" do
    @tag :tmp_dir
    test "writes files, overwrites existing files and leaves no temp files behind", %{tmp_dir: tmp_dir} do
      File.write!(Path.join(tmp_dir, "tool"), "old version")
      test_pid = self()

      assert {successful, []} =
               Archive.write_files(
                 [{"tool", "new version"}, {"share/doc.txt", "docs"}],
                 tmp_dir,
                 &send(test_pid, {:post_write_hook, &1})
               )

      assert Enum.sort(successful) == Enum.sort([Path.join(tmp_dir, "tool"), Path.join(tmp_dir, "share/doc.txt")])
      assert File.read!(Path.join(tmp_dir, "tool")) == "new version"
      assert File.read!(Path.join(tmp_dir, "share/doc.txt")) == "docs"
      assert_received {:post_write_hook, _}
      assert_received {:post_write_hook, _}

      leftovers = Path.wildcard(Path.join(tmp_dir, "**/.*octo_fetch_tmp"), match_dot: true)
      assert leftovers == []
    end

    @tag :tmp_dir
    test "reports files that could not be written", %{tmp_dir: tmp_dir} do
      # A regular file where a directory is expected makes mkdir_p fail
      File.write!(Path.join(tmp_dir, "share"), "")

      log =
        capture_log(fn ->
          assert {[], [failed]} = Archive.write_files([{"share/doc.txt", "docs"}], tmp_dir, fn _ -> :ok end)
          assert failed == Path.join(tmp_dir, "share/doc.txt")
        end)

      assert log =~ "Failed to create directory"
    end

    @tag :tmp_dir
    test "reports files that could not be written and cleans up the temporary file", %{tmp_dir: tmp_dir} do
      # A directory where the file should go makes the final rename fail
      File.mkdir_p!(Path.join(tmp_dir, "tool"))

      log =
        capture_log(fn ->
          assert {[], [failed]} = Archive.write_files([{"tool", "binary"}], tmp_dir, fn _ -> flunk("hook called") end)
          assert failed == Path.join(tmp_dir, "tool")
        end)

      assert log =~ "Failed to extract"
      assert File.dir?(Path.join(tmp_dir, "tool"))
      assert Path.wildcard(Path.join(tmp_dir, ".*octo_fetch_tmp"), match_dot: true) == []
    end
  end

  defp build_tar_gz(tmp_dir, entries) do
    path = Path.join(tmp_dir, "archive-#{System.unique_integer([:positive])}.tar.gz")
    {:ok, tar} = :erl_tar.open(String.to_charlist(path), [:write, :compressed])

    Enum.each(entries, fn {name, contents} ->
      :ok = :erl_tar.add(tar, contents, String.to_charlist(name), [])
    end)

    :ok = :erl_tar.close(tar)
    File.read!(path)
  end
end
