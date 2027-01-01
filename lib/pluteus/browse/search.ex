defmodule Pluteus.Browse.Search do
  @moduledoc "The holdings a term reaches, and the names each is reached through."

  import Ecto.Query

  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.Work
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Matching.Registry, as: MatchingRegistry
  alias Pluteus.Repo
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @typedoc "The order a list of results is in."
  @type basis :: :ordering | :resolved | :mixed

  @doc "Each work a term reaches, with the nomen it was reached through."
  @spec reaching(String.t(), Profile.t()) :: Ecto.Query.t()
  def reaching(term, %Profile{} = profile) do
    matching = matching(term, profile)

    own =
      from m in subquery(matching),
        join: w in Work,
        on: w.id == m.res_id,
        select: %{work_id: w.id, nomen_id: m.id}

    expressed =
      from m in subquery(matching),
        join: x in Expression,
        on: x.id == m.res_id,
        select: %{work_id: x.work_id, nomen_id: m.id}

    embodied =
      from m in subquery(matching),
        join: e in Embodiment,
        on: e.manifestation_id == m.res_id,
        join: x in Expression,
        on: x.id == e.expression_id,
        select: %{work_id: x.work_id, nomen_id: m.id}

    gathered =
      from m in subquery(matching),
        join: tx in Expression,
        on: tx.work_id == m.res_id,
        join: a in Aggregation,
        on: a.aggregated_expression_id == tx.id,
        join: ax in Expression,
        on: ax.id == a.aggregating_expression_id,
        select: %{work_id: ax.work_id, nomen_id: m.id}

    credited =
      from m in subquery(matching),
        join: c in subquery(Credit.in_force()),
        on: c.agent_id == m.res_id,
        left_join: x in Expression,
        on: x.id == c.expression_id,
        select: %{work_id: coalesce(c.work_id, x.work_id), nomen_id: m.id}

    own
    |> union_all(^expressed)
    |> union_all(^embodied)
    |> union_all(^gathered)
    |> union_all(^credited)
  end

  @doc "The works a term reaches."
  @spec works(String.t(), Profile.t()) :: Ecto.Query.t()
  def works(term, %Profile{} = profile) do
    from r in subquery(reaching(term, profile)), where: not is_nil(r.work_id), select: r.work_id
  end

  @doc "The names each result was reached through, keyed by work, identifiers left out."
  @spec matched([Ecto.UUID.t()], String.t(), Profile.t()) :: %{Ecto.UUID.t() => [String.t()]}
  def matched([], _term, _profile), do: %{}

  def matched(work_ids, term, %Profile{} = profile) do
    identifiers = MatchingRegistry.schemes()

    Repo.all(
      from r in subquery(reaching(term, profile)),
        join: n in Nomen,
        on: n.id == r.nomen_id,
        where: r.work_id in ^work_ids,
        where: is_nil(n.scheme) or n.scheme not in ^identifiers,
        distinct: true,
        select: {r.work_id, n.nomen_string}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {work_id, names} -> {work_id, Enum.sort(names)} end)
  end

  @doc "The name a result matched through, or nil when a name its row shows is one of them."
  @spec matched_through([String.t()], [String.t()]) :: String.t() | nil
  def matched_through(names, shown) do
    if Enum.any?(names, &(&1 in shown)), do: nil, else: List.first(names)
  end

  @doc "Results in the order the surface states, with that basis."
  @spec ordered([Ecto.UUID.t()], Profile.t()) :: {[Ecto.UUID.t()], basis()}
  def ordered([], _profile), do: {[], :resolved}

  def ordered(work_ids, %Profile{} = profile) do
    names = Resolution.resolve_many(work_ids, profile)
    orderings = orderings(work_ids, profile)

    sorted =
      Enum.sort_by(work_ids, fn id ->
        key = orderings[id] || Map.fetch!(names, id).nomen_string
        {String.downcase(key), id}
      end)

    {sorted, basis(map_size(orderings), length(work_ids))}
  end

  defp basis(0, _results), do: :resolved
  defp basis(results, results), do: :ordering
  defp basis(_some, _results), do: :mixed

  defp orderings(work_ids, profile) do
    from(n in Nomen,
      where: n.res_id in ^work_ids,
      where: n.scheme == ^Surfaces.ordering_scheme(),
      group_by: n.res_id,
      select: {n.res_id, min(n.nomen_string)}
    )
    |> Resolution.assigned_for(profile)
    |> Repo.all()
    |> Map.new()
  end

  defp matching(term, profile) do
    from(n in Nomen,
      where: ilike(n.nomen_string, ^pattern(term)),
      where: n.id not in subquery(from b in RecycledRes, select: b.res_id),
      where: n.id not in subquery(from t in Tombstone, select: t.res_id),
      select: %{id: n.id, res_id: n.res_id}
    )
    |> Resolution.assigned_for(profile)
  end

  @doc "The `ILIKE` pattern of any text that holds a term."
  @spec pattern(String.t()) :: String.t()
  def pattern(term) do
    escaped = String.replace(term, ["\\", "%", "_"], &("\\" <> &1))

    "%" <> escaped <> "%"
  end
end
