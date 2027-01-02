defmodule PluteusWeb.AuthenticateClient do
  @moduledoc "Admits a native API request by the app password in its header, or else by its session."

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Authorization
  alias Pluteus.Principals
  alias PluteusWeb.Authenticate
  alias PluteusWeb.Native
  alias PluteusWeb.Negotiate
  alias PluteusWeb.Problem

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    if Negotiate.interface?(conn),
      do: Authenticate.call(conn, []),
      else: admit(conn, presented(conn))
  end

  defp presented(conn) do
    get_req_header(conn, "x-api-key") ++
      (conn |> get_req_header("authorization") |> Enum.flat_map(&bearer/1))
  end

  defp bearer(authorization) do
    with [scheme, password] <- String.split(authorization, " ", parts: 2),
         "bearer" <- String.downcase(scheme) do
      [String.trim(password)]
    else
      _another_scheme -> []
    end
  end

  defp admit(conn, []), do: Authenticate.call(conn, [])

  defp admit(conn, [password]) do
    case Principals.for_app_password(password) do
      {:ok, signed_in} -> conn |> acting_as(signed_in) |> within_grant()
      {:error, :invalid} -> Authenticate.refuse_unauthenticated(conn, "no such app password")
    end
  end

  defp admit(conn, _several),
    do: conn |> Native.invalid("more than one app password is presented") |> halt()

  defp acting_as(conn, %{principal: principal, device: device, credential: credential}) do
    conn
    |> assign(:principal, principal)
    |> assign(:device, device)
    |> assign(:credential, credential)
  end

  defp within_grant(conn) do
    case Native.opened_by(conn.method, conn.path_info) do
      nil ->
        refuse(conn, %{detail: "no app password opens this"})

      operation ->
        if Authorization.granted?(conn.assigns.credential, operation),
          do: conn,
          else:
            refuse(conn, %{
              detail: "this app password does not grant #{operation}",
              operation: operation
            })
    end
  end

  defp refuse(conn, fields) do
    conn
    |> Problem.send(
      403,
      Map.merge(%{type: Problem.type("not-granted"), title: "not-granted"}, fields)
    )
    |> halt()
  end
end
