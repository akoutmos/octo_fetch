defmodule OctoFetch.PlatformTest do
  use ExUnit.Case, async: true

  alias OctoFetch.Platform

  describe "os/1" do
    test "maps every supported OS" do
      assert {:ok, :windows} = Platform.os({:win32, :nt})
      assert {:ok, :darwin} = Platform.os({:unix, :darwin})
      assert {:ok, :linux} = Platform.os({:unix, :linux})
      assert {:ok, :freebsd} = Platform.os({:unix, :freebsd})
    end

    test "returns an error for unknown operating systems" do
      assert {:error, "Open up an issue at https://github.com/akoutmos/octo_fetch as OS could not be derived" <> rest} =
               Platform.os({:unix, :sunos})

      assert rest =~ "{:unix, :sunos}"
    end
  end

  describe "architecture/3" do
    test "64-bit Windows is always amd64" do
      assert {:ok, :amd64} = Platform.architecture({:win32, :nt}, ~c"win32", 64)
    end

    test "maps 64-bit ARM" do
      assert {:ok, :arm64} = Platform.architecture({:unix, :darwin}, ~c"aarch64-apple-darwin23.4.0", 64)
      assert {:ok, :arm64} = Platform.architecture({:unix, :linux}, ~c"aarch64-unknown-linux-gnu", 64)
      assert {:ok, :arm64} = Platform.architecture({:unix, :linux}, ~c"arm-unknown-linux-gnu", 64)
    end

    test "maps 64-bit x86" do
      assert {:ok, :amd64} = Platform.architecture({:unix, :linux}, ~c"x86_64-pc-linux-gnu", 64)
      assert {:ok, :amd64} = Platform.architecture({:unix, :freebsd}, ~c"amd64-portbld-freebsd14.0", 64)
    end

    test "returns an error for 32-bit and unknown architectures" do
      assert {:error, "Open up an issue at" <> rest} =
               Platform.architecture({:unix, :linux}, ~c"armv7l-unknown-linux-gnueabihf", 32)

      assert rest =~ ~s(arch="armv7l")

      assert {:error, _} = Platform.architecture({:unix, :linux}, ~c"x86_64-pc-linux-gnu", 32)
      assert {:error, _} = Platform.architecture({:unix, :linux}, ~c"riscv64-unknown-linux-gnu", 64)
      assert {:error, _} = Platform.architecture({:win32, :nt}, ~c"win32", 32)
    end
  end

  test "current_os/0 and current_architecture/0 detect the running platform" do
    assert {:ok, os} = Platform.current_os()
    assert os in [:windows, :darwin, :linux, :freebsd]

    assert {:ok, arch} = Platform.current_architecture()
    assert arch in [:amd64, :arm64]
  end
end
