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
  Performs a GET request against the provided HTTPS URL and returns the response body.

  Supported `opts`:

  - `:connect_timeout` - milliseconds to wait for a connection (default 30 seconds)
  - `:download_timeout` - milliseconds to wait for the whole download (default 10 minutes)
  """
  @spec get(url :: String.t(), opts :: Keyword.t()) :: {:ok, binary()} | {:error, String.t()}
  def get(url, opts \\ []) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    :ok = ensure_profile_started()
    :ok = :httpc.set_options(proxy_options(System.get_env()), @httpc_profile)

    http_options = [
      connect_timeout: Keyword.get(opts, :connect_timeout, @default_connect_timeout),
      timeout: Keyword.get(opts, :download_timeout, @default_download_timeout),
      ssl: ssl_options()
    ]

    options = [body_format: :binary]

    case request(url, http_options, options) do
      {:ok, {{_, 200, _}, _headers, body}} ->
        {:ok, body}

      {:ok, {{_, status, _}, _headers, _body}} ->
        {:error, "Failed to download #{redact_url(url)}: HTTP status #{status}"}

      {:error, reason} ->
        {:error, "Failed to download #{redact_url(url)}: #{inspect(reason)}"}
    end
  end

  # Recent httpc versions reject responses with more than 10 KB of headers (OTP 27.3.4.17+,
  # 28.5.0.6+ and 29.0.6+, plus Linux distribution builds that backported the fix), and GitHub's
  # release redirects can exceed that. Those versions accept a :max_header_size request option to
  # raise the limit, but older versions have no limit and log "Invalid option ... ignored" for it.
  # The OTP/inets version can't be used to tell them apart since distributions backport the limit
  # without changing it, so the higher limit is only requested once httpc has reported that it
  # enforces one.
  defp request(url, http_options, options) do
    case :httpc.request(:get, {url, []}, http_options, options, @httpc_profile) do
      {:error, {:header_too_long, _limit}} ->
        :httpc.request(:get, {url, []}, http_options, [{:max_header_size, @max_header_size} | options], @httpc_profile)

      result ->
        result
    end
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
  Builds the `:httpc` proxy options from a map of environment variables (as returned by
  `System.get_env/0`). Upper case variables take precedence over lower case ones, and invalid
  proxy URLs are logged (without credentials) and ignored.
  """
  @spec proxy_options(%{optional(String.t()) => String.t()}) :: Keyword.t()
  def proxy_options(env) do
    [
      proxy: proxy_from_env(env, ["HTTP_PROXY", "http_proxy"]),
      https_proxy: proxy_from_env(env, ["HTTPS_PROXY", "https_proxy"])
    ]
    |> Enum.reject(fn {_option, value} -> is_nil(value) end)
  end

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
    uri =
      if String.contains?(proxy_url, "://"),
        do: URI.parse(proxy_url),
        else: URI.parse("http://" <> proxy_url)

    case uri do
      %URI{host: host, port: port} when is_binary(host) and host != "" and is_integer(port) ->
        Logger.debug("Using #{env_var}: #{redact_url(URI.to_string(uri))}")
        {{String.to_charlist(host), port}, []}

      _ ->
        Logger.warning("Ignoring #{env_var} as it is not a valid proxy URL: #{redact_url(URI.to_string(uri))}")
        nil
    end
  end
end
