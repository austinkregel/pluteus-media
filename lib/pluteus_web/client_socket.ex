defmodule PluteusWeb.ClientSocket do
  @moduledoc "The client socket, authenticated on connect by the browser's session."

  use Phoenix.Socket

  alias PluteusWeb.Session

  channel "catalog", PluteusWeb.CatalogChannel
  channel "principal:*", PluteusWeb.PrincipalChannel

  @impl Phoenix.Socket
  def connect(_params, _socket, %{session: nil}), do: {:error, "unauthenticated"}

  def connect(_params, socket, %{session: session}) do
    case Session.principal(session) do
      {:ok, principal} ->
        {:ok,
         assign(socket,
           principal_id: principal.id,
           live_socket_id: Session.live_socket_id(session)
         )}

      {:error, :signed_out} ->
        {:error, "unauthenticated"}

      {:error, :retired} ->
        {:error, "retired"}
    end
  end

  @impl Phoenix.Socket
  def id(socket), do: socket.assigns.live_socket_id
end
