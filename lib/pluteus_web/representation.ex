defmodule PluteusWeb.Representation do
  @moduledoc "Answers an entity URI's representation before the route it shares is reached."

  import Plug.Conn

  alias PluteusWeb.EntityController
  alias PluteusWeb.FindingController
  alias PluteusWeb.Native

  def init(opts), do: opts

  def call(%Plug.Conn{path_info: ["findings"]} = conn, _opts) do
    if conn.assigns[:interface?],
      do: conn,
      else: conn |> FindingController.index(conn.path_params) |> halt()
  end

  def call(%Plug.Conn{path_info: [_collection]} = conn, _opts) do
    kind = Native.collection_at(conn.path_info)

    if kind == nil or conn.assigns[:interface?],
      do: conn,
      else: conn |> assign(:kind, kind) |> EntityController.index(conn.params) |> halt()
  end

  def call(conn, _opts) do
    case Native.kind_at(conn.path_info) do
      nil -> conn
      kind -> forked(assign(conn, :kind, kind))
    end
  end

  defp forked(conn) do
    case EntityController.show(conn, conn.path_params) do
      %Plug.Conn{state: :unset} = conn -> conn
      answered -> halt(answered)
    end
  end
end
