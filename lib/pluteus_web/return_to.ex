defmodule PluteusWeb.ReturnTo do
  @moduledoc "The page a detour returns a browser to, which is always one of this deployment's."

  @doc "A detour's address, carrying the page the request asked for."
  @spec carried(Plug.Conn.t(), String.t()) :: String.t()
  def carried(conn, detour), do: detour <> "?return_to=" <> URI.encode_www_form(asked(conn))

  @doc "A stated page as a path on this deployment, or its first page."
  @spec local(term()) :: String.t()
  def local("/" <> rest), do: "/" <> String.trim_leading(rest, "/")
  def local(_elsewhere_or_absent), do: "/"

  defp asked(%{request_path: path, query_string: ""}), do: path
  defp asked(%{request_path: path, query_string: query}), do: path <> "?" <> query
end
