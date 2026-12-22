defmodule PluteusWeb.Device do
  @moduledoc "Which device the browser reaching the interface is, from its cookie and headers."

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Principals

  @cookie "pluteus_device"

  @age 94_608_000

  @greased ["Not.A/Brand", "Not;A=Brand", "Not)A;Brand", "Not=A?Brand", "Not A;Brand"]

  @compatibility ["Safari/537.36", "Mobile"]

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
    "#{client(conn)} at #{address(conn)}"
  end

  defp client(conn) do
    case {brand(conn), header(conn, "sec-ch-ua-platform")} do
      {nil, _platform} -> stated(conn)
      {brand, nil} -> brand
      {brand, platform} -> "#{brand} on #{unquoted(platform)}"
    end
  end

  defp brand(conn) do
    with hint when is_binary(hint) <- header(conn, "sec-ch-ua") do
      hint
      |> String.split(",")
      |> Enum.map(&(&1 |> String.split(";") |> hd() |> String.trim() |> unquoted()))
      |> Enum.find(&(&1 not in @greased and &1 != ""))
    end
  end

  defp stated(conn) do
    case header(conn, "user-agent") do
      nil ->
        "A client naming itself nothing"

      agent ->
        agent
        |> String.split()
        |> Enum.reject(&(String.starts_with?(&1, "(") or &1 in @compatibility))
        |> List.last()
        |> case do
          nil -> "A client naming itself nothing"
          token -> token
        end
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

  defp unquoted(value), do: String.trim(value, "\"")
end
