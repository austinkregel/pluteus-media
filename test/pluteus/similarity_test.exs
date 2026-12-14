defmodule Pluteus.SimilarityTest do
  @moduledoc """
  Songs that sound alike: spec-09 §3.1, §11.3, §15.2 and criteria 1, 3, 40, 61 and 62.
  """

  use Pluteus.DataCase, async: true

  import Pluteus.SimilarityFixtures

  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Similarity

  # Songs each sounding in the direction given, in degrees.
  defp library!(by_artist, angles) do
    songs = songs!(by_artist)
    sounding!(Map.new(angles, fn {title, degrees} -> {songs[title], degrees} end))
    songs
  end

  defp titles(near, songs) do
    by_id = Map.new(songs, fn {title, id} -> {id, title} end)

    Enum.map(near, fn
      {track, _similarity} -> by_id[track.id]
      track -> by_id[track.id]
    end)
  end

  describe "the songs nearest one" do
    setup do
      %{
        songs:
          library!(
            %{"One" => ["here", "near", "unmeasured"], "Two" => ["off", "away", "opposite"]},
            [{"here", 0}, {"near", 20}, {"off", 60}, {"away", 120}, {"opposite", 180}]
          )
      }
    end

    test "are in order, each with how similar it is, and never the song itself",
         %{songs: songs} do
      near = Similarity.nearest(songs["here"], 10)

      assert titles(near, songs) == ["near", "off", "away", "opposite"]

      similarities = Enum.map(near, &elem(&1, 1))
      assert similarities == Enum.sort(similarities, :desc)
      assert Enum.all?(similarities, &(&1 >= 0 and &1 <= 1))
    end

    test "are no more than asked for", %{songs: songs} do
      assert songs["here"] |> Similarity.nearest(2) |> titles(songs) == ["near", "off"]
      assert Similarity.nearest(songs["here"], 0) == []
    end

    test "are as near one way as the other", %{songs: songs} do
      [{_, there}] = Similarity.nearest(songs["here"], 1)
      back = Enum.find(Similarity.nearest(songs["near"], 10), &(elem(&1, 0).id == songs["here"]))

      assert_in_delta elem(back, 1), there, 1.0e-6
    end

    test "leave out one nothing is measured of, and there are none near it", %{songs: songs} do
      refute "unmeasured" in (songs["here"] |> Similarity.nearest(10) |> titles(songs))
      assert Similarity.nearest(songs["unmeasured"], 10) == []
    end

    test "leave out one in the recycle bin", %{songs: songs} do
      {:ok, _} = Lifecycle.recycle(songs["near"], Principals.system!().id)

      assert songs["here"] |> Similarity.nearest(10) |> titles(songs) ==
               ["off", "away", "opposite"]
    end
  end

  describe "one song held more than once" do
    test "is given once, by its work, by its sound, and by its name and nearly its sound" do
      songs =
        library!(
          %{
            "One" => ["here", "again", "Copy", "other"],
            "Two" => ["live", "opposite", "Far"],
            "Three" => ["copy", "COPY THAT", "far"]
          },
          [
            {"here", 0},
            {"again", 1},
            {"live", 40},
            {"Copy", 60},
            {"copy", 75},
            {"COPY THAT", 76},
            {"other", 100},
            {"opposite", 180},
            {"Far", 200},
            {"far", 290}
          ]
        )

      one_work!(songs["here"], songs["live"])

      given = songs["here"] |> Similarity.nearest(10) |> titles(songs)

      # As near as a copy under another name.
      refute "again" in given
      # Another recording of the song asked about.
      refute "live" in given
      # Fifteen degrees apart, and called the same but for case.
      assert "Copy" in given
      refute "copy" in given
      # As far from the first, and called something else.
      assert "COPY THAT" in given
      # Called the same, and nothing like each other.
      assert "Far" in given and "far" in given
    end
  end

  describe "songs to play after some" do
    test "hold no more of one artist than its share, and not the one song asked after" do
      titles = for n <- 1..6, do: "by one #{n}"

      songs =
        library!(
          %{"One" => titles, "Two" => ["by two"], "Three" => ["opposite"]},
          Enum.with_index(titles, fn title, n -> {title, n * 8} end) ++
            [{"by two", 90}, {"opposite", 200}]
        )

      # A fifth of five is one.
      after_one = songs["by one 1"] |> List.wrap() |> Similarity.radio(5) |> titles(songs)
      assert after_one == ["by one 2", "by two", "opposite"]

      # After an artist, its own songs may be among them, within its share.
      after_artist =
        titles |> Enum.map(&songs[&1]) |> Similarity.radio(10) |> titles(songs)

      assert [first, second, "by two", "opposite"] = after_artist
      assert first in titles and second in titles
    end

    test "after songs of two kinds, are near either" do
      songs =
        library!(
          %{
            "Both" => ["a1", "a2", "a3", "b1", "b2", "b3"],
            "Like A" => ["near a"],
            "Like B" => ["near b"],
            "Neither" => ["between"]
          },
          [
            {"a1", 0},
            {"a2", 6},
            {"a3", 12},
            {"b1", 180},
            {"b2", 186},
            {"b3", 192},
            {"near a", 18},
            {"near b", 198},
            {"between", 96}
          ]
        )

      own = ~w(a1 a2 a3 b1 b2 b3)
      given = own |> Enum.map(&songs[&1]) |> Similarity.radio(10) |> titles(songs)

      assert List.last(given) == "between"
      assert Enum.sort(given -- own) == ["between", "near a", "near b"]
    end

    test "are none where nothing is measured" do
      songs = songs!(%{"One" => ["quiet"]})
      assert Similarity.radio([songs["quiet"]], 5) == []
      assert Similarity.nearest(songs["quiet"], 5) == []
      assert Similarity.path(songs["quiet"], songs["quiet"], 5) == []
    end
  end

  describe "a way from one song to another" do
    setup do
      %{
        songs:
          library!(
            %{
              "One" => ["first", "step", "half", "last"],
              "Two" => ["past", "behind", "unmeasured"]
            },
            [
              {"first", 0},
              {"step", 30},
              {"half", 62},
              {"last", 90},
              {"past", 130},
              {"behind", 240}
            ]
          )
      }
    end

    test "begins at one, ends at the other, and only gets further from the first",
         %{songs: songs} do
      way = Similarity.path(songs["first"], songs["last"], 4)

      assert titles(way, songs) == ["first", "step", "half", "last"]
      assert [{_, beginning} | _] = way
      assert_in_delta beginning, 1.0, 1.0e-6

      similarities = Enum.map(way, &elem(&1, 1))
      assert similarities == Enum.sort(similarities, :desc)
    end

    test "is shorter than asked for where too few songs are between", %{songs: songs} do
      assert songs["first"] |> Similarity.path(songs["last"], 25) |> titles(songs) ==
               ["first", "step", "half", "last"]

      assert songs["first"] |> Similarity.path(songs["last"], 2) |> titles(songs) ==
               ["first", "last"]
    end

    test "from a song to itself is the song", %{songs: songs} do
      assert songs["first"] |> Similarity.path(songs["first"], 5) |> titles(songs) == ["first"]
    end

    test "is none where either end has not been measured", %{songs: songs} do
      assert Similarity.path(songs["first"], songs["unmeasured"], 5) == []
      assert Similarity.path(songs["unmeasured"], songs["last"], 5) == []
    end
  end

  # Both tracks embody recordings of the first one's work.
  defp one_work!(one, other) do
    Repo.update_all(
      from(x in Expression,
        join: e in Embodiment,
        on: e.expression_id == x.id,
        where: e.manifestation_id == ^other
      ),
      set: [work_id: work_of(one)]
    )
  end

  defp work_of(track_id) do
    Repo.one!(
      from x in Expression,
        join: e in Embodiment,
        on: e.expression_id == x.id,
        where: e.manifestation_id == ^track_id,
        select: x.work_id
    )
  end
end
