defmodule PluteusWeb.Subsonic.CrossOrigin do
  @moduledoc """
  Lets a music app that is a page in a browser, at an address of its own, read what the
  OpenSubsonic surface answers (spec-07 §6.1).

  Every origin is allowed. A browser adds nothing to these requests by itself: the app
  password is in the request, put there by the app, and the wildcard refuses cookies. So
  a page that has no app password is answered what anybody without one is.

  A browser asks first, with `OPTIONS`, before a request whose headers or body it does
  not consider simple. That question carries no credential and is answered here.
  """

  @behaviour Plug

  import Plug.Conn

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "OPTIONS"} = conn, _opts) do
    conn
    |> allow()
    |> put_resp_header("access-control-allow-methods", "GET, POST")
    |> put_resp_header("access-control-allow-headers", "*")
    |> put_resp_header("access-control-max-age", "86400")
    |> send_resp(204, "")
    |> halt()
  end

  def call(conn, _opts), do: allow(conn)

  defp allow(conn) do
    conn
    |> put_resp_header("access-control-allow-origin", "*")
    |> put_resp_header("access-control-expose-headers", "accept-ranges, content-range, etag")
  end
end
