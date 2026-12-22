defmodule Pluteus.Matching.Conclusions do
  @moduledoc "Writes the identifiers, equations and contradictions a corpus's answer licenses."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Ingest
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.Equation
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Registry
  alias Pluteus.Repo

  @typedoc "What writing one identifier came to: its res, scheme, value and outcome."
  @type written :: %{String.t() => String.t()}

  @doc "Writes an identifier as a nomen in its scheme, assigned by an agent."
  @spec written(
          Ecto.UUID.t(),
          String.t(),
          String.t(),
          Ecto.UUID.t(),
          :directly | {:through, MatchRecord.t()}
        ) ::
          written()
  def written(res, scheme, value, agent, reached \\ :directly) do
    existing = Repo.all(from n in Nomen, where: n.res_id == ^res and n.scheme == ^scheme)
    outcome = outcome(existing, value, Registry.several?(scheme), reached)

    case outcome do
      "written" ->
        create_identifier!(res, scheme, value, agent)

      "replaced" ->
        Repo.delete_all(from n in Nomen, where: n.id in ^Enum.map(existing, & &1.id))
        create_identifier!(res, scheme, value, agent)

      "contradicted" ->
        {:through, record} = reached
        contradicted!(record, scheme, [value | Enum.map(existing, & &1.nomen_string)])

      _held_or_settled ->
        :unchanged
    end

    %{"res" => res, "scheme" => scheme, "value" => value, "outcome" => outcome}
  end

  defp outcome(existing, value, several, reached) do
    cond do
      Enum.any?(existing, &(&1.nomen_string == value)) -> "held"
      several -> "written"
      Enum.any?(existing, &(&1.provenance != :automatic)) -> "settled"
      existing != [] and reached != :directly -> "contradicted"
      existing != [] -> "replaced"
      true -> "written"
    end
  end

  defp create_identifier!(res, scheme, value, agent) do
    {:ok, _} =
      Catalog.create_nomen(%{
        res_id: res,
        nomen_string: value,
        scheme: scheme,
        provenance: :automatic,
        assigner_id: agent
      })
  end

  @doc "The equations an identifier the res took licenses."
  @spec equations_after(written(), MatchRecord.t()) :: [map()]
  def equations_after(%{"outcome" => outcome} = written, record)
      when outcome in ["written", "replaced", "held"],
      do: equations(written["res"], written["scheme"], written["value"], record)

  def equations_after(_not_taken, _record), do: []

  defp equations(res, scheme, value, record) do
    case level(Registry.level(scheme)) do
      nil ->
        []

      level ->
        others =
          scheme
          |> Catalog.nomens_by_external_identifier(value)
          |> Enum.map(& &1.res_id)
          |> Enum.reject(&(&1 == res))
          |> Lifecycle.live_among()
          |> Enum.sort()

        equated(res, others, level, %{"scheme" => scheme, "value" => value}, record)
    end
  end

  defp equated(_res, [], _level, _identifier, _record), do: []

  defp equated(res, [other | rest], level, identifier, record) do
    {outcome, detail} = Equation.equate(res, other, level, identifier, record)

    further =
      case {outcome, [res, other] |> Lifecycle.live_among() |> MapSet.to_list()} do
        {:equated, [survivor]} -> equated(survivor, rest, level, identifier, record)
        {:equated, [_, _]} -> equated(res, [other | rest], level, identifier, record)
        {_not_equated, [_, _]} -> equated(res, rest, level, identifier, record)
      end

    [Map.put(detail, "outcome", Atom.to_string(outcome)) | further]
  end

  defp level("expression"), do: :same_expression
  defp level("work"), do: :same_work
  defp level("aggregating_work"), do: :same_work
  defp level(_manifestation), do: nil

  @doc "Records that a holding's evidence names two values where its scheme allows one."
  @spec contradicted!(MatchRecord.t(), String.t(), [String.t()]) :: Ingest.Finding.t()
  def contradicted!(record, scheme, values) do
    Ingest.record_finding(%{
      stage: :match,
      kind: "identifiers_contradict",
      permanent: true,
      acquisition_id: record.asset_id,
      detail: %{"scheme" => scheme, "values" => values, "match_record" => record.id}
    })
  end

  @doc "Marks a record applied, with what applying it concluded, and answers its state."
  @spec finish(MatchRecord.t(), map()) :: atom()
  def finish(record, conclusion) do
    record
    |> MatchRecord.concluded_changeset(%{state: :applied, conclusion: conclusion})
    |> Repo.update!()
    |> Map.fetch!(:state)
  end
end
