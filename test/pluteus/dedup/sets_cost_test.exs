defmodule Pluteus.Dedup.SetsCostTest do
  @moduledoc "Query cost of reading what is held more than once."

  use Pluteus.DataCase, async: false

  import Pluteus.HeldTwiceFixtures

  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Sets

  test "§8.3 the cost of places and pairs does not grow with how many wait", %{actor: actor} do
    held_twice!(1, actor)
    few = costs()

    for number <- 2..8, do: held_twice!(number, actor)
    many = costs()

    assert Sets.counts() == %{
             places: 24,
             sets: 48,
             copies: 8 * (3 * 2 + 5 + 2 * 2),
             bytes: 8 * (3 + 4 + 2) * size(),
             pairs: 8
           }

    assert many == few
  end

  defp costs do
    %{places: [%{key: key} | _rest]} = Sets.places(%Profile{}, limit: 100)
    [pair | _rest] = Sets.pairs()

    for read <- [
          fn -> Sets.counts() end,
          fn -> Sets.places(%Profile{}, limit: 100) end,
          fn -> {:ok, _place} = Sets.place(key, %Profile{}) end,
          fn -> Sets.pairs() end,
          fn -> {:ok, _pair} = Sets.pair(pair.id) end
        ],
        do: length(queries_during(read))
  end

  defp held_twice!(number, actor) do
    series = series!("Series #{number}")

    for episode <- 1..3, season <- 1..2 do
      episode!(
        series,
        {season, episode},
        "Part #{episode} of #{season}",
        "shows/Series #{number}/Season #{season}/S0#{season}E0#{episode}.mkv",
        bytes: "episode #{number} #{episode}"
      )
    end

    for copy <- 1..5,
        do: held!("Film", "film", "films/#{number}/#{copy}.mkv", bytes: "film #{number}")

    for name <- ["First", "Second"] do
      album = album!("#{name} album #{number}")
      folder = "music/#{name} #{number}"
      track!(album, 1, "Anchor", "#{folder}/01.mp3", bytes: "track #{number}")
      cover!(album.manifestation, "#{folder}/cover.jpg", bytes: "cover #{number}")
    end

    [one, other] =
      for copy <- 1..2,
          do: held!("Almanac", "book", "books/#{number}/#{copy}.epub", bytes: "#{number} #{copy}")

    {:ok, _pair} = Dedup.propose(one.holding, other.holding, actor.id)
    Dedup.detect()
  end
end
