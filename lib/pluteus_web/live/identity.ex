defmodule PluteusWeb.Live.Identity do
  @moduledoc """
  Establishes the principal a LiveView is rendering for, on both of its mounts.

  There are two mounts, with different evidence. The dead render's principal is the
  request's, established by `PluteusWeb.ForwardAuth` and carried in the session. The
  connected mount is a socket, whose only identity is the proxy's headers, so the
  principal is established again from those.

  Where the two disagree the mount raises. A page of one principal is not shown over
  another principal's connection (spec-10 §14.3).

  Declared by `PluteusWeb.surface/0`, not in a `live_session`, so it runs however the
  surface is rendered. `PluteusWeb.EntityLive` is `live_render`ed from a controller and
  belongs to no live session.

  A LiveView nested inside a surface does not declare it. It has no connection of its
  own.

  A session carrying no principal raises. Every surface in spec-10 §9 is the requesting
  principal's. The two household-public pages (the design language and §4.4's question)
  are rendered by a controller and mount nothing.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [get_connect_info: 2]

  alias PluteusWeb.ForwardAuth

  @doc """
  Assigns `:principal_id`, having established it from whichever evidence the mount has.
  """
  def on_mount(:default, _params, session, socket) do
    held = Map.fetch!(session, "principal_id")

    {:cont, assign(socket, :principal_id, established!(socket, held))}
  end

  # A dead render has no connect info, so the session's principal stands.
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
