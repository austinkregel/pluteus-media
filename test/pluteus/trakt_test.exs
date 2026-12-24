defmodule Pluteus.TraktTest do
  @moduledoc "A Trakt export read into a principal's plays, positions and ratings."

  use Pluteus.DataCase, async: true

  import Pluteus.CatalogFixtures, only: [nomen!: 2]
  import Pluteus.IngestFixtures
  import Pluteus.SeriesFixtures

  alias Mix.Tasks.Pluteus.Trakt.Import
  alias Pluteus.Actor
  alias Pluteus.Browse.Continue
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Consumption
  alias Pluteus.Events
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias Pluteus.Serials
  alias Pluteus.Trakt
  alias Pluteus.Trakt.Export

  @series "tt0084967"
  @first "tt0000101"
  @second "tt0000102"

  @monday ~U[2024-09-02 20:00:00Z]
  @tuesday ~U[2024-09-03 20:00:00Z]

  setup do
    {:ok, ada} = Principals.create_principal(%{role: "member"})
    %{series: series, episodes: [first, second]} = series!(inbox!(), ["101 a.mkv", "102 b.mkv"])

    %{ada: ada, series: series, first: first, second: second}
  end

  defp identify!(%{series: series, first: first, second: second}, opts \\ []) do
    if Keyword.get(opts, :series, true),
      do: nomen!(series, %{nomen_string: @series, scheme: "imdb_title"})

    {on_first, on_second} = Keyword.get(opts, :episodes, {@first, @second})
    nomen!(first.work, %{nomen_string: on_first, scheme: "imdb_title"})
    nomen!(second.work, %{nomen_string: on_second, scheme: "imdb_title"})
    Actor.set("")
  end

  defp episode(season, number, imdb \\ nil) do
    %{
      type: :episode,
      title: "Pinwheel",
      series: @series,
      imdb: imdb,
      season: season,
      number: number
    }
  end

  defp show(series \\ @series),
    do: %{type: :series, title: "Pinwheel", series: series, imdb: nil, season: nil, number: nil}

  defp export(parts), do: Map.merge(%{plays: [], paused: [], ratings: []}, Map.new(parts))

  defp played(subject, at \\ @monday), do: %{subject: subject, at: at}

  defp reasons(plan), do: Enum.map(plan.left_out, & &1.reason)

  defp import!(ada, export) do
    plan = Trakt.plan(ada.id, export)
    :ok = Trakt.record(ada.id, plan)
    plan
  end

  describe "a play" do
    test "marks the episode with its number watched, when it was watched", context do
      identify!(context)

      import!(context.ada, export(plays: [played(episode(1, 2, @second))]))

      assert [event] = Events.for_principal(context.ada.id)
      assert event.res_id == context.second.res
      assert event.type == "played"
      assert DateTime.compare(event.occurred_at, @monday) == :eq

      assert [false, true] =
               context.series
               |> Serials.members(context.ada.id, %Profile{})
               |> Enum.map(& &1.watched?)
    end

    test "goes by the number where the episode's identifier is on another episode", context do
      identify!(context, episodes: {@second, @first})

      plan = import!(context.ada, export(plays: [played(episode(1, 1, @first))]))

      assert [%{res_id: res_id}] = plan.plays
      assert res_id == context.first.res
    end

    test "goes by the episode's identifier where the series carries none", context do
      identify!(context, series: false)

      assert [%{res_id: res_id}] =
               Trakt.plan(context.ada.id, export(plays: [played(episode(1, 2, @second))])).plays

      assert res_id == context.second.res
    end

    test "offers nothing on Continue", context do
      identify!(context)
      import!(context.ada, export(plays: [played(episode(1, 1))]))

      assert Continue.entries(context.ada.id, %Profile{}) == []
    end

    test "of an episode played twice is recorded twice", context do
      identify!(context)

      import!(
        context.ada,
        export(plays: [played(episode(1, 1)), played(episode(1, 1), @tuesday)])
      )

      assert Events.play_count(context.ada.id, context.first.res, "played") == 2
    end

    test "is added once however often the export is imported", context do
      identify!(context)
      export = export(plays: [played(episode(1, 1))])

      import!(context.ada, export)
      again = import!(context.ada, export)

      assert again.plays == []
      assert reasons(again) == [:already_recorded]
      assert Events.play_count(context.ada.id, context.first.res, "played") == 1
    end

    test "is left out, with the reason, where nothing held is what was played", context do
      identify!(context)

      plays = [
        played(episode(1, 9)),
        played(episode(0, 1)),
        played(%{episode(1, 1) | series: "tt9999999"}),
        played(%{episode(1, 1) | series: nil}),
        played(%{show() | type: :film, series: nil, imdb: "tt9999998"})
      ]

      plan = Trakt.plan(context.ada.id, export(plays: plays))

      assert plan.plays == []

      assert reasons(plan) ==
               [:episode_not_held, :special, :series_not_held, :series_not_held, :film_not_held]
    end

    test "is left out where the episode is in the recycle bin", context do
      identify!(context)

      {:ok, _} =
        Actor.as(context.ada.id, fn -> Lifecycle.recycle(context.first.res, context.ada.id) end)

      plan = Trakt.plan(context.ada.id, export(plays: [played(episode(1, 1))]))

      assert reasons(plan) == [:episode_not_held]
    end
  end

  describe "a paused episode" do
    defp paused(percent, at \\ @monday),
      do: export(paused: [%{subject: episode(1, 1), at: at, percent: percent}])

    test "is resumed at its share of the episode's length, from Trakt", context do
      identify!(context)
      import!(context.ada, paused(25.0))

      position = Events.resume_position(context.ada.id, context.first.res)
      assert position.position == div(half_an_hour(), 4)
      assert DateTime.compare(position.reported_at, @monday) == :eq
      assert ["Trakt"] = Enum.map(Principals.devices_of(context.ada.id), & &1.label)
      assert [%{res: res}] = Continue.entries(context.ada.id, %Profile{})
      assert res == context.first.res
    end

    test "is left out where Pluteus has heard of the episode since", context do
      identify!(context)
      device = PrincipalFixtures.a_device(context.ada.id, "Television").id
      {:ok, _} = Events.record(context.ada.id, context.first.res, "completed", @tuesday, device)

      assert reasons(Trakt.plan(context.ada.id, paused(25.0))) == [:already_recorded]
    end

    test "is left out where it was barely begun", context do
      identify!(context)

      assert reasons(Trakt.plan(context.ada.id, paused(1.0))) == [:below_floor]
    end

    test "is imported once", context do
      identify!(context)
      import!(context.ada, paused(25.0))

      assert reasons(import!(context.ada, paused(25.0))) == [:already_recorded]
      assert [_one] = Principals.devices_of(context.ada.id)
    end
  end

  describe "a rating" do
    test "of a series is kept out of five", context do
      identify!(context)
      import!(context.ada, export(ratings: [%{subject: show(), rating: 9}]))

      assert Consumption.ratings(context.ada.id, [context.series]) == %{context.series => 5}
    end

    test "halves and rounds up" do
      assert Enum.map(1..10, &Trakt.out_of_five/1) == [1, 1, 2, 2, 3, 3, 4, 4, 5, 5]
    end

    test "leaves one already given alone", context do
      identify!(context)
      {:ok, _} = Consumption.rate(context.ada.id, context.series, 2)

      plan = import!(context.ada, export(ratings: [%{subject: show(), rating: 9}]))

      assert reasons(plan) == [:already_recorded]
      assert Consumption.ratings(context.ada.id, [context.series]) == %{context.series => 2}
    end

    test "of a season is left out", context do
      identify!(context)
      season = %{show() | type: :season, season: 1}

      plan = Trakt.plan(context.ada.id, export(ratings: [%{subject: season, rating: 9}]))
      assert reasons(plan) == [:season]
    end
  end

  test "two series under one identifier leave its rating out", context do
    identify!(context)
    Actor.set(context.actor.id)
    {:ok, %{work: other}} = Catalog.create_work("Pinwheel")

    {:ok, _} =
      Catalog.categorize(other.id, Place.category_scheme(), "television_series", :automatic)

    nomen!(other.id, %{nomen_string: @series, scheme: "imdb_title"})

    plan = Trakt.plan(context.ada.id, export(ratings: [%{subject: show(), rating: 9}]))

    assert reasons(plan) == [:several_held]
  end

  describe "an export's files" do
    @tag :tmp_dir
    test "are read whole", %{tmp_dir: directory} do
      write!(directory)
      export = Export.read!(directory)

      assert [%{subject: %{season: 1, number: 2, series: @series, imdb: @second}, at: at}, _film] =
               export.plays

      assert at == ~U[2024-09-02 20:00:00.000Z]
      assert [%{percent: 25.0}] = export.paused
      assert Enum.map(export.ratings, & &1.subject.type) == [:series, :season, :film]
    end

    @tag :tmp_dir
    test "raise where a page of the history is missing", %{tmp_dir: directory} do
      write!(directory)

      File.rename!(
        Path.join(directory, "watched-history-1.json"),
        Path.join(directory, "watched-history-3.json")
      )

      assert_raise File.Error, fn -> Export.read!(directory) end
    end

    @tag :tmp_dir
    test "raise where there is no history", %{tmp_dir: directory} do
      assert_raise ArgumentError, fn -> Export.read!(directory) end
    end
  end

  test "the report counts what is added and what is left out", context do
    identify!(context)

    plan =
      Trakt.plan(
        context.ada.id,
        export(
          plays: [played(episode(1, 1)), played(episode(1, 9))],
          ratings: [%{subject: show(), rating: 9}]
        )
      )

    report = Import.report(plan, false)
    assert report =~ "Dry run\n  1 plays of 1 titles"
    assert report =~ "Pinwheel 5 of 5"
    assert report =~ "1 play episode_not_held\n    1  Pinwheel"
  end

  defp write!(directory) do
    show = %{"title" => "Pinwheel", "ids" => %{"imdb" => @series}}
    film = %{"title" => "Harbour", "ids" => %{"imdb" => "tt0000009"}}

    episode = %{
      "type" => "episode",
      "show" => show,
      "episode" => %{"season" => 1, "number" => 2, "ids" => %{"imdb" => @second}}
    }

    at = "2024-09-02T20:00:00.000Z"

    files = %{
      "watched-history-1.json" => [
        Map.put(episode, "watched_at", at),
        %{"type" => "movie", "movie" => film, "watched_at" => at}
      ],
      "watched-playback.json" => [Map.merge(episode, %{"paused_at" => at, "progress" => 25.0})],
      "ratings-shows.json" => [%{"type" => "show", "show" => show, "rating" => 9}],
      "ratings-seasons.json" => [
        %{"type" => "season", "show" => show, "season" => %{"number" => 1}, "rating" => 9}
      ],
      "ratings-movies.json" => [%{"type" => "movie", "movie" => film, "rating" => 9}],
      "ratings-episodes.json" => []
    }

    for {name, entries} <- files,
        do: File.write!(Path.join(directory, name), Jason.encode!(entries))
  end
end
