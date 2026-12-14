defmodule PluteusWeb.Representation do
  @moduledoc """
  Answers an entity URI's representation before the route it shares is reached.

  A res has one address answering two things (spec-10 §10.1): the interface for an HTML
  request, and the spec-07 §4.1 representation otherwise. A route dispatches to one place,
  so the fork is here. The representation is answered and the request halted; otherwise
  the route renders the interface.

  Forked on:

    * a path naming a kind and an identifier;
    * the findings surface (spec-07 §4.1, §16.1);
    * a kind's collection where a mode is addressed at it. §9.2's Places is at `/places`,
      which lists every place (spec-07 §4.1).

  A mode is not a res, and a surface beneath a res answers no representation (§10.1).
  Other paths are not touched.
  """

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

  # Refusals from the controller are answered here as problem documents. A live res asked
  # for as the interface is left unsent for the route to render.
  defp forked(conn) do
    case EntityController.show(conn, conn.path_params) do
      %Plug.Conn{state: :unset} = conn -> conn
      answered -> halt(answered)
    end
  end
end
