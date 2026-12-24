defmodule PluteusWeb.Live.Search do
  @moduledoc "The chrome's search field, answered on every surface."

  import Phoenix.LiveView

  alias Pluteus.Browse.Query
  alias PluteusWeb.Chrome

  def on_mount(:default, _params, _session, socket) do
    {:cont, attach_hook(socket, :search, :handle_event, &searched/3)}
  end

  defp searched("search", params, socket) do
    {:ok, query} = Query.parse_search(params)

    {:halt, push_navigate(socket, to: Chrome.searched_at(query))}
  end

  defp searched(_event, _params, socket), do: {:cont, socket}
end
