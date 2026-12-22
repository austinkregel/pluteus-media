defmodule PluteusWeb.Negotiate do
  @moduledoc "Whether a request asked for the interface or the representation."

  @behaviour Plug

  import Plug.Conn

  @html "text/html"

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    asked = interface?(conn)

    conn
    |> assign(:interface?, asked)
    |> Phoenix.Controller.put_format(if asked, do: "html", else: "json")
  end

  @doc "Whether a request asked for the interface."
  @spec interface?(Plug.Conn.t()) :: boolean()
  def interface?(conn) do
    named_html?(conn) or @html in media_types(conn)
  end

  defp named_html?(conn) do
    fetch_query_params(conn).query_params["_format"] == "html"
  end

  defp media_types(conn) do
    conn
    |> get_req_header("accept")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&media_type/1)
  end

  defp media_type(value) do
    value |> String.split(";") |> hd() |> String.trim() |> String.downcase()
  end
end
