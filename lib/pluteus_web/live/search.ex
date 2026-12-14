defmodule PluteusWeb.Live.Search do
  @moduledoc """
  The chrome's search field, answered on every surface ([spec-10] §9.5, criterion 52).

  Search is reachable from every mode and keeps the active facet set (§9.5). The field
  is the chrome's, so every surface receives its submission. This answers it for all of
  them by navigating to the search the form describes. It is a navigation, not a page
  load, so playback continues.

  The form carries the mode and the facets of the surface it was submitted from as well
  as the term, so the search adds one term to the current selection.

  The hook answers only the search event and passes every other event on.
  """

  import Phoenix.LiveView

  alias Pluteus.Browse.Query
  alias PluteusWeb.Chrome

  def on_mount(:default, _params, _session, socket) do
    {:cont, attach_hook(socket, :search, :handle_event, &searched/3)}
  end

  # The parameters come from the chrome's own form. A parse failure raises.
  defp searched("search", params, socket) do
    {:ok, query} = Query.parse_search(params)

    {:halt, push_navigate(socket, to: Chrome.searched_at(query))}
  end

  defp searched(_event, _params, socket), do: {:cont, socket}
end
