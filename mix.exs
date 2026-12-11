defmodule ImagePlayground.MixProject do
  use Mix.Project

  def project do
    [
      app: :image_playground,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {ImagePlayground.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.5"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.1.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.3", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},

      # The image org. Sibling-path overrides during local
      # development so unpublished work flows transparently;
      # the version constraints take effect when published.
      {:image, "~> 0.67"},
      {:image_plug, "~> 0.1"},
      {:image_vision, "~> 0.3"},
      {:image_components, "~> 0.1"},
      {:color, "~> 0.13"},

      # Optional but required for image_vision face detection
      # / background removal / classification at runtime.
      {:ortex, "~> 0.1"},
      {:nx, "~> 0.12"},
      {:exla, "~> 0.12"},
      {:nx_image, "~> 0.1"},

      # Temporary ceiling. EXLA 0.13.1 and 1.0.0 require `fine ~> 0.1`
      # but do not compile against fine 0.2.0 (no `try_decode` in their
      # `fine::Decoder<xla::Shape>`); only EXLA 1.1 builds with it. Ortex
      # 0.1.10 keeps Nx, and so EXLA, below 1.0, so a fresh resolution
      # picks EXLA 0.13.1 with fine 0.2.0 and fails. Remove once an EXLA
      # 0.13 release requires `fine ~> 0.1.0`.
      {:fine, "~> 0.1.6", runtime: false},

      # Image needs Nx-aware extras for k_means / palette /
      # tensor interop.
      {:scholar, "~> 0.3"},

      # HTTP source resolver in image_plug.
      {:req, "~> 0.5"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind image_playground", "esbuild image_playground"],
      "assets.deploy": [
        "tailwind image_playground --minify",
        "esbuild image_playground --minify",
        "phx.digest"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end
end
