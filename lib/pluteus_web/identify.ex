defmodule PluteusWeb.Identify do
  @moduledoc "Attaches the principal to a rendered request, where the proxy has named one."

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

  defp status("unauthenticated"), do: 401
  defp status("retired"), do: 403
end
