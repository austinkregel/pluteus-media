defmodule PluteusWeb.Subsonic.Similar do
  @moduledoc """
  The endpoints answering with songs that sound alike (spec-09 §15.2): `getSimilarSongs`
  and `getSimilarSongs2`, and the `sonicSimilarity` extension's `getSonicSimilarTracks` and
  `findSonicPath`.

  Which songs are given, and in what order, does not depend on who asks.
  """

  alias Pluteus.Music
  alias Pluteus.Music.Shelf
  alias Pluteus.Similarity
  alias PluteusWeb.Subsonic.Request
  alias PluteusWeb.Subsonic.Response
  alias PluteusWeb.Subsonic.Shape

  @endpoints ~w(getSimilarSongs getSimilarSongs2 getSonicSimilarTracks findSonicPath)

  @behaviour PluteusWeb.Subsonic.Surface

  @impl true
  @spec endpoints() :: [String.t()]
  def endpoints, do: @endpoints

  @impl true
  @spec operations(String.t()) :: [atom()]
  def operations(endpoint) when endpoint in @endpoints, do: [:read_catalog]

  @impl true
  @spec handle(String.t(), Plug.Conn.t()) :: Plug.Conn.t()
  def handle(endpoint, conn) do
    case answer(endpoint, conn) do
      {:ok, key, body} -> Response.ok(conn, key, body)
      {:error, code, message} -> Response.error(conn, code, message)
    end
  end

  defp answer("getSimilarSongs", conn) do
    with {:ok, count} <- Request.integer(conn, "count", 50, 0..500),
         {:ok, id} <- Request.id(conn, "id"),
         {:ok, song_ids} <- first_of([&song/2, &album/2, &artist/2], conn, id) do
      {:ok, "similarSongs", %{"song" => radio(conn, song_ids, count)}}
    end
  end

  defp answer("getSimilarSongs2", conn) do
    with {:ok, count} <- Request.integer(conn, "count", 50, 0..500),
         {:ok, id} <- Request.id(conn, "id"),
         {:ok, song_ids} <- first_of([&artist/2], conn, id) do
      {:ok, "similarSongs2", %{"song" => radio(conn, song_ids, count)}}
    end
  end

  defp answer("getSonicSimilarTracks", conn) do
    with {:ok, count} <- Request.integer(conn, "count", 10, 0..500),
         {:ok, id} <- live_song(conn, "id") do
      {:ok, "sonicMatch", matches(conn, Similarity.nearest(id, count))}
    end
  end

  defp answer("findSonicPath", conn) do
    with {:ok, count} <- Request.integer(conn, "count", 25, 2..500),
         {:ok, from} <- live_song(conn, "startSongId"),
         {:ok, to} <- live_song(conn, "endSongId") do
      {:ok, "sonicMatch", matches(conn, Similarity.path(from, to, count))}
    end
  end

  # --- What an identifier names ---------------------------------------------------

  # The songs the first of the readings given finds under the identifier.
  defp first_of(readings, conn, id) do
    case Enum.find_value(readings, & &1.(conn, id)) do
      nil -> Request.not_found(id)
      song_ids -> {:ok, song_ids}
    end
  end

  defp song(_conn, id), do: if(Shelf.placed([id]) != [], do: [id])

  defp album(_conn, id) do
    if Shelf.albums_among([id]) != [], do: ids(Shelf.tracks([id]))
  end

  defp artist(conn, id) do
    profile = Request.profile(conn)
    if Music.artist(id, profile), do: ids(Music.tracks_by([id], profile))
  end

  defp live_song(conn, key) do
    with {:ok, id} <- Request.id(conn, key),
         {:ok, _song_ids} <- first_of([&song/2], conn, id),
         do: {:ok, id}
  end

  defp ids(tracks), do: Enum.map(tracks, & &1.id)

  # --- What is answered -----------------------------------------------------------

  defp radio(conn, song_ids, count), do: songs(conn, Similarity.radio(song_ids, count))

  defp matches(conn, near) do
    {tracks, similarities} = Enum.unzip(near)

    Enum.zip_with(songs(conn, tracks), similarities, fn song, similarity ->
      %{"entry" => song, "similarity" => similarity}
    end)
  end

  defp songs(conn, tracks) do
    context = Shape.context(conn, ids(tracks))

    tracks
    |> Music.on_albums(Request.profile(conn))
    |> Enum.map(fn {song, album} -> Shape.song(song, album, context) end)
  end
end
