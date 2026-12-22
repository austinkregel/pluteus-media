defmodule PluteusWeb.Problem do
  @moduledoc "Problem details responses."

  import Plug.Conn

  @doc "An absolute URI naming a problem type this system defines."
  @spec type(String.t()) :: String.t()
  def type(name), do: PluteusWeb.Endpoint.url() <> "/problems/" <> name

  @spec send(Plug.Conn.t(), pos_integer(), map()) :: Plug.Conn.t()
  def send(conn, status, fields) do
    body =
      Map.merge(
        %{status: status, instance: conn.request_path},
        fields
      )

    conn
    |> put_resp_content_type("application/problem+json")
    |> send_resp(status, Jason.encode!(body))
  end
end
