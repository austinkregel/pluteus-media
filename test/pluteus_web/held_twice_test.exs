defmodule PluteusWeb.HeldTwiceTest do
  @moduledoc "How a place where files are held more than once is said, and what deciding it does."

  use ExUnit.Case, async: true

  import PluteusWeb.ConnCase, only: [isolated: 1]

  alias Pluteus.Lifecycle
  alias PluteusWeb.HeldTwice

  @days Lifecycle.window_days()

  describe "spec-10 §16.1. Numbers are a short list" do
    test "three or more in a row are a range, and two are not" do
      assert HeldTwice.numbers([1]) == "1"
      assert HeldTwice.numbers([1, 2]) == "1 and 2"
      assert HeldTwice.numbers([12, 1, 2, 6, 7, 8, 9, 10, 11, 2]) == "1, 2 and 6–12"
      assert HeldTwice.numbers([1, 2, 3, 5]) == "1–3 and 5"
      assert HeldTwice.numbers([1, 3, 5]) == "1, 3 and 5"
    end
  end

  describe "spec-10 §16.1. A side is called what tells it from the others" do
    test "seasons of one series are called by season" do
      place = seasons([1, 3], [1])

      assert HeldTwice.title(place) == "Copper Tides"
      assert ["Season 1", "Season 3"] = labels(place)
    end

    test "a place wholly in one season says the season in its title, and its folders are its sides" do
      place = folders(["Tides", "Tides (again)"], [1, 2])

      assert HeldTwice.title(place) == "Copper Tides, Season 1"
      assert ["shows/Tides", "shows/Tides (again)"] = labels(place)
    end

    test "one file under two names is called by its names, with each folder beneath" do
      place =
        place(
          [
            side("a", :folder, root: "films", directory: "Bay", name: "Lantern Bay"),
            side("b", :folder, root: "films", directory: "Cove", name: "Lantern Cove")
          ],
          [[copy("a", nil, "Lantern Bay", "film"), copy("b", nil, "Lantern Cove", "film")]]
        )

      assert ["Lantern Bay", "Lantern Cove"] = labels(place)
      assert ["films/Bay", "films/Cove"] = for(side <- HeldTwice.sides(place), do: side.beneath)
    end

    test "two wholes of one name are told apart by their folders" do
      place =
        place(
          [whole_side("a", "w1", nil, "Salt"), whole_side("b", "w2", nil, "Salt")],
          [
            [
              copy("a", 1, "Anchor", "music_recording", directory: "Salt"),
              copy("b", 1, "Anchor", "music_recording", directory: "Salt 2")
            ]
          ]
        )

      assert ["Salt · music/Salt", "Salt · music/Salt 2"] = labels(place)
    end

    test "two files of each in one folder are called in order" do
      place =
        place(
          [side("1", :copy, whole: "w", season: 1), side("2", :copy, whole: "w", season: 1)],
          for(
            number <- 1..2,
            do: [
              copy("1", number, "Harbour #{number}", "television_episode"),
              copy("2", number, "S01E0#{number}", "television_episode")
            ]
          )
        )

      assert ["File 1", "File 2"] = labels(place)
    end

    test "a folder of the inbox, a root itself, and no folder at all" do
      sides = [
        side("a", :folder, root: nil, directory: "drop"),
        side("b", :folder, root: "films", directory: "."),
        side("c", :folder, root: nil, directory: nil)
      ]

      rows = for n <- 1..2, do: for(s <- ~w(a b c), do: copy(s, nil, "Take #{n}", "film"))

      assert ["Inbox/drop", "films", "No folder"] = labels(place(sides, rows))
    end
  end

  describe "spec-10 §16.1. What a place holds" do
    test "files catalogued as different things say as how many, and the same things say how often" do
      assert HeldTwice.held(seasons([1, 3], [1, 2])) == "2 files, each held as two episodes"
      assert HeldTwice.held(seasons([1, 2, 3], [1])) == "1 file, held as three episodes"
      assert HeldTwice.held(folders(["a", "b"], [1, 2])) == "2 files, each held twice"
      assert HeldTwice.held(folders(["a", "b", "c"], [1])) == "1 file, held three times"
    end

    test "sets of unlike counts say the files and the copies" do
      sides = [side("1", :copy, whole: "w"), side("2", :copy, whole: "w")]
      copy = &copy(&1, &2, "Bay", "film")
      place = place(sides, [[copy.("1", 1), copy.("2", 1)], for(s <- ~w(1 2 2), do: copy.(s, 2))])

      assert HeldTwice.held(place) == "2 files, held as 5 copies"
    end

    test "different things are named, all or some of them" do
      assert HeldTwice.different(seasons([1, 3], [1, 2])) == "Different episodes"
      assert HeldTwice.different(%{seasons([1, 3], [1, 2]) | different: 1}) == "1 of 2 different"
      assert HeldTwice.different(folders(["a", "b"], [1])) == nil
    end
  end

  describe "spec-03 §8.3. What goes to the recycle bin is read from the plan" do
    test "as numbers, of the side they leave" do
      place = seasons([1, 3], [1, 2, 6, 7, 8])
      outcome = outcome(place, "s1")

      assert HeldTwice.going(place, outcome) ==
               "Episodes 1, 2 and 6–8 of Season 1 go to the recycle bin for #{@days} days."
    end

    test "and one is one" do
      place = seasons([1, 3], [4])

      assert HeldTwice.going(place, outcome(place, "s1")) ==
               "Episode 4 of Season 1 goes to the recycle bin for #{@days} days."
    end

    test "only what the plan names, even where more was chosen" do
      place = seasons([1, 3], [1, 2, 3])
      outcome = %{outcome(place, "s1") | going: [%{id: "s1-2-m", kind: :manifestation}]}

      assert HeldTwice.going(place, outcome) ==
               "Episode 2 of Season 1 goes to the recycle bin for #{@days} days."
    end

    test "of every side but the one kept" do
      place = seasons([1, 2, 3], [1])

      assert HeldTwice.going(place, outcome(place, "s1", "s2")) ==
               "Episode 1 of Season 1 and episode 1 of Season 2 go to the recycle bin for " <>
                 "#{@days} days."
    end

    test "a release's tracks by disc, with its other files counted" do
      sides = [whole_side("a", "w1", nil, "Salt"), whole_side("b", "w2", nil, "Wire")]

      tracks =
        for {disc, number} <- [{1, 1}, {1, 2}, {1, 3}, {2, 1}],
            do:
              for(
                side <- ~w(a b),
                do: copy(side, number, "Anchor", "music_recording", disc: disc)
              )

      covers = [for(side <- ~w(a b), do: copy(side, nil, "cover", "cover_art"))]
      place = place(sides, tracks ++ covers)

      assert HeldTwice.going(place, outcome(place, "a")) ==
               "Tracks 1–3 of disc 1, track 1 of disc 2 and 1 other file of #{isolated("Salt")} " <>
                 "go to the recycle bin for #{@days} days."
    end

    test "one thing of no number is named" do
      place =
        place(
          [
            side("a", :folder, root: "films", directory: "Bay", name: "Lantern Bay"),
            side("b", :folder, root: "films", directory: "Cove", name: "Lantern Bay")
          ],
          [[copy("a", nil, "Lantern Bay", "film"), copy("b", nil, "Lantern Bay", "film")]]
        )

      assert HeldTwice.going(place, outcome(place, "a")) ==
               "#{isolated("Lantern Bay")} of #{isolated("films/Bay")} goes to the recycle bin " <>
                 "for #{@days} days."
    end

    test "nothing going, and copies said before to be something else" do
      place = seasons([1, 3], [1])

      assert HeldTwice.going(place, %{outcome(place, "s1") | going: []}) ==
               "Nothing goes to the recycle bin."

      stays = %{outcome(place, "s1") | sets: [%{id: "1", kept: "x", joined: [], apart: ["y"]}]}
      assert HeldTwice.going(place, stays) =~ " 1 copy stays apart."
    end

    test "what goes without a name on the page is counted" do
      place = seasons([1, 3], [1])
      outcome = %{outcome(place, "s1") | going: [%{id: "elsewhere", kind: :expression}]}

      assert HeldTwice.going(place, outcome) ==
               "1 record goes to the recycle bin for #{@days} days."
    end
  end

  describe "spec-03 §8.3. A refusal is said" do
    test "each in its own words" do
      place = seasons([1, 3], [1])

      assert HeldTwice.refused(:no_sets, place) == "None selected"
      assert HeldTwice.refused(:no_such_side, place) == "Changed meanwhile"
      assert HeldTwice.refused({:changed_meanwhile, ["1"]}, place) == "1 changed meanwhile"

      assert HeldTwice.refused({"pair", {"s1-1-m", :already_recycled}}, place) ==
               "#{isolated("Harbour 1")} · in the recycle bin"

      assert HeldTwice.refused({"pair", {"elsewhere", :purged}}, place) == "One file · deleted"

      assert HeldTwice.refused({"pair", :kept_embodies_several_expressions}, place) ==
               "Several versions in one file"

      assert HeldTwice.refused({"pair", :other_embodies_no_expression}, place) ==
               "File with no version"
    end
  end

  describe "spec-10 §16.1. What was done is said with what it was done to" do
    test "kept, joined or kept apart" do
      place = seasons([1, 3], [1, 2])

      assert HeldTwice.done(place, {:keep, "s3"}, outcome(place, "s1")) ==
               "#{isolated("Copper Tides")} · 2 episodes kept as #{isolated("Season 3")}"

      assert HeldTwice.done(place, :apart, outcome(place, "s1")) ==
               "#{isolated("Copper Tides")} · 2 episodes kept apart"

      same = folders(["a", "b"], [1])

      assert HeldTwice.done(same, {:keep, "a"}, outcome(same, "b")) ==
               "#{isolated("Copper Tides, Season 1")} · 1 episode joined"
    end
  end

  describe "spec-10 §16.1. A copy's file is said with the folder it lies in" do
    test "in a root, in the inbox, and where it was never in either" do
      copy = copy("a", 1, "Harbour", "television_episode", directory: "Tides")

      assert HeldTwice.path(copy) == "music/Tides/Harbour.bin"
      assert HeldTwice.path(%{copy | root: nil}) == "Inbox/Tides/Harbour.bin"
      assert HeldTwice.path(%{copy | directory: "."}) == "music/Harbour.bin"
      assert HeldTwice.path(%{copy | file: nil}) == nil
    end
  end

  describe "spec-03 §8.3. Joining the same things keeps the side that names them" do
    test "over one named after its files" do
      sides = [
        side("a", :folder, root: "shows", directory: "a", whole: "w", season: 1),
        side("b", :folder, root: "shows", directory: "b", whole: "w", season: 1)
      ]

      rows =
        for n <- 1..2 do
          [
            copy("a", n, "S01E0#{n}", "television_episode", file: "S01E0#{n}.mkv"),
            copy("b", n, "Harbour #{n}", "television_episode", file: "S01E0#{n}.mkv")
          ]
        end

      assert HeldTwice.named_best(place(sides, rows)) == "b"
    end

    test "and the first where both name them" do
      assert HeldTwice.named_best(folders(["a", "b"], [1, 2])) == "a"
    end
  end

  defp labels(place), do: for(side <- HeldTwice.sides(place), do: side.label)

  defp seasons(seasons, numbers) do
    sides = for season <- seasons, do: whole_side("s#{season}", "w", season, "Copper Tides")

    rows =
      for number <- numbers do
        for season <- seasons do
          copy("s#{season}", number, "Harbour #{number}", "television_episode", season: season)
        end
      end

    %{place(sides, rows) | different: length(numbers)}
  end

  defp folders(directories, numbers) do
    sides =
      for directory <- directories do
        side(directory, :folder,
          root: "shows",
          directory: directory,
          whole: "w",
          season: 1,
          category: "television_series"
        )
      end

    rows =
      for number <- numbers,
          do:
            for(
              directory <- directories,
              do: copy(directory, number, "Harbour #{number}", "television_episode")
            )

    place(sides, rows)
  end

  defp place(sides, rows) do
    rows =
      for {copies, index} <- Enum.with_index(rows, 1),
          do: %{id: "#{index}", size: 10, bytes: 10, different?: false, copies: copies}

    %{
      key: "place",
      name: hd(sides).name,
      sides: sides,
      rows: rows,
      sets: length(rows),
      copies: Enum.sum_by(rows, &length(&1.copies)),
      bytes: 10 * length(rows),
      different: 0
    }
  end

  defp whole_side(key, whole, season, name) do
    side(key, :whole,
      whole: whole,
      season: season,
      name: name,
      category: if(season, do: "television_series", else: "album")
    )
  end

  defp side(key, kind, opts) do
    Map.merge(
      %{
        key: key,
        kind: kind,
        name: "Copper Tides",
        whole: nil,
        work_id: nil,
        category: nil,
        season: nil,
        root: nil,
        directory: nil,
        copies: 1
      },
      Map.new(opts)
    )
  end

  defp copy(side, number, name, category, opts \\ []) do
    disc = Keyword.get(opts, :disc, 1)
    id = Enum.join([side, number || name] ++ if(disc == 1, do: [], else: [disc]), "-")

    Map.merge(
      %{
        id: id,
        side: side,
        work_id: id <> "-w",
        manifestation_id: id <> "-m",
        category: category,
        name: name,
        season: nil,
        disc: disc,
        number: number,
        root: "music",
        directory: nil,
        file: "#{name}.bin",
        size: 10,
        missing?: false
      },
      Map.new(opts)
    )
  end

  defp outcome(place, side, other \\ nil) do
    going =
      for row <- place.rows,
          copy <- row.copies,
          copy.side in [side, other],
          {id, kind} <- [{copy.work_id, :work}, {copy.manifestation_id, :manifestation}],
          do: %{id: id, kind: kind}

    %{
      sets: for(row <- place.rows, do: %{id: row.id, kept: nil, joined: [], apart: []}),
      pairs: [],
      going: going
    }
  end
end
