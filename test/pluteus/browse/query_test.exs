defmodule Pluteus.Browse.QueryTest do
  @moduledoc """
  What a browse surface is showing, and how a narrowing is added, removed and linked to
  (spec-10 §9.2, §9.3, §9.4).

  Pure, so it is exercised directly: the catalog decides what a query *holds* and this
  decides what the query *is*, and the second is where a wrong answer would be silent.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Browse.Query
  alias Pluteus.Surfaces.Registry, as: Surfaces

  describe "§9.2. A query is a mode and the facets narrowing it" do
    test "a mode with no parameters narrows nothing" do
      assert {:ok, query} = Query.parse("everything", %{})

      assert query.mode == "everything"
      refute Query.narrowed?(query)
      assert Query.narrowings(query) == []
    end

    test "every mode the registry names can be asked for" do
      for mode <- Surfaces.browse_modes() do
        assert {:ok, %Query{mode: ^mode}} = Query.parse(mode, %{})
      end
    end

    test "a mode outside the registry is refused rather than answered" do
      assert {:error, {:unknown_mode, "shuffle"}} = Query.parse("shuffle", %{})
    end

    test "a parameter naming no axis is not a facet" do
      # A surface's own paging and format parameters reach this in the same map.
      assert {:ok, query} = Query.parse("everything", %{"after" => "x", "_format" => "html"})

      refute Query.narrowed?(query)
    end
  end

  describe "§9.3. Values are disjunctive within an axis and conjunctive across them" do
    test "two values on one axis are both carried" do
      assert {:ok, query} = Query.parse("everything", %{"category" => "photograph,document"})

      assert Enum.sort(Query.on(query, "category")) == ["document", "photograph"]
    end

    test "two axes are carried independently" do
      assert {:ok, query} =
               Query.parse("everything", %{"category" => "photograph", "decade" => "1950"})

      assert Query.on(query, "category") == ["photograph"]
      assert Query.on(query, "decade") == ["1950"]
    end

    test "an axis nothing names carries nothing" do
      assert {:ok, query} = Query.parse("everything", %{"category" => "photograph"})

      for axis <- Surfaces.facets() -- ["category"] do
        assert Query.on(query, axis) == []
      end
    end

    test "a value repeated in a parameter is carried once" do
      assert {:ok, query} = Query.parse("everything", %{"category" => "document,document"})

      assert Query.on(query, "category") == ["document"]
    end

    test "surrounding space and empty values do not make a narrowing" do
      assert {:ok, query} = Query.parse("everything", %{"category" => " document , ,"})

      assert Query.on(query, "category") == ["document"]
    end
  end

  describe "§9.3. A closed vocabulary refuses what it does not hold" do
    test "a category outside the registry is refused" do
      assert {:error, {:unknown_category, "sculpture"}} =
               Query.parse("everything", %{"category" => "sculpture"})
    end

    test "one bad value refuses the request rather than narrowing by the rest" do
      # Narrowing by the half that parsed would answer a question nobody asked.
      assert {:error, {:unknown_category, _one}} =
               Query.parse("everything", %{"category" => "document,sculpture"})
    end

    test "an axis nothing narrows by is refused rather than carried" do
      # A query carrying one would reach the narrowing and raise there, which on a
      # rendered surface is a crash and not an answer. What a query can express is what
      # an address can ask for.
      assert {:error, {:inert_axis, "language"}} =
               Query.parse("everything", %{"language" => "en"})
    end

    test "the holdings crediting nobody are not a value of the person axis" do
      assert {:error, {:no_absence, "person"}} =
               Query.parse("everything", %{"person" => "none"})
    end

    test "an axis's absence is a value of it, a category's among them" do
      # A category is refused against its closed vocabulary, and the absence is the one
      # value outside it that names something: the holdings no kind is recorded for.
      assert {:ok, %{facets: %{"category" => ["none"], "place" => ["none"]}}} =
               Query.parse("everything", %{"category" => "none", "place" => "none"})
    end

    test "a year is four digits and a day is a calendar date, spelled one way" do
      assert {:ok, query} =
               Query.parse("everything", %{"year" => "2003", "arrived" => "2026-09-20"})

      assert Query.on(query, "year") == ["2003"]
      assert Query.on(query, "arrived") == ["2026-09-20"]

      assert {:error, {:not_a_year, "03"}} = Query.parse("everything", %{"year" => "03"})
      assert {:error, {:not_a_year, "2000s"}} = Query.parse("everything", %{"year" => "2000s"})

      for malformed <- ["2026-9-20", "20260920", "2026-02-30", "yesterday"] do
        assert {:error, {:not_a_day, ^malformed}} =
                 Query.parse("everything", %{"arrived" => malformed})
      end
    end

    test "every axis a query admits is one something narrows by" do
      for axis <- Query.narrowable_axes() do
        assert axis in Surfaces.facets(),
               "#{axis} can be asked for and is not a facet this release names"
      end
    end

    test "an identifier-valued axis is not bounded by any registry" do
      # No registry knows the household's own people and places. An identifier naming
      # nothing selects nothing, which is an empty surface rather than a bad request.
      id = "01a10000-0000-7000-8000-000000000000"

      assert {:ok, query} = Query.parse("everything", %{"person" => id})

      assert Query.on(query, "person") == [id]
    end
  end

  describe "§9.4. Each narrowing is removable on its own" do
    test "removing one value of an axis keeps the others" do
      {:ok, query} =
        Query.parse("everything", %{"decade" => "1950,1960", "category" => "document"})

      widened = Query.widen(query, "decade", "1950")

      assert Query.on(widened, "decade") == ["1960"]
      assert Query.on(widened, "category") == ["document"]
    end

    test "removing the last value of an axis leaves the axis absent, not empty" do
      {:ok, query} = Query.parse("everything", %{"decade" => "1950"})

      widened = Query.widen(query, "decade", "1950")

      refute Query.narrowed?(widened)
      assert Query.to_params(widened) == %{}
    end

    test "adding a value already carried narrows no further" do
      {:ok, query} = Query.parse("everything", %{"category" => "document"})

      assert Query.narrow(query, "category", "document") == query
    end

    test "adding a value to an axis that carried none narrows by it" do
      {:ok, query} = Query.parse("everything", %{})

      assert Query.on(Query.narrow(query, "decade", "1950"), "decade") == ["1950"]
    end

    test "removing a value nothing carried changes nothing" do
      {:ok, query} = Query.parse("everything", %{"category" => "document"})

      assert Query.widen(query, "decade", "1950") == query
    end
  end

  describe "§9.4. The query is the address" do
    test "parameters round-trip, so a narrowed surface can be linked to" do
      params = %{"category" => "photograph,document", "decade" => "1950"}

      {:ok, query} = Query.parse("everything", params)
      {:ok, again} = Query.parse("everything", Query.to_params(query))

      assert again == query
    end

    test "one query has one address, whatever order its values arrived in" do
      {:ok, one} = Query.parse("everything", %{"category" => "document,photograph"})
      {:ok, other} = Query.parse("everything", %{"category" => "photograph,document"})

      assert Query.to_params(one) == Query.to_params(other)
    end

    test "the chips are rendered in a stable order whatever the parameters' was" do
      {:ok, query} =
        Query.parse("everything", %{"decade" => "1960,1950", "category" => "document"})

      assert Query.narrowings(query) == [
               {"category", "document"},
               {"decade", "1950"},
               {"decade", "1960"}
             ]
    end
  end
end
