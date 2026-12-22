defmodule PluteusWeb.SubsonicSimilarTest do
  @moduledoc "Similar and sonically matched songs on OpenSubsonic."

  use PluteusWeb.ConnCase, async: true

  import Pluteus.SimilarityFixtures

  alias Pluteus.Catalog.Profile
  alias Pluteus.Music

  setup %{conn: conn} do
    songs =
      songs!(%{
        "One" => ["here", "near", "unmeasured"],
        "Two" => ["off", "away"],
        "Three" => ["opposite"]
      })

    angles = %{"here" => 0, "near" => 25, "off" => 60, "away" => 110, "opposite" => 190}
    sounding!(Map.new(angles, fn {title, degrees} -> {songs[title], degrees} end))

    {_song, album} = Music.song(songs["here"], %Profile{})

    %{
      conn: via_proxy(conn),
      key: key(conn, "ada@example.test"),
      songs: songs,
      album_id: album.id,
      artist_id: hd(album.artists).id
    }
  end

  test "spec-09 §15.2 criterion 63 similar songs answer for a song, an album and an artist",
       context do
    %{songs: songs, album_id: album_id, artist_id: artist_id} = context

    after_song = similar(context, "getSimilarSongs", songs["here"])
    assert hd(after_song)["title"] == "near"
    refute "here" in titles(after_song)
    assert hd(after_song)["id"] == songs["near"]

    after_album = similar(context, "getSimilarSongs", album_id)
    assert titles(after_album) == titles(similar(context, "getSimilarSongs", artist_id))
    assert "here" in titles(after_album)

    assert similar(context, "getSimilarSongs2", artist_id) == after_album
  end

  test "spec-09 §15.2 criterion 61 sonically similar tracks carry how similar they are",
       context do
    body =
      call(context, "getSonicSimilarTracks", %{"id" => context.songs["here"], "count" => "2"})

    assert [
             %{"entry" => first, "similarity" => nearest},
             %{"entry" => second, "similarity" => next}
           ] =
             body["sonicMatch"]

    assert [first["title"], second["title"]] == ["near", "off"]
    assert 1 >= nearest and nearest > next and next >= 0
  end

  test "spec-09 §15.2 criterion 61 a sonic path begins at one song and ends at the other",
       context do
    params = %{"startSongId" => context.songs["here"], "endSongId" => context.songs["away"]}
    way = call(context, "findSonicPath", params)["sonicMatch"]

    assert Enum.map(way, & &1["entry"]["title"]) == ["here", "near", "off", "away"]
    assert_in_delta hd(way)["similarity"], 1.0, 1.0e-6
  end

  test "spec-09 §15.2 criterion 62 a song nothing has been measured of has nothing like it",
       context do
    id = context.songs["unmeasured"]

    assert similar(context, "getSimilarSongs", id) == []
    assert call(context, "getSonicSimilarTracks", %{"id" => id})["sonicMatch"] == []

    assert call(context, "findSonicPath", %{
             "startSongId" => id,
             "endSongId" => context.songs["here"]
           })["sonicMatch"] == []
  end

  test "spec-09 §15.2 criterion 2 whoever asks is given the same songs in the same order",
       context do
    other = %{context | key: key(build_conn(), "grace@example.test")}
    id = context.songs["here"]

    call(other, "scrobble", %{"id" => context.songs["opposite"]})

    assert titles(similar(context, "getSimilarSongs", id)) ==
             titles(similar(other, "getSimilarSongs", id))
  end

  test "spec-09 §15.2 an identifier naming nothing the endpoint reads, and a count out of range, are refused",
       context do
    song = context.songs["here"]

    assert error(context, "getSimilarSongs", %{"id" => Ecto.UUID.generate()}) == 70
    assert error(context, "getSimilarSongs", %{}) == 10
    assert error(context, "getSimilarSongs2", %{"id" => song}) == 70
    assert error(context, "getSonicSimilarTracks", %{"id" => context.album_id}) == 70
    assert error(context, "findSonicPath", %{"startSongId" => song}) == 10

    ends = %{"startSongId" => song, "endSongId" => song}
    assert error(context, "findSonicPath", Map.put(ends, "count", "1")) == 0
  end

  defp key(conn, subject) do
    conn
    |> through_proxy(subject)
    |> post("/devices", %{"label" => "phone"})
    |> json_response(201)
    |> Map.fetch!("app_password")
  end

  defp titles(songs), do: Enum.map(songs, & &1["title"])

  defp similar(context, "getSimilarSongs", id),
    do: call(context, "getSimilarSongs", %{"id" => id})["similarSongs"]["song"]

  defp similar(context, "getSimilarSongs2", id),
    do: call(context, "getSimilarSongs2", %{"id" => id})["similarSongs2"]["song"]

  defp call(context, endpoint, params) do
    body = envelope(context, endpoint, params)
    assert body["status"] == "ok", "#{endpoint}: #{inspect(body["error"])}"
    body
  end

  defp error(context, endpoint, params) do
    body = envelope(context, endpoint, params)
    assert body["status"] == "failed"
    body["error"]["code"]
  end

  defp envelope(context, endpoint, params) do
    context.conn
    |> get("/rest/#{endpoint}", Map.merge(params, %{"apiKey" => context.key, "f" => "json"}))
    |> json_response(200)
    |> Map.fetch!("subsonic-response")
  end
end
