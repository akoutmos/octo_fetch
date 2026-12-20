defmodule OctoFetch.HTTP do
  @moduledoc false

  # Internal HTTP client built on `:httpc` so that OctoFetch has no HTTP client dependency.
  # Hardening follows https://erlef.github.io/security-wg/secure_coding_and_deployment_hardening/inets

  require Logger

  # A dedicated httpc profile so that proxy settings never leak into (or get clobbered by)
  # the default httpc profile that the host application may be using for its own requests.
  @httpc_profile :octo_fetch

  @default_connect_timeout :timer.seconds(30)
  @default_download_timeout :timer.minutes(10)

  # Response header limit to request from httpc versions that enforce one (see request/3)
  @max_header_size 65_536

  @doc """
  Performs a GET request and returns the response body. Meant for small responses such as
  checksum files: artifacts are streamed to disk with `download/3` instead.

  Supported `opts`:

  - `:connect_timeout` - milliseconds to wait for a connection (default 30 seconds)
  - `:download_timeout` - milliseconds to wait for the whole download (default 10 minutes)
  """
  @spec get(url :: String.t(), opts :: Keyword.t()) :: {:ok, binary()} | {:error, String.t()}
  def get(url, opts \\ []) do
    case request(url, opts, body_format: :binary) do
      {:ok, {{_, 200, _}, _headers, body}} -> {:ok, body}
      other -> request_error(url, other)
    end
  end

  @doc """
  Performs a GET request and streams the response body to `path`, so that the response is never
  held in memory. `path` must not exist yet. Supports the same `opts` as `get/2`.
  """
  @spec download(url :: String.t(), path :: Path.t(), opts :: Keyword.t()) :: :ok | {:error, String.t()}
  def download(url, path, opts \\ []) do
    # :httpc only accepts the path to stream to as a charlist
    case request(url, opts, stream: String.to_charlist(path)) do
      {:ok, :saved_to_file} -> :ok
      other -> request_error(url, other)
    end
  end

  defp request(url, opts, options) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    :ok = ensure_profile_started()
    :ok = :httpc.set_options(proxy_options(System.get_env()), @httpc_profile)

    http_options =
      [
        connect_timeout: Keyword.get(opts, :connect_timeout, @default_connect_timeout),
        timeout: Keyword.get(opts, :download_timeout, @default_download_timeout),
        ssl: ssl_options()
      ] ++ proxy_auth_options(System.get_env(), url)

    case :httpc.request(:get, {url, []}, http_options, options, @httpc_profile) do
      # Recent httpc versions reject responses with more than 10 KB of headers (OTP 27.3.4.17+,
      # 28.5.0.6+ and 29.0.6+, plus Linux distribution builds that backported the fix), and
      # GitHub's release redirects can exceed that. Those versions accept a :max_header_size
      # request option to raise the limit, but older versions have no limit and log "Invalid
      # option ... ignored" for it. The OTP/inets version can't be used to tell them apart since
      # distributions backport the limit without changing it, so the higher limit is only
      # requested once httpc has reported that it enforces one.
      {:error, {:header_too_long, _limit}} ->
        discard_partial_download(options)
        :httpc.request(:get, {url, []}, http_options, [{:max_header_size, @max_header_size} | options], @httpc_profile)

      result ->
        result
    end
  end

  # httpc appends to the file it streams to, so a retry must not find an earlier partial body
  defp discard_partial_download(options) do
    case Keyword.get(options, :stream) do
      path when is_list(path) -> _ = File.rm(path)
      _ -> :ok
    end

    :ok
  end

  defp request_error(url, {:ok, {{_, status, _}, _headers, _body}}) do
    {:error, "Failed to download #{redact_url(url)}: HTTP status #{status}"}
  end

  defp request_error(url, {:error, reason}) do
    {:error, "Failed to download #{redact_url(url)}: #{inspect(reason)}"}
  end

  @doc false
  def ssl_options do
    [
      verify: :verify_peer,
      cacertfile: String.to_charlist(CAStore.file_path()),
      depth: 2,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ],
      # Elixir 1.19 requires OTP 26+, which always supports TLS 1.3
      versions: [:"tlsv1.2", :"tlsv1.3"]
    ]
  end

  @doc """
  Strips any credentials from a URL so that it is safe to log.
  """
  @spec redact_url(String.t()) :: String.t()
  def redact_url(url) when is_binary(url) do
    # Works on the raw string rather than URI.parse/1 so that credentials are removed even from
    # malformed URLs (URI.parse/1 does not split out the userinfo of e.g. `http://user:pass@:3128`)
    String.replace(url, ~r/\A([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)?[^\/?#]*@/, "\\1")
  end

  # Like the Application.ensure_all_started/1 calls above, this fails loudly if :inets is broken
  defp ensure_profile_started do
    case :inets.start(:httpc, profile: @httpc_profile) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  @doc """
  Builds the `:httpc` profile proxy options from a map of environment variables (as returned by
  `System.get_env/0`). Upper case variables take precedence over lower case ones, invalid proxy
  URLs are logged (without credentials) and ignored, and `NO_PROXY`/`no_proxy` is honoured.
  """
  @spec proxy_options(%{optional(String.t()) => String.t()}) :: Keyword.t()
  def proxy_options(env) do
    case no_proxy_list(env) do
      :all ->
        []

      no_proxy ->
        [proxy: ["HTTP_PROXY", "http_proxy"], https_proxy: ["HTTPS_PROXY", "https_proxy"]]
        |> Enum.flat_map(fn {option, env_vars} ->
          case proxy_from_env(env, env_vars) do
            {:ok, env_var, proxy} ->
              Logger.debug("Using #{env_var}: #{proxy.redacted_url}")
              [{option, {{String.to_charlist(proxy.host), proxy.port}, no_proxy}}]

            {:error, env_var, redacted_url} ->
              Logger.warning("Ignoring #{env_var} as it is not a valid proxy URL: #{redacted_url}")
              []

            nil ->
              []
          end
        end)
    end
  end

  @doc """
  Returns the `:proxy_auth` HTTP option for a request to `url` when the proxy that serves its
  scheme was configured with credentials (`https://user:password@proxy:3128`). `:httpc` only
  sends them to the proxy (including in the `CONNECT` request for HTTPS), never to the server.
  """
  @spec proxy_auth_options(%{optional(String.t()) => String.t()}, String.t()) :: Keyword.t()
  def proxy_auth_options(env, url) do
    env_vars =
      if String.starts_with?(url, "https:"),
        do: ["HTTPS_PROXY", "https_proxy"],
        else: ["HTTP_PROXY", "http_proxy"]

    case proxy_from_env(env, env_vars) do
      {:ok, _env_var, %{auth: {user, password}}} ->
        [proxy_auth: {String.to_charlist(user), String.to_charlist(password)}]

      _ ->
        []
    end
  end

  # The first non-empty variable wins, even when it is invalid, so that a broken upper case
  # variable is reported rather than silently replaced by a lower case one
  defp proxy_from_env(env, env_vars) do
    Enum.find_value(env_vars, fn env_var ->
      case Map.get(env, env_var) do
        proxy_url when is_binary(proxy_url) and proxy_url != "" -> parse_proxy(env_var, proxy_url)
        _ -> nil
      end
    end)
  end

  defp parse_proxy(env_var, proxy_url) do
    # Support both `http://host:port` and the common shorthand `host:port`
    proxy_url = if String.contains?(proxy_url, "://"), do: proxy_url, else: "http://" <> proxy_url
    redacted_url = redact_url(proxy_url)

    case URI.parse(proxy_url) do
      %URI{host: host, port: port, userinfo: userinfo} when is_binary(host) and host != "" and is_integer(port) ->
        {:ok, env_var, %{host: host, port: port, auth: parse_userinfo(userinfo), redacted_url: redacted_url}}

      _ ->
        {:error, env_var, redacted_url}
    end
  end

  defp parse_userinfo(nil), do: nil

  defp parse_userinfo(userinfo) do
    case String.split(userinfo, ":", parts: 2) do
      [user, password] -> {URI.decode(user), URI.decode(password)}
      [user] -> {URI.decode(user), ""}
    end
  end

  # Translates NO_PROXY into the list format :httpc understands. :httpc matches `*.domain`
  # entries as a suffix of the host, host names exactly and IP addresses as a prefix. Like curl,
  # an entry such as `example.com` or `.example.com` covers the domain and all of its subdomains.
  # CIDR ranges are not supported by :httpc and are skipped.
  defp no_proxy_list(env) do
    entries =
      ["NO_PROXY", "no_proxy"]
      |> Enum.find_value("", fn env_var ->
        case Map.get(env, env_var) do
          value when is_binary(value) and value != "" -> value
          _ -> nil
        end
      end)
      |> String.split(",")
      |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
      |> Enum.reject(&(&1 == ""))

    if "*" in entries, do: :all, else: Enum.flat_map(entries, &no_proxy_entry/1)
  end

  defp no_proxy_entry(entry) do
    host = entry |> strip_port() |> String.trim_leading("*") |> String.trim_leading(".")

    cond do
      host == "" or String.contains?(host, "/") ->
        []

      match?({:ok, _}, :inet.parse_address(String.to_charlist(host))) ->
        [String.to_charlist(host)]

      true ->
        # `*..example.com` makes :httpc match the `.example.com` suffix, so that unrelated hosts
        # such as `badexample.com` are not matched
        [String.to_charlist(host), String.to_charlist("*.." <> host)]
    end
  end

  defp strip_port("[" <> rest), do: rest |> String.split("]", parts: 2) |> hd()

  defp strip_port(entry) do
    case String.split(entry, ":") do
      [host, _port] -> host
      _ -> entry
    end
  end
end
