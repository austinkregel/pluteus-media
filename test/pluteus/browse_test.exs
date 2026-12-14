defmodule Pluteus.BrowseTest do
  @moduledoc """
  What a render of a browse surface costs.

  §9.3 requires every facet value's count be recomputed on every render, so the number of
  queries a render makes is asserted directly.

  Not async: the repo's telemetry is process-wide, so a test running beside this would
  put its own queries in the stream being counted.
  """

  use Pluteus.DataCase, async: false

  import Pluteus.ConsumptionFixtures

  alias Pluteus.Browse
  alias Pluteus.Browse.Query
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals

  setup do
    {:ok, principal} = Principals.create_principal(%{role: "member"})

    %{principal: principal}
  end

  describe "12. A render costs a fixed number of queries" do
    test "the cost does not grow with the catalogue", %{principal: principal} do
      holdings(3, "photograph")
      small = cost(principal)

      holdings(40, "photograph")
      larger = cost(principal)

      assert larger == small,
             "a render cost #{small} queries over 3 holdings and #{larger} over 43"
    end

    test "a render makes no more queries than the bound", %{principal: principal} do
      # A render queries the entries, their names, what each of them is, what
      # carries it and at what shape, what it is held as, how much
      # it gathers, who it credits and the cover it wears, the query's total and the whole
      # catalogue's, the bytes it takes and when the first of it arrived, how many of it
      # nothing credits, a distribution per narrowable axis, this principal's own looking
      # and the works it names, the overdue holdings, the undated ones, the unkinded ones
      # and the undecided pairs. Resolving a set of names is itself bounded in three, and
      # the page resolves two — the entries and the agents they credit — so the list
      # describes what the queries are for rather than giving one phrase per query.
      #
      # More than thirty fails and reports the number. An axis costs one query however many
      # values it offers, and a row costs none.
      holdings(5, "photograph")

      assert cost(principal) <= 30, "a render now costs #{cost(principal)} queries"
    end

    test "the cost does not grow with how many values a facet offers",
         %{principal: principal} do
      holdings(2, "photograph")
      one_value = cost(principal)

      for category <- ~w(document album music_recording video_game comic_issue audiobook) do
        holdings(2, category)
      end

      seven_values = cost(principal)

      assert seven_values == one_value,
             "a render cost #{one_value} queries with one facet value and " <>
               "#{seven_values} with seven"
    end

    test "the cost does not grow with how many rows are shown", %{principal: principal} do
      holdings(40, "photograph")

      few = cost(principal, 5)
      many = cost(principal, 40)

      assert many == few, "a render cost #{few} queries for 5 rows and #{many} for 40"
    end

    test "a narrowed render costs no more than an unnarrowed one", %{principal: principal} do
      holdings(10, "photograph")
      holdings(10, "document")

      bare = cost(principal)
      narrowed = cost(principal, 60, %{"category" => "photograph"})

      # A narrowing adds the axis's own count of what is currently held, and nothing
      # that grows: one more query, whatever is being narrowed by.
      assert narrowed - bare <= 1,
             "narrowing cost #{narrowed - bare} extra queries"
    end

    test "Continue costs the same however much has been left off", %{principal: principal} do
      left_off(principal, 1)
      one = continued_cost(principal)

      left_off(principal, 10)
      many = continued_cost(principal)

      assert many == one, "Continue cost #{one} queries for one entry and #{many} for eleven"
    end

    test "a search costs the same however many holdings it reaches", %{principal: principal} do
      # Every result is ordered before the page is taken, since §6.4 orders by a name only
      # resolution decides; resolution over a set is bounded, so the count holds anyway.
      holdings(3, "photograph")
      few = searched_cost(principal, "photograph")

      holdings(40, "photograph")
      many = searched_cost(principal, "photograph")

      assert many == few, "a search cost #{few} queries reaching 3 and #{many} reaching 43"
    end
  end

  describe "what a surface is handed" do
    test "the entries are bounded and the total is of the whole query",
         %{principal: principal} do
      holdings(10, "photograph")

      {:ok, query} = Query.parse("everything", %{})
      surface = Browse.surface(query, principal.id, %Profile{}, 4)

      assert [_one, _two, _three, _four] = surface.entries
      assert surface.total == 10
    end

    test "every facet axis and every door is answered", %{principal: principal} do
      holdings(1, "photograph")

      {:ok, query} = Query.parse("everything", %{})
      surface = Browse.surface(query, principal.id, %Profile{})

      assert Enum.sort(Map.keys(surface.facets)) ==
               Enum.sort(Pluteus.Surfaces.Registry.facets())

      assert [_looking, _unverified, _undated, _unkinded, _undecided] = surface.unfinished
      assert surface.query == %{query | principal_id: principal.id, profile: %Profile{}}
    end

    # §14.3 makes a mode selecting on consumption one principal's own, and the surface is
    # what every count is taken against, so whose it is travels with the query rather
    # than beside it.
    test "the surface names whose query it is", %{principal: principal} do
      {:ok, query} = Query.parse("continue", %{})

      assert Browse.surface(query, principal.id, %Profile{}).query.principal_id ==
               principal.id
    end

    test "a continue surface that names no principal refuses rather than answering" do
      {:ok, query} = Query.parse("continue", %{})

      assert_raise ArgumentError, ~r/names none/, fn -> Browse.Entries.selected(query) end
    end
  end

  defp cost(principal, limit \\ 60, params \\ %{}) do
    {:ok, query} = Query.parse("everything", params)

    queries_during(fn -> Browse.surface(query, principal.id, %Profile{}, limit) end) |> length()
  end

  defp continued_cost(principal) do
    {:ok, query} = Query.parse("continue", %{})

    queries_during(fn -> Browse.surface(query, principal.id, %Profile{}) end) |> length()
  end

  # Films left part way through.
  defp left_off(principal, count) do
    for number <- 1..count do
      %{work: film, device: device} = resumable_work!(principal.id, "Film #{number}")
      position!(principal.id, film.id, device.id)
    end
  end

  defp searched_cost(principal, term) do
    {:ok, query} = Query.parse_search(%{"q" => term})

    queries_during(fn -> Browse.surface(query, principal.id, %Profile{}) end) |> length()
  end

  defp holdings(count, category) do
    for _each <- 1..count do
      {:ok, %{work: work}} =
        Catalog.create_work(%{nomen_string: "a #{category}", provenance: :automatic})

      {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)

      work.id
    end
  end
end
