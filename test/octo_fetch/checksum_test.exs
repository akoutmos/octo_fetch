defmodule OctoFetch.ChecksumTest do
  use ExUnit.Case, async: true

  alias OctoFetch.Checksum

  @tag :tmp_dir
  test "sha256_file/1 hashes files in chunks", %{tmp_dir: tmp_dir} do
    contents = :crypto.strong_rand_bytes(3_500_000)
    path = Path.join(tmp_dir, "artifact")
    File.write!(path, contents)

    assert Checksum.sha256_file(path) == {:ok, :sha256 |> :crypto.hash(contents) |> Base.encode16(case: :lower)}
    missing = Path.join(tmp_dir, "missing")
    assert Checksum.sha256_file(missing) == {:error, "Failed to read #{missing}: :enoent"}
  end

  @sha_a String.duplicate("a", 64)
  @sha_b String.duplicate("b", 64)
  @sha_c String.duplicate("c", 64)
  @sha_d String.duplicate("d", 64)

  test "parse_checksums_file/1 supports the sha256sum format and the name-first format" do
    contents = """
    # Checksums for release 1.0.0
    #{@sha_a}  tool-linux-amd64.tar.gz\r
    #{String.upcase(@sha_b)} *tool-darwin-arm64.zip
    #{@sha_c}  ./dist/tool-windows-amd64.zip
    tool-linux-arm64.tar.gz #{@sha_d}

    not a checksum line
    """

    assert Checksum.parse_checksums_file(contents) == %{
             "tool-linux-amd64.tar.gz" => @sha_a,
             "tool-darwin-arm64.zip" => @sha_b,
             "tool-windows-amd64.zip" => @sha_c,
             "tool-linux-arm64.tar.gz" => @sha_d
           }
  end

  test "compare/3 reports mismatches and artifacts that are not listed" do
    published = %{"a.tar.gz" => @sha_a, "b.tar.gz" => @sha_b}

    assert Checksum.compare([{"a.tar.gz", @sha_a}], published, "SHA256SUMS") == []

    assert Checksum.compare([{"a.tar.gz", @sha_c}, {"missing.zip", @sha_a}], published, "SHA256SUMS") == [
             "a.tar.gz has checksum #{@sha_c}, but SHA256SUMS lists #{@sha_a}",
             "missing.zip is not listed in SHA256SUMS"
           ]
  end
end
