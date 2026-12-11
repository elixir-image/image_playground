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
      {:phoenix, "~> 1.8"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2"},
      {:lazy_html, "~> 0.1", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.2"},
      {:telemetry_poller, "~> 1.0"},
      {:dns_cluster, "~> 0.3"},
      {:bandit, "~> 1.15"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},

      # The image org, from Hex. `image_vision` brings Nx, EXLA and
      # Req, and caps `fine` below 0.2 until an EXLA 0.13 release
      # builds with it.
      {:image, "~> 1.0"},
      {:image_plug, "~> 0.4"},
      {:image_components, "~> 0.3"},
      # Temporary ceiling. image_vision 0.6 changes
      # `Image.FaceDetection.detect/1` to return `{:ok, faces}`, which
      # image_plug 0.4.0's face-aware crop does not handle, so face
      # gravity would break. Widen to `~> 0.6` once an image_plug
      # release handles it.
      {:image_vision, "~> 0.5.0"},

      # Enables `image_vision`'s ONNX models: face detection behind
      # `gravity = face`.
      {:ortex, "~> 0.1"}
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
