defmodule PluteusWeb.Findings.Listing do
  @moduledoc "Pages of findings, one after another, with what each finding is about."

  alias Pluteus.Catalog.Profile
  alias Pluteus.Findings
  alias Pluteus.Ingest.Affects
  alias PluteusWeb.Findings.Affected

  @type t :: %{
          rows: [Findings.row()],
          next: String.t() | nil,
          affected: %{Ecto.UUID.t() => [Affects.affected()]},
          holdings: Affected.holdings()
        }

  @doc "A page of findings with what they are about."
  @spec of(
          %{:rows => [Findings.row()], :next => String.t() | nil, optional(atom()) => term()},
          Profile.t()
        ) ::
          t()
  def of(%{rows: rows, next: next}, %Profile{} = profile) do
    affected = rows |> Enum.map(& &1.finding) |> Affects.of()

    %{
      rows: rows,
      next: next,
      affected: affected,
      holdings: affected |> Map.values() |> Affected.holdings(profile)
    }
  end

  @doc "A listing with the page after it."
  @spec joined(t(), t()) :: t()
  def joined(listed, further) do
    %{
      listed
      | rows: Enum.uniq_by(listed.rows ++ further.rows, & &1.finding.id),
        next: further.next,
        affected: Map.merge(listed.affected, further.affected),
        holdings: Map.merge(listed.holdings, further.holdings)
    }
  end

  @doc "The identifiers of the findings listed."
  @spec ids(t()) :: [Ecto.UUID.t()]
  def ids(listed), do: Enum.map(listed.rows, & &1.finding.id)
end
