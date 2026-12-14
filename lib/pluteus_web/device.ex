defmodule PluteusWeb.Device do
  @moduledoc """
  Which device the browser reaching the interface is ([spec-01] §11.4).

  A position, a play queue and an event are keyed by device. A surface that can play
  needs a device before it renders its controls. The browser profile is the device, as
  for the surface declaration (§4.4); a cookie beside that one carries which.

  A revoked enrolment stays revoked. The connection is marked `device_revoked` and no
  device id is assigned.

  ## The label is the client's own statement, and the address the proxy's

  A device's label is derived, as there is no route to rename one (spec-07 §3.2). With
  Client Hints, the label is the client's own statement of its brand and platform.
  Without them, the label is the last product token of the user agent. That token is a
  convention, not a guarantee. A client that states nothing usable is labelled as having
  stated nothing.

  The address comes from `x-real-ip`, which the proxy sets from the connection it accepted.
  `x-forwarded-for` is not used: a browser may send that header itself and the proxy
  appends to it, so its leading entries are the client's own claim.

  A label is a display string, not an identifier. A changed address leaves the label stale.
  """

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Principals

  @cookie "pluteus_device"

  # Cookie lifetime in seconds: three years.
  @age 94_608_000

  # Padding brands in `sec-ch-ua`, skipped when reading the list.
  @greased ["Not.A/Brand", "Not;A=Brand", "Not)A;Brand", "Not=A?Brand", "Not A;Brand"]

  # Compatibility tokens that Chromium-based browsers add to the user agent: `Safari/537.36`,
  # and `Mobile` on a phone. Safari's own token is not one of these.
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

  @doc """
  The name of the cookie the device is remembered in.
  """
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

  # An entry of `sec-ch-ua` is `"Brand";v="140"`.
  defp brand(conn) do
    with hint when is_binary(hint) <- header(conn, "sec-ch-ua") do
      hint
      |> String.split(",")
      |> Enum.map(&(&1 |> String.split(";") |> hd() |> String.trim() |> unquoted()))
      |> Enum.find(&(&1 not in @greased and &1 != ""))
    end
  end

  # Without Client Hints: the last product token of the user agent that is neither a
  # parenthesised section nor a compatibility token. A client with none has said nothing.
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
