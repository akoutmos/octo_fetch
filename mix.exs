defmodule OctoFetch.MixProject do
  use Mix.Project

  @version "0.6.0"

  def project do
    [
      app: :octo_fetch,
      version: @version,
      elixir: "~> 1.19",
      name: "OctoFetch",
      source_url: "https://github.com/akoutmos/octo_fetch",
      homepage_url: "https://hex.pm/packages/octo_fetch",
      description: "Download, verify, and extract GitHub release artifacts effortlessly right from Elixir",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      test_coverage: [tool: ExCoveralls],
      dialyzer: [
        plt_file: {:no_warn, "priv/plts/dialyzer.plt"},
        # OctoFetch.Test uses ExUnit assertions and mix octo_fetch.download is a Mix task
        plt_add_apps: [:ex_unit, :mix]
      ],
      package: package(),
      deps: deps(),
      docs: docs()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :crypto, :inets, :public_key, :ssl]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  def cli do
    [
      preferred_envs: [
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.post": :test,
        "coveralls.html": :test,
        "coveralls.github": :test
      ]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # Production dependencies
      {:castore, "~> 1.0"},

      # Development dependencies
      {:ex_doc, "~> 0.40", only: :dev},
      {:excoveralls, "~> 0.18", only: :test, runtime: false},
      {:credo, "~> 1.7", only: :dev},
      {:dialyxir, "~> 1.4", only: :dev, runtime: false}
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      # The README references its images as images/..., which works on GitHub, hex.pm and in the docs
      assets: %{"images" => "images"},
      # README links to SECURITY.md, and the CHANGELOG lists what changed for people upgrading
      extras: [
        "README.md",
        "CHANGELOG.md",
        "SECURITY.md"
      ]
    ]
  end

  defp package do
    [
      name: "octo_fetch",
      files: ~w(lib mix.exs README.md LICENSE CHANGELOG.md images),
      licenses: ["MIT"],
      maintainers: ["Alex Koutmos"],
      links: %{
        "GitHub" => "https://github.com/akoutmos/octo_fetch",
        "Sponsor" => "https://github.com/sponsors/akoutmos"
      }
    ]
  end
end
