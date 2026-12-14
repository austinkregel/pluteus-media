defmodule PluteusWeb.Identify do
  @moduledoc """
  Attaches the principal to a rendered request, where the proxy has named one.

  The native API requires a principal of every request (spec-07 §3.4), and
  `PluteusWeb.ForwardAuth` refuses one without. A rendered surface answers a request
  that carries no identity. The licence obligation is in the interface (spec-10
  Annex A.8.1), and the design language is household-public.

  Three cases:

    * no secret header: the request did not come through the proxy. It renders with
      no principal.
    * a secret header that does not match, or matches with no identity: refused. It is
      not treated as absent.
    * a matching secret naming an admitted principal: attached.

  A refusal is a problem document, not a page.
  """

  @behaviour Plug

  import Plug.Conn

  alias PluteusWeb.ForwardAuth
  alias PluteusWeb.Problem

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    if ForwardAuth.secret_presented?(conn) do
      attach(conn)
    else
      assign(conn, :principal, nil)
    end
  end

  defp attach(conn) do
    case ForwardAuth.principal(conn.req_headers) do
      {:ok, principal} -> assign(conn, :principal, principal)
      {:error, type, detail} -> refuse(conn, type, detail)
    end
  end

  defp refuse(conn, type, detail) do
    conn
    |> Problem.send(status(type), %{
      type: Problem.type(type),
      title: type,
      detail: detail
    })
    |> halt()
  end

  # Statuses match those `ForwardAuth` answers. Any other reason raises.
  defp status("unauthenticated"), do: 401
  defp status("retired"), do: 403
end
