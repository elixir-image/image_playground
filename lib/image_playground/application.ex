defmodule ImagePlayground.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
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

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ImagePlaygroundWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
