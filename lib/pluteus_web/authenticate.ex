defmodule PluteusWeb.Authenticate do
  @moduledoc "Admits a request only from a signed-in session, and attaches its principal."

  @behaviour Plug

  import Plug.Conn

  alias PluteusWeb.Negotiate
  alias PluteusWeb.Problem
  alias PluteusWeb.ReturnTo
  alias PluteusWeb.Session

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    session = get_session(conn)

    case Session.principal(session) do
      {:ok, principal} ->
        conn
        |> assign(:principal, principal)
        |> assign(:identity, Session.identity(session))

      {:error, :retired} ->
        refuse(conn, 403, "retired", "this principal has been removed from the household")

      {:error, :signed_out} ->
        ask(conn)
    end
  end

  defp ask(conn) do
    if conn.method in ["GET", "HEAD"] and Negotiate.interface?(conn),
      do:
        conn |> Phoenix.Controller.redirect(to: ReturnTo.carried(conn, "/auth/sign-in")) |> halt(),
      else: refuse(conn, 401, "unauthenticated", "no one is signed in")
  end

  defp refuse(conn, status, type, detail) do
    conn
    |> Problem.send(status, %{type: Problem.type(type), title: type, detail: detail})
    |> halt()
  end
end
