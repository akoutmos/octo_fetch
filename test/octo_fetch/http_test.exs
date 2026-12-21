defmodule OctoFetch.HTTPTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias OctoFetch.HTTP

  describe "proxy_options/1" do
    test "returns no options when no proxy is configured" do
      assert HTTP.proxy_options(%{}) == []
      assert HTTP.proxy_options(%{"HTTPS_PROXY" => "", "HTTP_PROXY" => ""}) == []
    end

    test "parses HTTP and HTTPS proxies" do
      env = %{"HTTP_PROXY" => "http://proxy.local:3128", "HTTPS_PROXY" => "http://secure-proxy.local:8443"}

      assert HTTP.proxy_options(env) == [
               proxy: {{~c"proxy.local", 3128}, []},
               https_proxy: {{~c"secure-proxy.local", 8443}, []}
             ]
    end

    test "upper case variables take precedence, lower case ones are used as a fallback" do
      assert [https_proxy: {{~c"upper.local", 1}, []}] =
               HTTP.proxy_options(%{"HTTPS_PROXY" => "http://upper.local:1", "https_proxy" => "http://lower.local:2"})

      assert [https_proxy: {{~c"lower.local", 2}, []}] =
               HTTP.proxy_options(%{"HTTPS_PROXY" => "", "https_proxy" => "http://lower.local:2"})

      assert [proxy: {{~c"lower.local", 3}, []}] = HTTP.proxy_options(%{"http_proxy" => "http://lower.local:3"})
    end

    test "supports the host:port shorthand" do
      assert [https_proxy: {{~c"proxy.local", 3128}, []}] = HTTP.proxy_options(%{"HTTPS_PROXY" => "proxy.local:3128"})
    end

    test "never logs proxy credentials" do
      log =
        capture_log([level: :debug], fn ->
          assert [https_proxy: {{~c"proxy.local", 3128}, []}] =
                   HTTP.proxy_options(%{"HTTPS_PROXY" => "http://alice:s3cr3t@proxy.local:3128"})
        end)

      assert log =~ "Using HTTPS_PROXY: http://proxy.local:3128"
      refute log =~ "s3cr3t"
      refute log =~ "alice"
    end

    test "ignores invalid proxy URLs without logging credentials" do
      log =
        capture_log(fn ->
          assert HTTP.proxy_options(%{"HTTPS_PROXY" => "http://alice:s3cr3t@:3128"}) == []
        end)

      assert log =~ "Ignoring HTTPS_PROXY as it is not a valid proxy URL"
      refute log =~ "s3cr3t"
    end
  end

  describe "proxy_options/1 with NO_PROXY" do
    test "translates NO_PROXY entries into the format :httpc understands" do
      env = %{
        "HTTPS_PROXY" => "http://proxy.local:3128",
        "NO_PROXY" => " localhost, .Corp.Example.com,example.org:8080,10.0.0.1,192.168.0.0/16,[::1]:443,, "
      }

      assert [https_proxy: {{~c"proxy.local", 3128}, no_proxy}] = HTTP.proxy_options(env)

      assert no_proxy == [
               ~c"localhost",
               ~c"*..localhost",
               ~c"corp.example.com",
               ~c"*..corp.example.com",
               ~c"example.org",
               ~c"*..example.org",
               ~c"10.0.0.1",
               ~c"::1"
             ]
    end

    test "uses no_proxy when NO_PROXY is not set and disables the proxy for *" do
      assert [https_proxy: {_proxy, [~c"internal", ~c"*..internal"]}] =
               HTTP.proxy_options(%{"HTTPS_PROXY" => "http://proxy.local:3128", "no_proxy" => "internal"})

      assert HTTP.proxy_options(%{"HTTPS_PROXY" => "http://proxy.local:3128", "NO_PROXY" => "*"}) == []
    end
  end

  describe "proxy_auth_options/2" do
    test "returns the credentials of the proxy that serves the URL's scheme" do
      env = %{"HTTPS_PROXY" => "http://alice:p%40ss@secure.local:3128", "HTTP_PROXY" => "http://bob@plain.local:3128"}

      assert HTTP.proxy_auth_options(env, "https://github.com/tool") == [proxy_auth: {~c"alice", ~c"p@ss"}]
      assert HTTP.proxy_auth_options(env, "http://example.com/tool") == [proxy_auth: {~c"bob", ~c""}]
    end

    test "returns no options without credentials or a valid proxy" do
      assert HTTP.proxy_auth_options(%{}, "https://github.com/tool") == []
      assert HTTP.proxy_auth_options(%{"HTTPS_PROXY" => "http://proxy.local:3128"}, "https://github.com/tool") == []
      assert HTTP.proxy_auth_options(%{"HTTPS_PROXY" => "http://alice:s3cr3t@:3128"}, "https://github.com/tool") == []
    end
  end

  test "redact_url/1 strips credentials" do
    assert HTTP.redact_url("https://user:pass@example.com/file.tar.gz") == "https://example.com/file.tar.gz"
    assert HTTP.redact_url("https://example.com/file.tar.gz") == "https://example.com/file.tar.gz"
    assert HTTP.redact_url("http://user:p@ss@proxy.local:3128") == "http://proxy.local:3128"
    assert HTTP.redact_url("http://user:pass@:3128") == "http://:3128"
    assert HTTP.redact_url("user:pass@proxy.local:3128") == "proxy.local:3128"

    assert HTTP.redact_url("https://example.com/releases/v1@latest/file") ==
             "https://example.com/releases/v1@latest/file"
  end

  test "ssl_options/0 verifies the peer and hostname" do
    ssl_options = HTTP.ssl_options()

    assert ssl_options[:verify] == :verify_peer
    assert is_list(ssl_options[:cacertfile])
    assert is_function(ssl_options[:customize_hostname_check][:match_fun])
  end

  describe "download/3" do
    @describetag :tmp_dir

    test "streams the response body to a file, following redirects with large headers", %{tmp_dir: tmp_dir} do
      body = :crypto.strong_rand_bytes(3_000_000)

      # Like GitHub, redirect to the asset host with a large set of response headers (> 10 KB).
      # On OTP versions that enforce a header limit this also exercises the retry, which must
      # start from an empty file since httpc appends to the file it streams to.
      port =
        start_http_server(fn
          "/tool" ->
            [
              "HTTP/1.1 302 Found\r\nLocation: /assets/tool\r\nX-Padding: ",
              String.duplicate("x", 20_000),
              "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            ]

          "/assets/tool" ->
            ["HTTP/1.1 200 OK\r\nContent-Length: #{byte_size(body)}\r\nConnection: close\r\n\r\n", body]
        end)

      path = Path.join(tmp_dir, "artifact")

      log = capture_log(fn -> assert :ok = HTTP.download("http://127.0.0.1:#{port}/tool", path) end)

      assert File.read!(path) == body
      refute log =~ "Invalid option"
    end

    test "returns an error for responses other than 200 without creating the file", %{tmp_dir: tmp_dir} do
      port =
        start_http_server(fn _path -> "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" end)

      path = Path.join(tmp_dir, "artifact")

      assert HTTP.download("http://127.0.0.1:#{port}/tool", path) ==
               {:error, "Failed to download http://127.0.0.1:#{port}/tool: HTTP status 404"}

      refute File.exists?(path)
    end
  end

  describe "get/2" do
    test "follows redirects with large response headers without logging invalid httpc options" do
      body = "a downloaded binary"

      # Like GitHub, redirect to the asset host with a large set of response headers (> 10 KB)
      port =
        start_http_server(fn
          "/tool" ->
            [
              "HTTP/1.1 302 Found\r\nLocation: /assets/tool\r\nX-Padding: ",
              String.duplicate("x", 20_000),
              "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            ]

          "/assets/tool" ->
            ["HTTP/1.1 200 OK\r\nContent-Length: #{byte_size(body)}\r\nConnection: close\r\n\r\n", body]
        end)

      log = capture_log(fn -> assert {:ok, ^body} = HTTP.get("http://127.0.0.1:#{port}/tool") end)
      refute log =~ "Invalid option"
    end

    test "returns an error for responses other than 200" do
      port =
        start_http_server(fn _path -> "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" end)

      assert HTTP.get("http://127.0.0.1:#{port}/tool") ==
               {:error, "Failed to download http://127.0.0.1:#{port}/tool: HTTP status 404"}
    end

    test "returns an error for requests that fail before getting a response" do
      assert {:error, "Failed to download https://exa mple.com/tool: :invalid_uri"} =
               HTTP.get("https://exa mple.com/tool")
    end

    @tag :network
    test "returns an error for non-200 responses" do
      url = "https://github.com/benbjohnson/litestream/releases/download/v0.3.9/does-not-exist.tar.gz"
      assert HTTP.get(url) == {:error, "Failed to download #{url}: HTTP status 404"}
    end
  end

  # A minimal HTTP/1.1 server that answers every request with `respond.(path)` and closes the
  # connection. Returns the port it listens on.
  defp start_http_server(respond) do
    {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen_socket)

    server = spawn_link(fn -> accept_loop(listen_socket, respond) end)
    :ok = :gen_tcp.controlling_process(listen_socket, server)
    on_exit(fn -> Process.exit(server, :kill) end)

    port
  end

  defp accept_loop(listen_socket, respond) do
    {:ok, socket} = :gen_tcp.accept(listen_socket)
    {:ok, request} = read_request(socket, "")
    [_method, path | _] = String.split(request, " ", parts: 3)

    :ok = :gen_tcp.send(socket, respond.(path))
    :gen_tcp.close(socket)
    accept_loop(listen_socket, respond)
  end

  defp read_request(socket, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      {:ok, acc}
    else
      with {:ok, data} <- :gen_tcp.recv(socket, 0, 5_000), do: read_request(socket, acc <> data)
    end
  end
end
