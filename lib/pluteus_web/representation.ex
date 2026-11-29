defmodule PluteusWeb.Representation do
  @moduledoc """
  Answers an entity URI's representation before the route it shares is reached.

  spec-10 §10.1 gives a res one address answering two things: the interface where the
  request asks for HTML, and spec-07 §4.1's representation otherwise. A route dispatches
  to one place, so the fork is here — the representation is answered and the request
  halted, leaving the route itself to the interface.

  That is what lets the interface be a `live` route, which is what lets a person reach a
  holding without the page being torn down and rebuilt around them.

  A path naming a kind and an identifier is forked on, and so is the findings surface,
  which spec-07 §4.1 makes a resource and §16.1 a surface on every page. So is a kind's
  collection where a mode is addressed at it — §9.2's Places is at `/places`, which is
  every place as spec-07 §4.1 lists them — since one address answers both. A mode is not
  a res, and a surface beneath a res answers no representation at all (§10.1), so
  neither is otherwise touched.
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

  # The refusals are the controller's whatever was asked for, so they answer as problem
  # documents here rather than as an error page on the way to a route. What it leaves
  # unsent is a live res asked for as the interface, which the route renders.
  defp forked(conn) do
    case EntityController.show(conn, conn.path_params) do
      %Plug.Conn{state: :unset} = conn -> conn
      answered -> halt(answered)
    end
  end
end
