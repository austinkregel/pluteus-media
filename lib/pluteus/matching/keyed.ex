defmodule Pluteus.Matching.Keyed do
  @moduledoc """
  The match records a corpus's stages keep about the res a holding's identifiers name,
  whichever corpus they are kept for (spec-05 §6, §7): which res are keyed already, which
  holdings are held back, a key recorded, a record resolved from an older snapshot
  succeeded so it is resolved again from the newer one, and the resolved ones applied.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Lifecycle
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Registry
  alias Pluteus.Principals
  alias Pluteus.Repo

  @doc """
  The `{res, scheme}` pairs among `res_ids` that already carry a current record for
  `corpus`.
  """
  @spec current(String.t(), [Ecto.UUID.t()]) :: MapSet.t({Ecto.UUID.t(), String.t()})
  def current(corpus, res_ids) do
    Repo.all(
      from m in MatchRecord,
        where: m.source == ^corpus and is_nil(m.superseded_by_id) and m.res_id in ^res_ids,
        select: {m.res_id, m.scheme}
    )
    |> MapSet.new()
  end

  @doc """
  The holdings carrying an open matching finding, which are out of due work until a person
  clears it (§12).
  """
  @spec blocked() :: Ecto.Query.t()
  def blocked do
    from f in Finding,
      where: f.stage == :match and is_nil(f.cleared_at) and not is_nil(f.acquisition_id),
      select: f.acquisition_id
  end

  @doc """
  Records the key a holding carries for one scheme about the res it identifies, or, with
  state `:empty`, that it carries none. A res already carrying a current record for the
  scheme and corpus keeps it.
  """
  @spec record(String.t(), Ecto.UUID.t(), Ecto.UUID.t(), String.t(), map(), atom(), map() | nil) ::
          MatchRecord.t()
  def record(corpus, asset_id, res, scheme, query, state, conclusion \\ nil),
    do: record_as(%MatchRecord{}, corpus, asset_id, res, scheme, query, state, conclusion)

  defp record_as(record, corpus, asset_id, res, scheme, query, state, conclusion) do
    record
    |> MatchRecord.keyed_changeset(%{
      res_id: res,
      asset_id: asset_id,
      scheme: scheme,
      source_kind: :corpus,
      source: corpus,
      rank: "corpus",
      rank_order: Registry.rank_order(),
      query: query,
      state: state,
      conclusion: conclusion
    })
    |> Repo.insert!(
      on_conflict: :nothing,
      conflict_target:
        {:unsafe_fragment, "(res_id, scheme, source) WHERE superseded_by_id IS NULL"}
    )
  end

  @doc """
  Makes a keyed successor for up to `limit` of `corpus`'s records drawn from a snapshot
  older than `stated_on` (§6.5, §8.7), so each is resolved again from the newer one.
  """
  @spec succeed_stale(String.t(), Date.t(), pos_integer()) :: :ok
  def succeed_stale(corpus, stated_on, limit) do
    stale =
      Repo.all(
        from m in MatchRecord,
          where: m.source == ^corpus and is_nil(m.superseded_by_id),
          where: m.state in [:resolved, :applied, :candidate, :empty],
          where: not is_nil(m.snapshot_on) and m.snapshot_on < ^stated_on,
          order_by: m.id,
          limit: ^limit
      )

    for record <- stale do
      {:ok, _keyed} =
        Repo.transaction(fn ->
          successor = UUIDv7.generate()
          record |> MatchRecord.superseded_changeset(successor) |> Repo.update!()

          record_as(
            %MatchRecord{id: successor},
            corpus,
            record.asset_id,
            record.res_id,
            record.scheme,
            record.query,
            :keyed,
            nil
          )
        end)
    end

    :ok
  end

  @doc """
  Applies up to `limit` of `corpus`'s resolved records, each in a transaction of its own
  as the System principal. `conclude` writes what a record's answer licenses and answers
  the state it leaves the record in.

  A record about a res in the bin is not due: the catalog does not hold what its answer is
  about, and an equation that recycled it has given what it held to the res it was equated
  with. The record keeps its answer, and is due again if the res is restored. An equation
  one record licenses may recycle the res a later one in the same pass is about, so each
  is asked about again at its turn, and answers `:waiting`.
  """
  @spec apply_due(String.t(), pos_integer(), (MatchRecord.t() -> atom())) ::
          [{Ecto.UUID.t(), term()}]
  def apply_due(corpus, limit, conclude) do
    Repo.all(
      from m in MatchRecord,
        where: m.source == ^corpus and m.state == :resolved and is_nil(m.superseded_by_id),
        where: m.asset_id not in subquery(blocked()),
        where: m.res_id not in subquery(from b in RecycledRes, select: b.res_id),
        where: m.res_id not in subquery(from t in Tombstone, select: t.res_id),
        order_by: m.id,
        limit: ^limit
    )
    |> Enum.map(fn record ->
      {record.id,
       Ingest.isolated(:match, %{acquisition_id: record.asset_id}, fn ->
         apply_answer(record, conclude)
       end)}
    end)
  end

  defp apply_answer(record, conclude) do
    Actor.as(Principals.system!().id, fn ->
      {:ok, state} = Repo.transaction(fn -> concluded_or_waiting(record, conclude) end)
      state
    end)
  end

  defp concluded_or_waiting(record, conclude) do
    case Lifecycle.state(record.res_id) do
      {:live, _res} -> conclude.(record)
      {:recycled, _res, _recycling} -> :waiting
      {:purged, _res, _tombstone} -> :waiting
    end
  end
end
