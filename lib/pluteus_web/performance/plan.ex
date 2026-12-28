defmodule PluteusWeb.Performance.Plan do
  @moduledoc "How Postgres would run a recorded query, estimated without the values it was given."

  alias PluteusWeb.Performance
  alias PluteusWeb.Words

  @planned ~r/\A\s*(?:SELECT|WITH|INSERT|UPDATE|DELETE)\b/i

  @said %{
    "Seq Scan" => "Whole table read",
    "Index Scan" => "Index read",
    "Index Only Scan" => "Index-only read",
    "Bitmap Heap Scan" => "Rows by bitmap",
    "Bitmap Index Scan" => "Index bitmap",
    "Tid Scan" => "Row address read",
    "CTE Scan" => "Subquery read",
    "Subquery Scan" => "Subquery read",
    "Function Scan" => "Function read",
    "ModifyTable" => "Write"
  }

  @joins %{"Nested Loop" => "Nested loop", "Hash Join" => "Hash", "Merge Join" => "Merge"}

  @names ["Index Name", "Relation Name", "CTE Name", "Function Name", "Subplan Name"]

  @typedoc "One step of a plan, by how deep it sits beneath the first."
  @type step :: %{
          depth: non_neg_integer(),
          does: String.t(),
          name: String.t() | nil,
          rows: non_neg_integer(),
          cost: float()
        }

  @doc "The steps of a query's plan, or why there are none."
  @spec of(Performance.statement()) :: {:ok, [step()]} | {:refused, String.t()} | :unplanned
  def of(%{sql: sql, repo: repo}) do
    if sql =~ @planned, do: planned(repo, sql), else: :unplanned
  end

  defp planned(repo, sql) do
    asked = "EXPLAIN (GENERIC_PLAN, FORMAT JSON) " <> sql

    case repo.query(asked, [], query_type: :text, telemetry_event: nil, log: false) do
      {:ok, %{rows: [[text]]}} ->
        [%{"Plan" => plan}] = Jason.decode!(text)
        {:ok, steps(plan, 0)}

      {:error, %Postgrex.Error{postgres: %{message: message}}} ->
        {:refused, message}
    end
  end

  defp steps(plan, depth) do
    step = %{
      depth: depth,
      does: does(plan),
      name: Enum.find_value(@names, &plan[&1]),
      rows: plan["Plan Rows"],
      cost: plan["Total Cost"]
    }

    [step | Enum.flat_map(Map.get(plan, "Plans", []), &steps(&1, depth + 1))]
  end

  defp does(%{"Node Type" => type, "Join Type" => "Inner"}) when is_map_key(@joins, type),
    do: "#{@joins[type]} join"

  defp does(%{"Node Type" => type, "Join Type" => join}) when is_map_key(@joins, type),
    do: "#{@joins[type]} #{String.downcase(join)} join"

  defp does(%{"Node Type" => type}),
    do: Map.get_lazy(@said, type, fn -> type |> String.downcase() |> Words.capitalized() end)
end
