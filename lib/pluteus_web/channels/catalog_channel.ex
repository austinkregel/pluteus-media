defmodule PluteusWeb.CatalogChannel do
  @moduledoc "The `catalog` topic, announcing the number of the newest released write."

  use Phoenix.Channel

  alias Pluteus.Changes
  alias Pluteus.Changes.Release

  @impl Phoenix.Channel
  def join("catalog", _payload, socket) do
    :ok = Changes.subscribe_released()
    {:ok, %{"released" => Release.released()}, socket}
  end

  @impl Phoenix.Channel
  def handle_info({:released, number}, socket) do
    push(socket, "released", %{"number" => number})
    {:noreply, socket}
  end
end
