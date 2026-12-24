defmodule PluteusWeb.StoredBytes do
  @moduledoc "Serves bytes from primary storage, with byte ranges."

  import Plug.Conn

  alias Pluteus.Storage

  @doc "Serves what lies at a storage location."
  @spec send_stored(Plug.Conn.t(), String.t(), keyword()) :: Plug.Conn.t()
  def send_stored(conn, location, opts) do
    path = Storage.path(location)
    size = File.stat!(path).size

    conn =
      conn
      |> put_resp_content_type(Keyword.fetch!(opts, :content_type), nil)
      |> put_resp_header("accept-ranges", "bytes")
      |> put_resp_header("etag", ~s("#{Keyword.fetch!(opts, :etag)}"))

    case range(get_req_header(conn, "range"), size) do
      :whole ->
        send_file(conn, 200, path)

      {:ok, first, last} ->
        conn
        |> put_resp_header("content-range", "bytes #{first}-#{last}/#{size}")
        |> send_file(206, path, first, last - first + 1)

      :unsatisfiable ->
        conn
        |> put_resp_header("content-range", "bytes */#{size}")
        |> send_resp(416, "")
    end
  end

  defp range([header], size) do
    case Regex.run(~r/\Abytes=(\d*)-(\d*)\z/, header) do
      [_, "", ""] ->
        :whole

      [_, "", suffix] ->
        suffix_range(String.to_integer(suffix), size)

      [_, first, ""] ->
        bounded(String.to_integer(first), size - 1, size)

      [_, first, last] ->
        bounded(String.to_integer(first), min(String.to_integer(last), size - 1), size)

      nil ->
        :whole
    end
  end

  defp range(_absent_or_several, _size), do: :whole

  defp suffix_range(0, _size), do: :unsatisfiable
  defp suffix_range(length, size), do: bounded(max(size - length, 0), size - 1, size)

  defp bounded(first, last, size) when first < size and first <= last, do: {:ok, first, last}
  defp bounded(_first, _last, _size), do: :unsatisfiable
end
