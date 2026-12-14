defmodule PluteusWeb.Subsonic.Scanning do
  @moduledoc """
  The library scanning endpoints of spec-07 §6.3: whether the library roots are being
  walked for new files, and asking for them to be.

  A pass only reads what the household's shares hold, and runs on a schedule whether or
  not anyone asks, so asking for one early needs no more granted than reading the catalog
  does.
  """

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

  # `folderCount` and `lastScan` are Navidrome's additions to the protocol, which clients
  # read of any server. A folder is an album, the directory that holds songs (§6.4).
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
