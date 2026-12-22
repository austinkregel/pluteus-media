defmodule PluteusWeb.Live.Identity do
  @moduledoc "Establishes the principal a LiveView is rendering for, on both of its mounts."

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [get_connect_info: 2]

  alias PluteusWeb.ForwardAuth

  @doc "Assigns `:principal_id`, established from the evidence the mount has."
  def on_mount(:default, _params, session, socket) do
    held = Map.fetch!(session, "principal_id")

    {:cont, assign(socket, :principal_id, established!(socket, held))}
  end

  defp established!(socket, held) do
    case get_connect_info(socket, :x_headers) do
      nil ->
        held

      headers ->
        agreed!(ForwardAuth.principal(headers), held)
    end
  end

  defp agreed!({:ok, %{id: held}}, held), do: held

  defp agreed!({:ok, %{id: other}}, held) do
    raise "the socket is #{other}'s and the page is #{held}'s"
  end

  defp agreed!({:error, type, detail}, _held) do
    raise "the socket carries no principal: #{type}, #{detail}"
  end
end
