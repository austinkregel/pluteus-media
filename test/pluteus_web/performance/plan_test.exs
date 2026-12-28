defmodule PluteusWeb.Performance.PlanTest do
  @moduledoc "How a recorded query's plan is asked for and read."

  use Pluteus.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Browse.Counts
  alias Pluteus.Browse.Query
  alias Pluteus.Repo
  alias PluteusWeb.Performance
  alias PluteusWeb.Performance.Plan

  defp of(sql), do: Plan.of(%{sql: sql, repo: Repo})

  test "a query is planned without the values it was given" do
    assert {:ok, [%{depth: 0, rows: rows, cost: cost} | _beneath] = steps} =
             of("SELECT p.id FROM principals AS p WHERE p.username = $1 AND p.role = $2")

    assert is_integer(rows) and is_float(cost)
    assert Enum.any?(steps, &(&1.name != nil and &1.name =~ "principals"))
  end

  test "each step stands beneath the one it feeds" do
    assert {:ok, steps} =
             of("SELECT count(*) FROM principals AS a JOIN principals AS b ON a.role = b.role")

    assert hd(steps).depth == 0
    assert steps |> Enum.map(& &1.depth) |> Enum.max() >= 2
    assert Enum.any?(steps, &(&1.does =~ "join"))
  end

  test "every query the browse page runs is planned" do
    :ok = Performance.reset()
    {:ok, query} = Query.parse("everything", %{})
    Counts.for_query(query, 0)

    asked =
      Enum.filter(Performance.statements(), &(&1.repo == Repo and &1.sql =~ ~r/\A(SELECT|WITH)/))

    assert asked != []

    for statement <- asked do
      assert {:ok, steps} = Plan.of(statement)
      assert Enum.any?(steps, &(&1.name != nil)), "no table is read by #{statement.sql}"
    end
  end

  test "a query Postgres will not plan is refused with its reason" do
    assert {:refused, reason} = of("SELECT no_such_column FROM principals")
    assert reason =~ "no_such_column"
  end

  test "what is no query of rows is not planned" do
    assert of("begin") == :unplanned
    assert of("savepoint one") == :unplanned
  end

  test "asking for a plan writes nothing and is not recorded" do
    :ok = Performance.reset()
    before = Repo.aggregate(from(p in "principals", select: p.id), :count)

    assert {:ok, _steps} = of("DELETE FROM principals WHERE username = $1")

    assert Repo.aggregate(from(p in "principals", select: p.id), :count) == before
    refute Enum.any?(Performance.statements(), &(&1.sql =~ "EXPLAIN"))
  end
end
