defmodule PluteusWeb.Device do
  @moduledoc "Which device the browser reaching the interface is, from its cookie and headers."

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Principals
  alias PluteusWeb.Browser

  @cookie "pluteus_device"

  @age 94_608_000

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%{assigns: %{principal: principal}} = conn, _opts) do
    case Principals.device_for_browser(principal, claimed(conn), label(conn)) do
      {:ok, device} ->
        conn |> assign(:device_id, device.id) |> remember(device)

      {:revoked, device} ->
        conn
        |> assign(:device_id, nil)
        |> assign(:device_revoked, device.label)
    end
  end

  @doc "The name of the cookie the device is remembered in."
  @spec cookie() :: String.t()
  def cookie, do: @cookie

  defp claimed(conn) do
    conn = fetch_cookies(conn)

    case Ecto.UUID.cast(conn.cookies[@cookie] || "") do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp remember(conn, device) do
    put_resp_cookie(conn, @cookie, device.id,
      max_age: @age,
      same_site: "Lax",
      http_only: true
    )
  end

  defp label(conn) do
    user_agent = header(conn, "user-agent")
    browser = Browser.name(header(conn, "sec-ch-ua"), user_agent)

    case Browser.system(header(conn, "sec-ch-ua-platform"), user_agent) do
      nil -> "#{browser} at #{address(conn)}"
      system -> "#{browser} on #{system} at #{address(conn)}"
    end
  end

  defp address(conn) do
    header(conn, "x-real-ip") || conn.remote_ip |> :inet.ntoa() |> to_string()
  end

  defp header(conn, name) do
    case get_req_header(conn, name) do
      [value | _rest] -> value
      [] -> nil
    end
  end
end
