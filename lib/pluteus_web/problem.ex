defmodule PluteusWeb.Problem do
  @moduledoc "Problem details responses, or the error page where the request asked for the interface."

  import Plug.Conn

  alias PluteusWeb.ErrorHTML
  alias PluteusWeb.Negotiate

  @doc "An absolute URI naming a problem type this system defines."
  @spec type(String.t()) :: String.t()
  def type(name), do: PluteusWeb.Endpoint.url() <> "/problems/" <> name

  @spec send(Plug.Conn.t(), pos_integer(), map()) :: Plug.Conn.t()
  def send(conn, status, fields) do
    if Negotiate.interface?(conn),
      do: page(conn, status),
      else: details(conn, status, fields)
  end

  defp page(conn, status) do
    body = Phoenix.Template.render_to_iodata(ErrorHTML, Integer.to_string(status), "html", %{})

    conn
    |> put_resp_content_type("text/html")
    |> send_resp(status, body)
  end

  defp details(conn, status, fields) do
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
