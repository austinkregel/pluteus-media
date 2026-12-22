defmodule PluteusWeb.Subsonic.Scanning do
  @moduledoc "The library scanning endpoints: scan status and starting a scan."

  alias Pluteus.Library.Scan
  alias Pluteus.Music.Shelf
  alias PluteusWeb.Subsonic.Response
  alias PluteusWeb.Subsonic.Shape

  @endpoints ~w(getScanStatus startScan)

  @behaviour PluteusWeb.Subsonic.Surface

  @impl true
  @spec endpoints() :: [String.t()]
  def endpoints, do: @endpoints

  @impl true
  @spec operations(String.t()) :: [atom()]
  def operations(endpoint) when endpoint in @endpoints, do: [:read_catalog]

  @impl true
  @spec handle(String.t(), Plug.Conn.t()) :: Plug.Conn.t()
  def handle("getScanStatus", conn), do: Response.ok(conn, "scanStatus", status())

  def handle("startScan", conn) do
    :ok = Scan.start()
    Response.ok(conn, "scanStatus", status())
  end

  defp status do
    album_ids = Shelf.album_ids()

    %{
      "scanning" => Scan.running?(),
      "count" => album_ids |> Shelf.tracks() |> length(),
      "folderCount" => length(album_ids),
      "lastScan" => Shape.timestamp(Scan.last_finished())
    }
  end
end
