defmodule PluteusWeb.Performance.FiguresTest do
  @moduledoc "How the performance pages say times, shares and names, and lay out a query's text."

  use ExUnit.Case, async: true

  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Performance.Reading
  alias PluteusWeb.Performance.Sql

  test "a time is said in the two largest units that hold it" do
    for {took, said} <- [
          {nil, "–"},
          {0, "0 ms"},
          {40, "<0.1 ms"},
          {400, "0.4 ms"},
          {9_949, "9.9 ms"},
          {9_950, "10 ms"},
          {999_499, "999 ms"},
          {999_500, "1.0 s"},
          {12_900_000, "12.9 s"},
          {59_949_999, "59.9 s"},
          {60_000_000, "1 min"},
          {1_345_000_000, "22 min 25 s"},
          {3_600_000_000, "1 h"},
          {5_400_000_000, "1 h 30 min"}
        ],
        do: assert(Figures.time(took) == said)
  end

  test "a share that rounds to nothing is not said to be nothing" do
    assert Figures.share(1, 1_000) == "<1%"
    assert Figures.share(0, 1_000) == "0%"
    assert Figures.share(0, 0) == "0%"
    assert Figures.share(62, 100) == "62%"
  end

  test "a page is called what the interface calls it" do
    assert Figures.name({:page, "/everything"}) == "Home"
    assert Figures.name({:page, "/findings"}) == "Findings"
    assert Figures.name({:page, "/findings/kinds/:kind"}) == "Findings · one kind"
    assert Figures.name({:page, "/no/such/page"}) == "/no/such/page"
    assert Figures.name({:job, "PlaceAcquisitions"}) == "PlaceAcquisitions"
  end

  test "a kind of work is read back from its address" do
    for key <- [{:page, "/works/:id"}, {:request, "GET /assets/:id/content"}, {:job, "Purge"}],
        do: assert(key |> Figures.to_param() |> Figures.from_param() == {:ok, key})

    assert Figures.from_param("nonsense") == :error
    assert Figures.from_param("nonsense:/works") == :error
  end

  test "a query's text breaks at its clauses and nests by its brackets" do
    sql =
      ~s|SELECT a."id" FROM "a" AS a WHERE (a."x" = 'FROM (') AND a."id" IN (SELECT b."id" FROM "b" AS b) LIMIT 5|

    assert Sql.lines(sql) == [
             ~s|SELECT a."id"|,
             ~s|FROM "a" AS a|,
             ~s|WHERE (a."x" = 'FROM (')|,
             ~s|  AND a."id" IN (|,
             ~s|  SELECT b."id"|,
             ~s|  FROM "b" AS b|,
             ~s|)|,
             ~s|LIMIT 5|
           ]
  end

  test "laying a query out loses none of its text" do
    sql = ~s|WITH x AS (SELECT 1 AS "a""b") SELECT * FROM x UNION ALL SELECT ')' WHERE 1 = $1|

    squeezed = &String.replace(&1, ~r/\s/, "")
    assert sql |> Sql.lines() |> Enum.join() |> squeezed.() == squeezed.(sql)
  end

  test "an excerpt begins where a query differs from its neighbours" do
    shared = String.duplicate("same ", 40)

    assert Sql.excerpt(shared <> "one", [shared <> "two"]) =~ "one"
    assert Sql.excerpt("é" <> shared, ["è" <> shared]) =~ "é"
    assert Sql.excerpt("select 1", []) == "select 1"
  end

  test "the rows a search finds are ordered, those without a figure last" do
    rows = [%{name: "a", took: nil}, %{name: "b", took: 1}, %{name: "C", took: 3}]

    ordered = fn direction ->
      rows |> Reading.chosen("", :took, direction, & &1.name) |> Enum.map(& &1.name)
    end

    assert ordered.(:desc) == ["C", "b", "a"]
    assert ordered.(:asc) == ["b", "C", "a"]
    assert [%{name: "C"}] = Reading.chosen(rows, "c", :took, :desc, & &1.name)
  end

  test "a histogram's bars hold every run, and the marked time falls among them" do
    for spread <- [%{40 => 1}, %{40 => 2, 41 => 3, 95 => 1}] do
      drawn = Reading.histogram(spread, 1_100)

      assert Enum.count(drawn.bars) in 1..12
      assert Enum.sum_by(drawn.bars, & &1.runs) == spread |> Map.values() |> Enum.sum()
      assert drawn.marked >= 0 and drawn.marked <= 100
      assert drawn.axis.top >= drawn.bars |> Enum.map(& &1.runs) |> Enum.max()
    end
  end
end
