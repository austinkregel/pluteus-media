defmodule Pluteus.Dedup.SetsTest do
  @moduledoc "Files held more than once, gathered into sets and places, and what deciding them does."

  use Pluteus.DataCase, async: true

  import Pluteus.HeldTwiceFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Dedup.Sets
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Lifecycle.Recycling
  alias Pluteus.Principals

  defp waiting! do
    Dedup.detect()
    settle!()
    Sets.places(%Profile{})
  end

  defp settle! do
    Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")
    Repo.query!("SET CONSTRAINTS ALL DEFERRED")
  end

  defp only_place! do
    %{places: [%{key: key}]} = waiting!()
    place!(key)
  end

  defp place!(key) do
    {:ok, place} = Sets.place(key, %Profile{})
    place
  end

  defp ids(place), do: Enum.map(place.rows, & &1.id)

  defp decide!(place, choice, actor) do
    {:ok, decided} = Sets.decide(place.key, ids(place), choice, actor.id)
    settle!()
    decided
  end

  defp side!(place, match), do: Enum.find(place.sides, &(Map.take(&1, Map.keys(match)) == match))

  defp carrier(held), do: Repo.get!(DigitalItem, held.holding).manifestation_id

  defp catalog do
    %{
      holdings: Enum.sort(Repo.all(from d in DigitalItem, select: {d.id, d.manifestation_id})),
      embodiments:
        Enum.sort(Repo.all(from e in Embodiment, select: {e.manifestation_id, e.expression_id})),
      works: Enum.sort(Repo.all(from e in Expression, select: {e.id, e.work_id})),
      recyclings: Repo.aggregate(Recycling, :count),
      undecided: length(Dedup.undecided())
    }
  end

  defp misfiled_season! do
    series = series!("Copper Tides")

    for number <- 1..3 do
      bytes = [bytes: "tides #{number}"]

      {episode!(
         series,
         {1, number},
         "Harbour #{number}",
         "shows/Copper Tides/Season 1/S01E0#{number}.mkv",
         bytes
       ),
       episode!(
         series,
         {3, number + 4},
         "Lighthouse #{number}",
         "shows/Copper Tides/Season 3/S03E0#{number + 4}.mkv",
         bytes
       )}
    end
  end

  defp season_in_two_folders! do
    series = series!("Copper Tides")

    for number <- 1..3 do
      bytes = [bytes: "tides #{number}"]
      file = "S01E0#{number}"

      {episode!(
         series,
         {1, number},
         "Harbour #{number}",
         "shows/Tides/Season 1/#{file}.mkv",
         bytes
       ), episode!(series, nil, file, "shows/Tides (again)/Season 1/#{file}.mkv", bytes)}
    end
  end

  describe "§8.2. Files of one digest are one set, however many pairs they make" do
    test "four copies are six pairs and one set" do
      for number <- 1..4,
          do: held!("Lantern Bay", "film", "films/Lantern Bay/take #{number}.mkv", bytes: "bay")

      waiting = waiting!()

      assert [_, _, _, _, _, _] = Dedup.undecided()
      assert waiting.first_pair == nil

      assert waiting.counts == %{
               places: 1,
               sets: 1,
               copies: 4,
               bytes: 3 * size(),
               pairs: 0
             }

      assert Sets.counts() == waiting.counts
    end

    test "a copy whose file is missing repeats no bytes" do
      held!("Lantern Bay", "film", "films/a/bay.mkv", bytes: "bay")

      held!("Lantern Bay", "film", "films/b/bay.mkv",
        bytes: "bay",
        missing_since: DateTime.utc_now()
      )

      assert %{bytes: 0, sets: 1} = waiting!().counts
      assert [%{copies: copies}] = only_place!().rows
      assert Enum.map(copies, & &1.missing?) == [false, true]
    end
  end

  describe "§8.3. A place is what one decision is about" do
    test "two seasons of one series are its two sides, whose episodes differ" do
      misfiled_season!()
      place = only_place!()

      assert %{name: "Copper Tides", sets: 3, copies: 6, different: 3, bytes: bytes} = place
      assert bytes == 3 * size()

      assert [
               %{kind: :whole, season: 1, name: "Copper Tides", copies: 3},
               %{kind: :whole, season: 3, name: "Copper Tides", copies: 3}
             ] = place.sides

      assert [["Harbour 1", "Lighthouse 1"], ["Harbour 2", "Lighthouse 2"], [_, _]] =
               for(row <- place.rows, do: Enum.map(row.copies, & &1.name))

      assert [{1, 1}, {3, 5}] = for(c <- hd(place.rows).copies, do: {c.season, c.number})

      assert [%{file: "S01E01.mkv", category: "television_episode", work_id: work} | _] =
               hd(place.rows).copies

      assert is_binary(work)
    end

    test "one season in two folders has the folders for sides, and no episode differs" do
      season_in_two_folders!()
      place = only_place!()

      assert %{name: "Copper Tides", sets: 3, different: 0} = place

      assert [
               %{kind: :folder, directory: "Tides", season: 1},
               %{kind: :folder, directory: "Tides (again)", season: 1}
             ] = place.sides

      assert [[1, 1], [2, 2], [3, 3]] =
               for(row <- place.rows, do: Enum.map(row.copies, & &1.number))
    end

    test "two files of each episode in one folder are sides by their order, the placed one first" do
      series = series!("Copper Tides")

      for number <- 1..2 do
        bytes = [bytes: "tides #{number}"]
        folder = "shows/Tides/Season 1"

        episode!(
          series,
          {1, number},
          "Harbour #{number}",
          "#{folder}/z S01E0#{number}.mkv",
          bytes
        )

        episode!(series, nil, "a S01E0#{number}", "#{folder}/a S01E0#{number}.mkv", bytes)
      end

      place = only_place!()

      assert [%{kind: :copy, key: "1", copies: 2}, %{kind: :copy, key: "2", copies: 2}] =
               place.sides

      assert [["z S01E01.mkv", "a S01E01.mkv"], ["z S01E02.mkv", "a S01E02.mkv"]] =
               for(row <- place.rows, do: Enum.map(row.copies, & &1.file))

      assert place.different == 0
    end

    test "two series are two sides under their own names" do
      tides = series!("Copper Tides")
      lanterns = series!("Lanterns Adrift")

      for number <- 1..2 do
        bytes = [bytes: "tides #{number}"]
        episode!(tides, {1, number}, "Harbour #{number}", "shows/T/S01E0#{number}.mkv", bytes)
        episode!(lanterns, {1, number}, "Drift #{number}", "shows/L/S01E0#{number}.mkv", bytes)
      end

      place = only_place!()

      assert ["Copper Tides", "Lanterns Adrift"] ==
               place.sides |> Enum.map(& &1.name) |> Enum.sort()

      assert place.different == 2
    end

    test "episodes named after their files are not told apart by those names" do
      tides = series!("Copper Tides")
      lanterns = series!("Lanterns Adrift")
      episode!(tides, {1, 1}, "tides.one", "shows/T/tides.one.mkv", bytes: "tides")
      episode!(lanterns, {1, 1}, "Drift", "shows/L/drift-one.mkv", bytes: "tides")

      assert only_place!().different == 0
    end

    test "an album held twice is one place, its covers among its sets" do
      for name <- ["Salt and Wire", "Salt and Wire (again)"] do
        album = album!(name)
        track!(album, 1, "Anchor", "music/#{name}/01.mp3", bytes: "anchor")
        track!(album, 2, "Ballast", "music/#{name}/02.mp3", bytes: "ballast")
        cover!(album.manifestation, "music/#{name}/cover.jpg", bytes: "cover")
      end

      place = only_place!()

      assert %{sets: 3, copies: 6, different: 0} = place
      assert [%{kind: :whole, category: "album"}, %{kind: :whole}] = place.sides

      assert [{nil, nil}, {1, 1}, {1, 2}] ==
               place.rows
               |> Enum.map(&{hd(&1.copies).disc, hd(&1.copies).number})
               |> Enum.sort_by(&(elem(&1, 1) || 0))
    end

    test "films in two folders are sides named by the films" do
      held!("Lantern Bay", "film", "films/Bay (2001)/bay.mkv", bytes: "bay")
      held!("Lantern Cove", "film", "films/Cove (2002)/cove.mkv", bytes: "bay")

      place = only_place!()

      assert [
               %{kind: :folder, name: "Lantern Bay", directory: "Bay (2001)"},
               %{kind: :folder, name: "Lantern Cove", directory: "Cove (2002)"}
             ] = place.sides

      assert place.different == 1
    end

    test "copies in three places make one place of three sides, apart from those of two" do
      series = series!("Copper Tides")

      for season <- 1..3,
          do: episode!(series, {season, 1}, "Pilot", "shows/T/S0#{season}E01.mkv", bytes: "pilot")

      for season <- 1..2,
          do: episode!(series, {season, 2}, "Second", "shows/T/S0#{season}E02.mkv", bytes: "two")

      assert [three, two] = waiting!().places
      assert {3, 1, 3} = {length(three.sides), three.sets, three.copies}
      assert {2, 1, 2} = {length(two.sides), two.sets, two.copies}
    end

    test "every undecided pair of identical bytes lies in one place, and every other among the pairs",
         %{actor: actor} do
      misfiled_season!()
      for n <- 1..4, do: held!("Bay", "film", "films/Bay/take #{n}.mkv", bytes: "bay")
      for n <- 1..3, do: held!("Cove", "film", "films/#{n}/cove.mkv", bytes: "cove")

      [one, other] =
        for n <- 1..2, do: held!("Almanac", "book", "books/#{n}/a.epub", bytes: "almanac #{n}")

      {:ok, proposed} = Dedup.propose(one.holding, other.holding, actor.id)
      waiting = waiting!()

      decided =
        for %{key: key} <- waiting.places, reduce: [] do
          decided -> decided ++ decide!(place!(key), :apart, actor).pairs
        end

      assert length(decided) == 3 + 6 + 3
      assert decided == Enum.uniq(decided)
      assert [%{id: left}] = Dedup.undecided()
      assert left == proposed.id
      assert [%{id: ^left}] = Sets.pairs()
      assert %{places: 0, sets: 0, copies: 0, bytes: 0, pairs: 1} = Sets.counts()
    end
  end

  describe "§8.3. Places and pairs are reached in order" do
    test "places come by the bytes they repeat, a page at a time, each knowing its neighbours" do
      for {name, size} <- [{"small", 10}, {"large", 1_000}, {"middling", 100}],
          n <- 1..2,
          do: held!(name, "film", "films/#{name}/#{n}.mkv", bytes: name, size: size)

      assert ["large", "middling", "small"] = Enum.map(waiting!().places, & &1.name)
      [large, middling, small] = Enum.map(Sets.places(%Profile{}).places, & &1.key)

      assert %{places: [%{key: ^middling} = listed], counts: %{places: 3, bytes: 1_110}} =
               Sets.places(%Profile{}, limit: 1, offset: 1)

      refute is_map_key(listed, :rows)

      assert %{position: 1, of: 3, previous: nil, next: ^middling} = place!(large)
      assert %{position: 2, previous: ^large, next: ^small} = place!(middling)
      assert %{position: 3, next: nil} = place!(small)
      assert URI.encode_www_form(large) == large
      assert Sets.place("none", %Profile{}) == {:error, :no_such_place}
    end

    test "a place keeps its key while its sets are decided", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      [first | _rest] = ids(place)

      {:ok, _} = Sets.decide(place.key, [first], :apart, actor.id)

      assert %{sets: 2} = place!(place.key)
    end

    test "pairs of other bytes are reached oldest first", %{actor: actor} do
      [one, two, three] =
        for n <- 1..3, do: held!("Almanac", "book", "books/#{n}/a.epub", bytes: "almanac #{n}")

      {:ok, older} =
        Dedup.propose(one.holding, two.holding, actor.id, ~U[2026-01-01 00:00:00.000000Z])

      {:ok, newer} = Dedup.propose(two.holding, three.holding, actor.id)

      assert {:ok, %{pair: %Candidate{}, position: 1, of: 2, previous: nil, next: next}} =
               Sets.pair(older.id)

      assert next == newer.id
      assert {:ok, %{position: 2, previous: previous, next: nil}} = Sets.pair(newer.id)
      assert previous == older.id
      assert Sets.places(%Profile{}).first_pair == older.id
      assert Sets.pair(Ecto.UUID.generate()) == {:error, :no_such_pair}
    end
  end

  describe "§8.3. Keeping one side makes each set copies of what that side names" do
    test "both files stay held, and the other side's episodes go to the recycle bin", %{
      actor: actor
    } do
      episodes = misfiled_season!()
      place = only_place!()

      decided = decide!(place, {:keep, side!(place, %{season: 3}).key}, actor)

      for {misfiled, right} <- episodes do
        assert carrier(misfiled) == right.manifestation
        assert carrier(right) == right.manifestation
        assert {:live, _} = Lifecycle.state(misfiled.holding)
        assert {:live, _} = Lifecycle.state(misfiled.asset)
        assert {:live, _} = Lifecycle.state(right.work)
        assert {:recycled, _, _} = Lifecycle.state(misfiled.work)
        assert {:recycled, _, _} = Lifecycle.state(misfiled.manifestation)
      end

      assert Enum.map(decided.sets, & &1.kept) ==
               Enum.map(episodes, fn {_, right} -> right.holding end)

      assert Enum.map(decided.sets, & &1.joined) ==
               Enum.map(episodes, fn {left, _} -> [left.holding] end)

      assert %{places: 0, sets: 0} = Sets.counts()

      for id <- decided.pairs do
        assert %{decision: :same_manifestation, decided_by: by} = Repo.get!(Candidate, id)
        assert by == actor.id
      end
    end

    test "detection raises none of it again", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      decide!(place, {:keep, hd(place.sides).key}, actor)

      assert Dedup.detect() == 0
      assert Sets.counts().sets == 0
    end

    test "every decision is undone as any other is", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      before = catalog()

      decided = decide!(place, {:keep, hd(place.sides).key}, actor)
      refute catalog() == before

      for id <- decided.pairs, do: {:ok, _} = Dedup.redecide(id, :distinct, actor.id)

      assert catalog() == %{before | undecided: 0}
    end

    test "a set of four copies is one, and each of its six pairs is decided", %{actor: actor} do
      [first | rest] =
        copies =
        for n <- 1..4, do: held!("Bay", "film", "films/Bay/take #{n}.mkv", bytes: "bay")

      place = only_place!()
      assert [%{key: "1"}, _, _, _] = place.sides
      decided = decide!(place, {:keep, "1"}, actor)

      assert [%{kept: kept, joined: joined, apart: []}] = decided.sets
      assert kept == first.holding
      assert Enum.sort(joined) == Enum.sort(Enum.map(rest, & &1.holding))
      assert copies |> Enum.map(&carrier/1) |> Enum.uniq() == [first.manifestation]
      assert [_, _, _, _, _, _] = decided.pairs
      assert Dedup.undecided() == []
      assert Dedup.detect() == 0
    end

    test "one copy of four taken back leaves the other three one", %{actor: actor} do
      [first, second | rest] =
        for n <- 1..4, do: held!("Bay", "film", "films/Bay/take #{n}.mkv", bytes: "bay")

      decide!(only_place!(), {:keep, "1"}, actor)
      [left, right] = Enum.sort([first.holding, second.holding])
      pair = Repo.get_by!(Candidate, left_id: left, right_id: right)

      {:ok, _} = Dedup.redecide(pair.id, :distinct, actor.id)

      assert carrier(second) == second.manifestation
      for copy <- rest, do: assert(carrier(copy) == first.manifestation)
      assert [_, _] = Dedup.undecided()

      assert [%{sets: 1, copies: 3}] = Sets.places(%Profile{}).places
    end

    test "a copy said before to be something else is not joined through another", %{actor: actor} do
      [first, second, third] =
        for n <- 1..3, do: held!("Bay", "film", "films/Bay/take #{n}.mkv", bytes: "bay")

      Dedup.detect()
      [left, right] = Enum.sort([first.holding, third.holding])
      pair = Repo.get_by!(Candidate, left_id: left, right_id: right)
      {:ok, _} = Dedup.decide(pair.id, :distinct, actor.id)

      decided = decide!(only_place!(), {:keep, "1"}, actor)

      assert [%{joined: [joined], apart: [apart]}] = decided.sets
      assert {joined, apart} == {second.holding, third.holding}
      assert carrier(third) == third.manifestation
      assert Dedup.undecided() == []
    end

    test "a third copy arriving later joins the two already one", %{actor: actor} do
      [first, second] =
        for n <- 1..2, do: held!("Bay", "film", "films/Bay/#{n}.mkv", bytes: "bay")

      decide!(only_place!(), {:keep, "1"}, actor)
      third = held!("Bay", "film", "films/Bay/3.mkv", bytes: "bay")

      place = only_place!()
      assert %{sets: 1, copies: 3} = place

      side = Enum.find(hd(place.rows).copies, &(&1.id == third.holding)).side
      decide!(place, {:keep, side}, actor)

      for copy <- [first, second, third], do: assert(carrier(copy) == third.manifestation)
      assert Dedup.undecided() == []
    end

    test "two files catalogued as one film are decided, and nothing is recycled", %{actor: actor} do
      [one, other] =
        for n <- 1..2, do: held!("Bay", "film", "films/Bay/#{n}.mkv", bytes: "bay")

      {:ok, _} = Catalog.exemplify(one.manifestation, other.holding)
      place = only_place!()
      assert %{sets: 1, copies: 2, different: 0} = place
      before = catalog()

      assert %{going: [], pairs: [pair], sets: [%{joined: [_], apart: []}]} =
               decide!(place, {:keep, "1"}, actor)

      assert catalog() == %{before | undecided: 0}
      assert Dedup.detect() == 0

      assert {:ok, %{decision: :distinct}} = Dedup.redecide(pair, :distinct, actor.id)
      assert catalog() == %{before | undecided: 0}
    end

    test "halves raised both by bytes and by an identifier are decided together", %{actor: actor} do
      books = for n <- 1..2, do: held!("Almanac", "book", "books/#{n}/a.epub", bytes: "almanac")

      for book <- books do
        {:ok, _} =
          Catalog.create_nomen(%{
            res_id: book.manifestation,
            nomen_string: "9780000000002",
            scheme: "isbn",
            provenance: :automatic
          })
      end

      place = only_place!()
      assert %{sets: 1, copies: 2} = place
      assert [_, _] = Dedup.undecided()

      decide!(place, {:keep, hd(place.sides).key}, actor)
      assert Dedup.undecided() == []
      assert Dedup.detect() == 0
    end

    test "a cover joined to another still covers its own album", %{actor: actor} do
      [first, second] =
        for name <- ["Salt", "Wire"] do
          album = album!(name)
          cover = cover!(album.manifestation, "music/#{name}/cover.jpg", bytes: "cover")
          {album, cover}
        end

      place = only_place!()
      decided = decide!(place, {:keep, hd(place.sides).key}, actor)

      for {album, cover} <- [first, second] do
        link = Place.companion_link("cover_art")
        assert [shown] = Catalog.associated(album.manifestation, link)
        assert shown == cover.manifestation
        assert {:live, _} = Lifecycle.state(shown)
      end

      assert [pair] = decided.pairs
      assert Repo.get!(Candidate, pair).decision == :same_expression
    end

    for {category, path, opts} <- [
          {"film", "films/NAME/file.mkv", []},
          {"music_recording", "music/NAME/file.mp3", [media_class: :audio]},
          {"book", "books/NAME/file.epub", [media_class: :text]}
        ] do
      test "a #{category} held twice stays two files of one", %{actor: actor} do
        [kept, other] =
          for name <- ["a", "b"] do
            path = String.replace(unquote(path), "NAME", name)
            held!("Bay", unquote(category), path, [bytes: "bay"] ++ unquote(opts))
          end

        place = only_place!()
        decide!(place, {:keep, side!(place, %{directory: "a"}).key}, actor)

        assert carrier(other) == kept.manifestation
        assert {:live, _} = Lifecycle.state(other.asset)
        assert {:recycled, _, _} = Lifecycle.state(other.work)
      end
    end
  end

  describe "§8.3. Keeping a place apart is recorded, and not asked again" do
    test "every pair is distinct and nothing moves", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      before = catalog()

      decided = decide!(place, :apart, actor)

      assert decided.going == []
      assert [_, _, _] = decided.pairs
      assert catalog() == %{before | undecided: 0}
      for id <- decided.pairs, do: assert(Repo.get!(Candidate, id).decision == :distinct)
      assert Dedup.detect() == 0
    end
  end

  describe "§8.3. A place is decided whole or not at all" do
    test "only the sets chosen are decided", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      [first | rest] = ids(place)

      {:ok, %{sets: [%{id: ^first}]}} =
        Sets.decide(place.key, [first], {:keep, hd(place.sides).key}, actor.id)

      assert place.key |> place!() |> ids() == rest
    end

    test "a set someone else decided meanwhile is named, and nothing is decided", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      [first | _rest] = ids(place)
      {:ok, member} = Principals.create_principal(%{role: "member"})
      {:ok, _} = Sets.decide(place.key, [first], :apart, member.id)
      before = catalog()

      for choice <- [:apart, {:keep, hd(place.sides).key}] do
        assert Sets.decide(place.key, ids(place), choice, actor.id) ==
                 {:error, {:changed_meanwhile, [first]}}

        assert Sets.plan(place.key, ids(place), choice, actor.id) ==
                 {:error, {:changed_meanwhile, [first]}}
      end

      assert catalog() == before
    end

    test "one pair of a set decided meanwhile names the set", %{actor: actor} do
      for n <- 1..3, do: held!("Bay", "film", "films/Bay/take #{n}.mkv", bytes: "bay")
      place = only_place!()
      [pair | _rest] = Dedup.undecided()
      {:ok, _} = Dedup.decide(pair.id, :distinct, actor.id)

      assert Sets.decide(place.key, ids(place), {:keep, "1"}, actor.id) ==
               {:error, {:changed_meanwhile, ids(place)}}
    end

    test "a place wholly decided meanwhile names every set", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      decide!(place, :apart, actor)

      assert Sets.decide(place.key, ids(place), :apart, actor.id) ==
               {:error, {:changed_meanwhile, ids(place)}}
    end

    test "a pair that cannot be decided undoes the rest, and is named", %{actor: actor} do
      [{misfiled, _right} | _rest] = misfiled_season!()
      place = only_place!()
      {:ok, _} = Lifecycle.recycle(misfiled.manifestation, actor.id)

      Repo.delete_all(
        from r in Lifecycle.RecycledRes, where: r.res_id in ^[misfiled.holding, misfiled.asset]
      )

      before = catalog()

      assert {:error, {pair, {refused, :already_recycled}}} =
               Sets.decide(
                 place.key,
                 ids(place),
                 {:keep, side!(place, %{season: 3}).key},
                 actor.id
               )

      assert refused == misfiled.manifestation
      assert %Candidate{decision: nil} = Repo.get!(Candidate, pair)
      assert catalog() == before
    end

    test "no sets, or a side the place does not have, is refused", %{actor: actor} do
      misfiled_season!()
      place = only_place!()

      assert Sets.decide(place.key, [], :apart, actor.id) == {:error, :no_sets}

      assert Sets.decide(place.key, ids(place), {:keep, "none"}, actor.id) ==
               {:error, :no_such_side}
    end
  end

  describe "§8.3. What deciding a place would do is said before it is done" do
    test "the plan is what deciding then does, and changes nothing", %{actor: actor} do
      misfiled_season!()
      place = only_place!()
      choice = {:keep, side!(place, %{season: 3}).key}
      before = catalog()

      {:ok, plan} = Sets.plan(place.key, ids(place), choice, actor.id)
      assert catalog() == before

      decided = decide!(place, choice, actor)

      assert Map.take(plan, [:sets, :going, :pairs]) == decided
      kinds = Enum.frequencies_by(plan.going, & &1.kind)
      assert %{work: 3, expression: 3, manifestation: 3} = kinds
      refute is_map_key(kinds, :digital_item)
      refute is_map_key(kinds, :asset)
    end
  end
end
