defmodule PluteusWeb.SubsonicCostTest do
  @moduledoc """
  What a list on the OpenSubsonic surface costs (spec-07 §6.3).

  A list is put in order by what it is ordered by, and only the albums and songs shown are
  read in full. Both halves are asserted of the queries themselves.

  Not async: the repo's telemetry is process-wide, so a test running beside this would put
  its own queries in the stream being counted.
  """

  use PluteusWeb.ConnCase, async: false

  import Pluteus.DataCase, only: [queries_during: 1]
  import Pluteus.IngestFixtures

  alias Pluteus.MusicFixtures

  # Each shows every album it lists.
  @lists [
    {"getAlbumList2", %{"type" => "random", "size" => "500"}},
    {"getAlbumList2", %{"type" => "newest", "size" => "500"}},
    {"getAlbumList2", %{"type" => "alphabeticalByName", "size" => "500"}},
    {"getAlbumList2", %{"type" => "alphabeticalByArtist", "size" => "500"}},
    {"getAlbumList2", %{"type" => "byGenre", "genre" => "Jazz", "size" => "500"}},
    {"getAlbumList2",
     %{"type" => "byYear", "fromYear" => "1950", "toYear" => "1970", "size" => "500"}},
    {"getRandomSongs", %{"size" => "500"}},
    {"getSongsByGenre", %{"genre" => "Jazz", "count" => "500"}},
    {"search3", %{"query" => "", "songCount" => "500", "albumCount" => "500"}},
    {"search3", %{"query" => "e", "songCount" => "500", "albumCount" => "500"}},
    {"getGenres", %{}},
    {"getArtists", %{}},
    {"getIndexes", %{}}
  ]

  setup %{conn: conn} do
    library = MusicFixtures.library!()

    %{"app_password" => key} =
      conn
      |> through_proxy("ada@example.test")
      |> post("/devices", %{"label" => "phone"})
      |> json_response(201)

    context = %{conn: via_proxy(conn), key: key, artist_id: library.artist_id}

    # The device's last use is recorded by its first request, which no later one repeats.
    call(context, "ping", %{})
    context
  end

  test "no list costs more for a library holding more", context do
    before = for {endpoint, params} <- @lists, do: cost(context, endpoint, params)
    more_albums!()
    after_more = for {endpoint, params} <- @lists, do: cost(context, endpoint, params)

    for {{endpoint, params}, one, many} <- Enum.zip([@lists, before, after_more]) do
      assert many == one,
             "#{endpoint} #{inspect(params)} ran #{one} queries for two albums, then #{many}"
    end
  end

  test "a list of albums or artists reads no file's reading whole", context do
    lists =
      Enum.filter(
        [{"getArtist", %{"id" => context.artist_id}} | @lists],
        fn {endpoint, _params} ->
          endpoint in ~w(getAlbumList2 getArtist getArtists getGenres getIndexes)
        end
      )

    for {endpoint, params} <- lists do
      whole =
        for query <- queries(context, endpoint, params), query =~ ~r/, a0."body" FROM/, do: query

      assert whole == [], "#{endpoint} #{inspect(params)} read a whole body: #{inspect(whole)}"
    end

    # And the pattern finds one where songs are shown.
    songs = queries(context, "getRandomSongs", %{"size" => "1"})
    assert Enum.any?(songs, &(&1 =~ ~r/, a0."body" FROM/))
  end

  defp more_albums! do
    inbox = inbox!()

    for number <- 1..4 do
      artist = "Another artist #{System.unique_integer([:positive])}"

      drop!(
        inbox,
        "#{artist}/1.flac",
        media!(:flac,
          tags: %{
            "album" => "Album #{number}",
            "album_artist" => artist,
            "artist" => artist,
            "title" => "Song #{number}",
            "genre" => "Jazz",
            "date" => "196#{number}"
          }
        )
      )
    end

    assert [_, _, _, _] = inbox |> acquire_settled!() |> acquired()
    place_all!(inbox)
  end

  defp cost(context, endpoint, params), do: length(queries(context, endpoint, params))

  defp queries(context, endpoint, params),
    do: queries_during(fn -> call(context, endpoint, params) end)

  defp call(context, endpoint, params) do
    body =
      context.conn
      |> get("/rest/#{endpoint}", Map.merge(params, %{"apiKey" => context.key, "f" => "json"}))
      |> json_response(200)
      |> Map.fetch!("subsonic-response")

    assert body["status"] == "ok", inspect(body["error"])
    body
  end
end
