defmodule Pluteus.Changes.Consumption do
  @moduledoc "Relays a principal's consumption change from the database to the live feed."

  use GenServer

  alias Pluteus.Changes
  alias Pluteus.Repo

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl GenServer
  def init(_opts) do
    {:ok, listener} =
      Repo.config() |> Keyword.put(:auto_reconnect, true) |> Postgrex.Notifications.start_link()

    {connected, _ref} = Postgrex.Notifications.listen(listener, "consumption")
    true = connected in [:ok, :eventually]
    {:ok, listener}
  end

  @impl GenServer
  def handle_info({:notification, _listener, _ref, "consumption", payload}, listener) do
    [principal_id, table] = String.split(payload, " ")
    Changes.broadcast_consumption(principal_id, table)
    {:noreply, listener}
  end
end
