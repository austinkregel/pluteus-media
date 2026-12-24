defmodule PluteusWeb.Live.Identity do
  @moduledoc "Establishes the principal a LiveView is rendering for, on both of its mounts."

  import Phoenix.Component, only: [assign: 3]

  alias PluteusWeb.Session

  @doc "Assigns `:principal_id`, once the page and the browser's session agree on it."
  def on_mount(:default, _params, session, socket) do
    held = Map.fetch!(session, "principal_id")

    {:cont, assign(socket, :principal_id, agreed!(Session.principal(session), held))}
  end

  defp agreed!({:ok, %{id: held}}, held), do: held

  defp agreed!({:ok, %{id: other}}, held) do
    raise "the session is #{other}'s and the page is #{held}'s"
  end

  defp agreed!({:error, reason}, _held) do
    raise "the session carries no principal: #{reason}"
  end
end
