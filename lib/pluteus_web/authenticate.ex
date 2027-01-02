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
      else: refuse_unauthenticated(conn, "no one is signed in")
  end

  @doc "Answers 401 with the scheme an app password is presented in, and halts."
  @spec refuse_unauthenticated(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def refuse_unauthenticated(conn, detail) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> refuse(401, "unauthenticated", detail)
  end

  defp refuse(conn, status, type, detail) do
    conn
    |> Problem.send(status, %{type: Problem.type(type), title: type, detail: detail})
    |> halt()
  end
end
