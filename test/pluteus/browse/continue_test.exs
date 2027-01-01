defmodule Pluteus.Browse.ContinueTest do
  @moduledoc "A principal's Continue list."

  use Pluteus.DataCase, async: true

  import Pluteus.ConsumptionFixtures
  import Pluteus.IngestFixtures
  import Pluteus.SeriesFixtures

  alias Pluteus.Browse
  alias Pluteus.Browse.Continue
  alias Pluteus.Browse.Query
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.Profile
  alias Pluteus.Consumption
  alias Pluteus.Events
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias Pluteus.Sets

  @monday ~U[2026-09-07 20:00:00.000000Z]
  @tuesday ~U[2026-09-08 20:00:00.000000Z]
  @wednesday ~U[2026-09-09 20:00:00.000000Z]

  setup do
    {:ok, ada} = Principals.create_principal(%{role: "member"})

    %{
      ada: ada,
      device: PrincipalFixtures.a_device(ada.id, "Living room television").id,
      inbox: inbox!()
    }
  end

  describe "spec-10 §13.4 Something left part way through" do
    test "is listed, most recently left off first", %{ada: ada} do
      earlier = resumable_work!(ada.id, "The Long Goodbye")
      later = resumable_work!(ada.id, "Harbour")

      stopped!(ada, earlier.work.id, earlier.device.id, @monday)
      stopped!(ada, later.work.id, later.device.id, @tuesday)

      assert holdings(ada) == [later.work.id, earlier.work.id]
    end

    test "an episode is its series' entry, and the episode is what is opened",
         %{ada: ada, device: device, inbox: inbox} do
      %{series: series, episodes: [_first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      stopped!(ada, second.res, device, @monday, 600_000)

      assert [entry] = Continue.entries(ada.id, %Profile{})
      assert entry.holding == series
      assert entry.work == second.work
      assert entry.stopped.position == 600_000
    end

    test "two episodes of one series are one entry, for the later of them",
         %{ada: ada, device: device, inbox: inbox} do
      %{series: series, episodes: [first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      stopped!(ada, first.res, device, @tuesday, 600_000)
      stopped!(ada, second.res, device, @monday, 600_000)

      assert [%{holding: ^series, work: opened}] = Continue.entries(ada.id, %Profile{})
      assert opened == first.work
    end

    test "is the principal's own, and nobody else's", %{ada: ada} do
      {:ok, bo} = Principals.create_principal(%{role: "member"})
      hers = resumable_work!(ada.id)
      stopped!(ada, hers.work.id, hers.device.id, @monday)

      assert holdings(bo) == []
    end

    test "is not listed once it is in the recycle bin", %{ada: ada} do
      film = resumable_work!(ada.id)
      stopped!(ada, film.work.id, film.device.id, @monday)
      {:ok, _recycling} = Lifecycle.recycle(film.work.id, ada.id)

      assert holdings(ada) == []
    end
  end

  describe "spec-10 §13.4 The next member after a finished one" do
    test "is the episode after it, at the time that one was finished",
         %{ada: ada, inbox: inbox} do
      %{series: series, episodes: [first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      finished!(ada, first.res, @monday)

      assert [entry] = Continue.entries(ada.id, %Profile{})
      assert entry.holding == series
      assert entry.work == second.work
      assert entry.at == @monday
      assert entry.stopped == nil
    end

    test "once begun, says how far into it the principal is",
         %{ada: ada, device: device, inbox: inbox} do
      %{episodes: [first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      finished!(ada, first.res, @monday)
      stopped!(ada, second.res, device, @tuesday, 600_000)

      assert [entry] = Continue.entries(ada.id, %Profile{})
      assert entry.work == second.work
      assert entry.at == @tuesday
      assert entry.stopped.position == 600_000
    end

    test "is none after the last", %{ada: ada, inbox: inbox} do
      %{episodes: [first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      finished!(ada, first.res, @monday)
      finished!(ada, second.res, @tuesday)

      assert holdings(ada) == []
    end

    test "passes over an episode in the recycle bin, which is not missing",
         %{ada: ada, inbox: inbox} do
      %{episodes: [first, second, third]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv", "103 - Deal.mkv"])

      finished!(ada, first.res, @monday)
      {:ok, _} = Lifecycle.recycle(second.res, ada.id)

      assert [%{work: opened, missing: 0}] = Continue.entries(ada.id, %Profile{})
      assert opened == third.work
    end

    test "follows an episode finished before it went to the recycle bin",
         %{ada: ada, inbox: inbox} do
      %{episodes: [first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      finished!(ada, first.res, @monday)
      {:ok, _} = Lifecycle.recycle(first.res, ada.id)

      assert [%{work: opened}] = Continue.entries(ada.id, %Profile{})
      assert opened == second.work
    end

    test "follows the one finished most recently, not the furthest",
         %{ada: ada, inbox: inbox} do
      %{episodes: [first, second, _third]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv", "103 - Deal.mkv"])

      finished!(ada, second.res, @monday)
      finished!(ada, first.res, @tuesday)

      assert [%{work: opened, at: @tuesday}] = Continue.entries(ada.id, %Profile{})
      assert opened == second.work
    end

    test "in a set is the holding the set arranges after it", %{ada: ada, inbox: inbox} do
      prefix = unique_prefix()

      for name <- ["Duck and Cover (1951)", "Harbour (1960)"],
          do: drop!(inbox, "#{prefix}/movies/#{name}.mkv", media!(:film, note: name))

      [duck, harbour] = placed!(inbox)
      {:ok, _set} = Sets.make(ada.id, "Saturday", [harbour.work, duck.work])

      finished!(ada, harbour.res, @monday)

      assert [%{holding: holding, work: opened}] = Continue.entries(ada.id, %Profile{})
      assert {holding, opened} == {duck.work, duck.work}
    end
  end

  describe "spec-10 §13.4 A dismissed entry" do
    test "is not listed again for what was done before it was dismissed",
         %{ada: ada, device: device, inbox: inbox} do
      %{series: series, episodes: [first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      stopped!(ada, second.res, device, @monday, 600_000)
      finished!(ada, first.res, @tuesday)
      {:ok, _dismissal} = Consumption.dismiss(ada.id, series, @wednesday)

      assert holdings(ada) == []
    end

    test "is listed again once something in it is played after",
         %{ada: ada, device: device, inbox: inbox} do
      %{series: series, episodes: [first, _second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      {:ok, _dismissal} = Consumption.dismiss(ada.id, series, @monday)
      stopped!(ada, first.res, device, @tuesday, 600_000)

      assert holdings(ada) == [series]
    end

    test "is still listed for anyone else", %{ada: ada} do
      {:ok, bo} = Principals.create_principal(%{role: "member"})
      film = resumable_work!(bo.id)
      stopped!(bo, film.work.id, film.device.id, @monday)
      {:ok, _dismissal} = Consumption.dismiss(ada.id, film.work.id, @tuesday)

      assert holdings(bo) == [film.work.id]
    end
  end

  describe "spec-10 §13.4 What is said of an entry" do
    test "an episode by its season and number, how far into it, and on what",
         %{ada: ada, device: device, inbox: inbox} do
      %{series: series, episodes: [_first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      stopped!(ada, second.res, device, @monday, 600_000)

      assert %{^series => said} = described(ada)

      assert said == %{
               work: second.work,
               category: "television_episode",
               name: "102 - Square Peg",
               place: {:numbered, 1, 2},
               missing: 0,
               position: 600_000,
               unit: :millisecond,
               extent: half_an_hour(),
               device: %{id: device, label: "Living room television"}
             }
    end

    test "a track by its place among the release's tracks", %{ada: ada, device: device} do
      %{release: release, sides: [_first, second, _third]} = a_release(["A", "B", "C"])
      stopped!(ada, second, device, @monday)

      assert %{^release => %{name: "B", place: {:of, 2, 3}}} = described(ada)
    end

    test "a film by neither, since the entry is the film", %{ada: ada} do
      film = resumable_work!(ada.id)
      id = film.work.id
      stopped!(ada, id, film.device.id, @monday)

      assert %{^id => %{work: ^id, name: nil, place: nil}} = described(ada)
    end
  end

  describe "spec-10 §13.4 The surface" do
    test "lists the holdings in that order, and counts them", %{ada: ada} do
      earlier = resumable_work!(ada.id, "The Long Goodbye")
      later = resumable_work!(ada.id, "Harbour")
      stopped!(ada, earlier.work.id, earlier.device.id, @monday)
      stopped!(ada, later.work.id, later.device.id, @tuesday)

      {:ok, query} = Query.parse("continue", %{})
      surface = Browse.surface(query, ada.id, %Profile{})

      assert surface.entries == [later.work.id, earlier.work.id]
      assert surface.total == 2
      assert Enum.sort(Map.keys(surface.continue)) == Enum.sort(surface.entries)
    end

    test "says nothing of what is left off in any other mode", %{ada: ada} do
      {:ok, query} = Query.parse("everything", %{})

      assert Browse.surface(query, ada.id, %Profile{}).continue == nil
    end
  end

  defp holdings(principal),
    do: principal.id |> Continue.entries(%Profile{}) |> Enum.map(& &1.holding)

  defp described(principal),
    do: principal.id |> Continue.entries(%Profile{}) |> Continue.describe(%Profile{})

  defp stopped!(principal, res, device, at, position \\ position()),
    do: position!(principal.id, res, device, position, reported_at: at, playing: false)

  defp finished!(principal, res, at) do
    {:ok, event} = Events.record(principal.id, res, "completed", at)
    event
  end

  defp a_release(titles) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work("Kind of Blue")

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "album", :automatic)
    {:ok, %{manifestation: medium}} = Catalog.add_manifestation(expression.id, "disc 1")
    {:ok, _} = Catalog.add_manifestation_part(manifestation.id, medium.id, 1)

    sides =
      for {title, position} <- Enum.with_index(titles, 1) do
        {:ok, %{work: track, expression: recording, manifestation: side}} =
          Catalog.create_work(title)

        {:ok, _} =
          Catalog.categorize(track.id, Place.category_scheme(), "music_recording", :automatic)

        {:ok, _} = Addressing.record_extent(side.id, :millisecond, extent())
        {:ok, _} = Catalog.add_manifestation_part(medium.id, side.id, position)
        {:ok, _} = Catalog.aggregate(expression.id, recording.id)

        side.id
      end

    %{release: work.id, sides: sides}
  end
end
