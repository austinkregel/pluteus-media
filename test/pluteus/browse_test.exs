defmodule Pluteus.BrowseTest do
  @moduledoc "What a render of a browse surface costs, in queries."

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
      holdings(5, "photograph")

      assert cost(principal) <= 30, "a render now costs #{cost(principal)} queries"
    end

    test "§9.3 the cost does not grow with how many values a facet offers",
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

    test "§6.4 a search costs the same however many holdings it reaches", %{principal: principal} do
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

    test "§14.3 the surface names whose query it is", %{principal: principal} do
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
