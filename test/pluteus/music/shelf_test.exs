defmodule Pluteus.Music.ShelfTest do
  @moduledoc """
  What the music library is ordered, filtered and counted by (spec-07 §6.4), over files
  placed by the real pipeline.
  """

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog.Profile
  alias Pluteus.Lifecycle
  alias Pluteus.Music
  alias Pluteus.Music.Shelf
  alias Pluteus.Principals

  setup do
    %{inbox: inbox!(), artist: "An artist #{System.unique_integer([:positive])}"}
  end

  describe "what a track's file says of it" do
    test "genres and a year, from whichever block the format keeps its tags on", context do
      # A release is in one format, so each of these is an album of its own.
      tracks =
        context
        |> placed!(
          for {recipe, number} <- [flac: 1, mp3: 2, opus: 3] do
            {"#{number}.#{recipe}",
             media!(recipe,
               tags:
                 tags(context, %{
                   "track" => "#{number}",
                   "genre" => "Genre #{number}; Every",
                   "date" => "196#{number}-03-02"
                 })
             )}
          end
        )
        |> Shelf.tracks()
        |> Enum.sort_by(& &1.position)

      described = Shelf.described(tracks)

      assert for(track <- tracks, do: Map.take(described[track.id], [:genres, :year])) == [
               %{genres: ["Genre 1", "Every"], year: 1961},
               %{genres: ["Genre 2", "Every"], year: 1962},
               %{genres: ["Genre 3", "Every"], year: 1963}
             ]
    end

    test "a stretch of a release's one file has that file's genre and its own length",
         context do
      [album_id] =
        placed!(context, [
          {"album.flac", media!(:flac, duration: 6, tags: tags(context, %{"genre" => "Modal"}))},
          {"album.cue",
           """
           TITLE "An album"
           PERFORMER "#{context.artist}"
           FILE "album.flac" WAVE
             TRACK 01 AUDIO
               TITLE "First"
               INDEX 01 00:00:00
             TRACK 02 AUDIO
               TITLE "Second"
               INDEX 01 00:04:00
           """}
        ])

      tracks = Shelf.tracks([album_id])
      described = Shelf.described(tracks)

      assert for(track <- tracks, do: Map.take(described[track.id], [:genres, :duration_s])) == [
               %{genres: ["Modal"], duration_s: 4},
               %{genres: ["Modal"], duration_s: 2}
             ]
    end

    test "a file naming nothing has no genre and no year", context do
      [album_id] = placed!(context, [{"1.flac", media!(:flac, tags: tags(context, %{}))}])
      [track] = Shelf.tracks([album_id])

      assert %{genres: [], year: nil, duration_s: seconds} = Shelf.described([track])[track.id]
      assert is_integer(seconds)
    end
  end

  describe "an album in a list" do
    test "is the album read with its songs, counted", context do
      [album_id] =
        placed!(
          context,
          for number <- 1..3 do
            {"#{number}.flac",
             media!(:flac,
               duration: number,
               tags:
                 tags(context, %{
                   "track" => "#{number}",
                   "genre" => "Genre #{number}",
                   "date" => "1964"
                 })
             )}
          end
        )

      [listing] = Music.listings([album_id], %Profile{})

      assert listing == Music.listing(Music.album(album_id, %Profile{}))

      assert %{
               song_count: 3,
               duration_s: 6,
               year: 1964,
               genres: ["Genre 1", "Genre 2", "Genre 3"],
               artists: [%{name: name}]
             } = listing

      assert name == context.artist
    end
  end

  describe "only what is live" do
    test "a recycled track is on no album, and a recycled album is none", context do
      [album_id] =
        placed!(
          context,
          for(
            n <- 1..2,
            do: {"#{n}.flac", media!(:flac, tags: tags(context, %{"track" => "#{n}"}))}
          )
        )

      [first, second] = Shelf.tracks([album_id])
      assert Shelf.placed([second.id, first.id]) == Enum.sort_by([first, second], & &1.id)

      {:ok, _} = Lifecycle.recycle(first.id, Principals.system!().id)
      assert Shelf.tracks([album_id]) == [second]
      assert Shelf.placed([first.id, second.id]) == [second]

      {:ok, _} = Lifecycle.recycle(album_id, Principals.system!().id)
      assert Shelf.albums_among([album_id]) == []
      refute album_id in Shelf.album_ids()
      assert Shelf.placed([second.id]) == []
    end
  end

  defp tags(context, more) do
    number = System.unique_integer([:positive])

    Map.merge(
      %{
        "album" => "An album by #{context.artist}",
        "album_artist" => context.artist,
        "artist" => context.artist,
        "title" => "Song #{number}"
      },
      more
    )
  end

  # The albums the files are placed as, each file in one directory.
  defp placed!(%{inbox: inbox} = context, files) do
    for {name, bytes} <- files, do: drop!(inbox, "music/#{context.artist}/#{name}", bytes)

    inbox |> acquire_settled!() |> acquired()
    place_all!(inbox)

    Shelf.album_ids()
  end
end
