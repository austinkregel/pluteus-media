defmodule PluteusWeb.Subsonic.CrossOrigin do
  @moduledoc "Lets a browser-hosted music app read the OpenSubsonic surface across origins."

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
