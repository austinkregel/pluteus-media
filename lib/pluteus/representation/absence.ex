defmodule Pluteus.Representation.Absence do
  @moduledoc "What establishes the state of a field that holds no value."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations.Annotation
  alias Pluteus.Annotations.ToolVersion
  alias Pluteus.Ingest.Finding
  alias Pluteus.Repo
  alias Pluteus.Representation.Registry

  defstruct asserted: %{}, failed: MapSet.new()

  @type t :: %__MODULE__{asserted: %{String.t() => atom()}, failed: MapSet.t(String.t())}

  @doc "The evidence for each of many res, keyed by identifier."
  @spec for_res([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => t()}
  def for_res([]), do: %{}

  def for_res(res_ids) do
    asserted = asserted(res_ids)
    failed = failed(res_ids)

    Map.new(res_ids, fn res_id ->
      {res_id,
       %__MODULE__{
         asserted: Map.get(asserted, res_id, %{}),
         failed: Map.get(failed, res_id, MapSet.new())
       }}
    end)
  end

  @doc "The evidence for one res."
  @spec for_one(Ecto.UUID.t()) :: t()
  def for_one(res_id), do: Map.fetch!(for_res([res_id]), res_id)

  @doc "The state a field with no value is in, given the evidence and the catalog's own state."
  @spec state(t(), String.t(), atom()) :: atom()
  def state(%__MODULE__{} = evidence, field, otherwise) do
    cond do
      assertion = Map.get(evidence.asserted, field) -> assertion
      MapSet.member?(evidence.failed, field) -> :attempted_failed
      true -> otherwise
    end
  end

  defp asserted(res_ids) do
    Repo.all(
      from a in Annotation,
        where: a.target_id in ^res_ids,
        where: a.body_type == ^Annotation.absence(),
        where: not is_nil(a.principal_id),
        order_by: a.id,
        select: {a.target_id, a.body}
    )
    |> Enum.reduce(%{}, fn {res_id, body}, acc ->
      Map.update(
        acc,
        res_id,
        %{body["field"] => String.to_existing_atom(body["assertion"])},
        &Map.put(&1, body["field"], String.to_existing_atom(body["assertion"]))
      )
    end)
  end

  defp failed(res_ids) do
    current_sequence =
      from t in ToolVersion,
        where: t.tool == parent_as(:tool_version).tool,
        select: max(t.sequence)

    Repo.all(
      from f in Finding,
        join: tv in ToolVersion,
        as: :tool_version,
        on: tv.id == f.tool_version_id,
        where: f.stage == :analyse,
        where: f.input_id in ^res_ids,
        where: is_nil(f.cleared_at),
        where: tv.sequence == subquery(current_sequence),
        select: {f.input_id, tv.tool, f.detail}
    )
    |> Enum.reduce(%{}, fn {res_id, tool, detail}, acc ->
      failed = failed_fields(tool, detail)

      Map.update(acc, res_id, failed, &MapSet.union(&1, failed))
    end)
  end

  defp failed_fields(_tool, %{"field" => field}), do: MapSet.new([field])
  defp failed_fields(tool, _whole_run), do: fields_of(tool)

  defp fields_of(tool) do
    for field <- Registry.absence_fields(),
        derived = field["derived"],
        derived["tool"] == tool,
        into: MapSet.new() do
      field["name"]
    end
  end
end
