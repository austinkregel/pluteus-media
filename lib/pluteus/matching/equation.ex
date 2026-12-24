defmodule Pluteus.Matching.Equation do
  @moduledoc "Equates two res a match concludes are one, reported and reversible."

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Principals
  alias Pluteus.Repo

  @typedoc "The level an equation is at, which is the decision its pair is decided as."
  @type level :: :same_expression | :same_work

  @doc "Equates two expressions or two works, answering the equation or why it was not performed."
  @spec equate(Ecto.UUID.t(), Ecto.UUID.t(), level(), map(), MatchRecord.t()) ::
          {:equated, map()} | {:declined, map()} | {:already, map()}
  def equate(one, other, level, identifier, record) do
    [left, right] = Enum.sort([embodiment(one, level), embodiment(other, level)])
    pair = %{"left" => left, "right" => right, "identifier" => identifier}

    case Repo.get_by(Candidate, left_id: left, right_id: right) do
      %Candidate{decision: :distinct} = decided ->
        {:declined, Map.put(pair, "candidate", decided.id)}

      %Candidate{decision: decision} = decided when not is_nil(decision) ->
        {:already, Map.merge(pair, %{"candidate" => decided.id, "decision" => decision})}

      open ->
        candidate = open || raise!(left, right, level, record)

        {:ok, _decided} =
          Dedup.decide(candidate.id, level, Principals.system!().id, kept: left)

        equated =
          Map.merge(pair, %{"candidate" => candidate.id, "decision" => Atom.to_string(level)})

        report!(record, equated)
        {:equated, equated}
    end
  end

  defp embodiment(expression, :same_expression),
    do: expression |> Catalog.manifestations_of() |> Enum.map(& &1.id) |> Enum.min()

  defp embodiment(work, :same_work) do
    work
    |> Catalog.expressions_of()
    |> Enum.flat_map(&Catalog.manifestations_of(&1.id))
    |> Enum.map(& &1.id)
    |> Enum.min()
  end

  defp raise!(left, right, level, record) do
    %Candidate{}
    |> Candidate.raised_changeset(%{
      left_id: left,
      right_id: right,
      detected_at: DateTime.utc_now(),
      proposed: level,
      source: record.source,
      match_record_id: record.id
    })
    |> Repo.insert!()
  end

  defp report!(record, equated) do
    Ingest.record_finding(%{
      stage: :match,
      kind: "equated",
      permanent: true,
      digital_item_id: Repo.get!(Asset, record.asset_id).digital_item_id,
      detail: Map.put(equated, "match_record", record.id)
    })
  end
end
