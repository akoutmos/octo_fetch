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

  describe "get/2" do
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
end
