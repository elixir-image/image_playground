defmodule ImagePlayground.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    with :ok <- block_untrusted_loaders() do
      start_supervisor()
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ImagePlaygroundWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Uploads are untrusted, and libvips' untrusted loaders (SVG, PPM,
  # CSV, Radiance, VIPS and others) have not been fuzzed, so they are
  # blocked in every environment, and the app does not start if they
  # cannot be. The Docker images also set `VIPS_BLOCK_UNTRUSTED`, which
  # libvips reads when it starts; this covers `mix phx.server` and the
  # tests as well.
  defp block_untrusted_loaders do
    case Vix.Vips.block_untrusted_set(true) do
      :ok -> :ok
      {:error, reason} -> {:error, {:block_untrusted_loaders, reason}}
    end
  end

  defp start_supervisor do
    children = [
      ImagePlaygroundWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:image_playground, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: ImagePlayground.PubSub},
      ImagePlayground.Uploads.Cleaner,
      ImagePlaygroundWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    options = [strategy: :one_for_one, name: ImagePlayground.Supervisor]
    Supervisor.start_link(children, options)
  end
end
