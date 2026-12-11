defmodule ImagePlayground.Uploads.Cleaner do
  @moduledoc """
  Periodic GenServer that prunes old uploads. Runs every
  `@interval` minutes and removes any file in the upload dir
  whose mtime is older than `@max_age` seconds.

  Started under the application supervision tree.
  """
  use GenServer

  require Logger

  @interval :timer.minutes(30)
  @max_age 86_400

  def start_link(options) do
    GenServer.start_link(__MODULE__, options, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    schedule()
    {:ok, %{}}
  end

  @impl true
  def handle_info(:tick, state) do
    case ImagePlayground.Uploads.cleanup(@max_age) do
      {:ok, 0} -> :ok
      {:ok, n} -> Logger.info("image_playground: pruned #{n} stale uploads")
      {:error, error} -> Logger.warning("image_playground: " <> Exception.message(error))
    end

    schedule()
    {:noreply, state}
  end

  defp schedule do
    Process.send_after(self(), :tick, @interval)
  end
end
