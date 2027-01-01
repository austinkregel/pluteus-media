defmodule Pluteus.Catalog.Grouping do
  @moduledoc "A res carrying ordered members, and the order it carries them in."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Repo

  @doc "The works a grouping carries, in the order the relation carrying it puts them."
  @spec members_of(Ecto.UUID.t()) :: [Ecto.UUID.t()]
  def members_of(work_id) do
    case member_manifestations_of(work_id) do
      [] -> by_arrangement(work_id)
      manifestations -> works_embodying(manifestations)
    end
  end

  @doc "The manifestations a grouping carries, in the same order."
  @spec member_manifestations_of(Ecto.UUID.t()) :: [Ecto.UUID.t()]
  def member_manifestations_of(work_id) do
    case own_manifestation(work_id) do
      nil -> []
      manifestation_id -> leaves_under(manifestation_id)
    end
  end

  @doc "The grouping a work is a member of, or nil."
  @spec grouping_of(Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def grouping_of(work_id) do
    case aggregating(work_id) do
      nil -> enclosing(work_id)
      aggregating -> aggregating
    end
  end

  @typedoc "How a manifestation is a member of something: carried as a part, or only arranged."
  @type membership ::
          {:carried, Ecto.UUID.t(), [Ecto.UUID.t(), ...]} | {:arranged, Ecto.UUID.t()}

  @doc "The grouping each of these manifestations is a member of, and how."
  @spec memberships([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => membership()}
  def memberships(manifestation_ids) do
    carriers = outermost_of(manifestation_ids)
    wholes = carriers |> Map.values() |> Enum.uniq()
    groupings = works_embodied_by(wholes)
    arranged = parts_beneath(wholes)
    members = Map.new(wholes, &{&1, leaves(&1, arranged, nil)})

    carried =
      Map.new(carriers, fn {id, whole} ->
        live = Map.fetch!(members, whole)
        with_it = if id in live, do: live, else: leaves(whole, arranged, id)
        {id, {:carried, Map.fetch!(groupings, whole), with_it}}
      end)

    works = manifestation_ids |> Enum.reject(&is_map_key(carried, &1)) |> works_embodied_by()
    sets = works |> Map.values() |> aggregating_each()

    for {id, work} <- works, set = sets[work], into: carried, do: {id, {:arranged, set}}
  end

  @doc "The work whose own page presents each of these manifestations."
  @spec presented_by([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => Ecto.UUID.t()}
  def presented_by(manifestation_ids) do
    carriers = outermost_of(manifestation_ids)
    works = works_embodied_by(Enum.uniq(manifestation_ids ++ Map.values(carriers)))

    for id <- manifestation_ids,
        work = works[Map.get(carriers, id, id)],
        into: %{},
        do: {id, work}
  end

  @doc "Those of these manifestations with a position in everything carrying them."
  @spec numbered([Ecto.UUID.t()]) :: MapSet.t(Ecto.UUID.t())
  def numbered(manifestation_ids) do
    unplaced =
      Repo.all(
        from p in ManifestationPart,
          where: p.part_id in ^manifestation_ids and is_nil(p.position),
          select: p.part_id
      )

    manifestation_ids |> MapSet.new() |> MapSet.difference(MapSet.new(unplaced))
  end

  defp own_manifestation(work_id) do
    Repo.one(
      from b in Embodiment,
        join: x in Expression,
        on: x.id == b.expression_id,
        where: x.work_id == ^work_id,
        where: b.manifestation_id not in subquery(from p in ManifestationPart, select: p.part_id),
        order_by: b.manifestation_id,
        limit: 1,
        select: b.manifestation_id
    )
  end

  defp leaves_under(manifestation_id),
    do: leaves(manifestation_id, parts_beneath([manifestation_id]), nil)

  defp leaves(whole, arranged, asked) do
    arranged
    |> Map.get(whole, [])
    |> Enum.flat_map(fn {part, recycled?} ->
      under = if is_map_key(arranged, part), do: leaves(part, arranged, asked), else: [part]
      if recycled?, do: Enum.filter(under, &(&1 == asked)), else: under
    end)
  end

  defp parts_beneath(wholes, held \\ %{})
  defp parts_beneath([], held), do: held

  defp parts_beneath(wholes, held) do
    parts =
      Repo.all(
        from p in ManifestationPart,
          left_join: r in RecycledRes,
          on: r.res_id == p.part_id,
          where: p.whole_id in ^wholes,
          order_by: [asc_nulls_last: p.position, asc: p.part_id],
          select: {p.whole_id, {p.part_id, not is_nil(r.res_id)}}
      )

    parts
    |> Enum.map(fn {_whole, {part, _recycled?}} -> part end)
    |> parts_beneath(Map.merge(held, Enum.group_by(parts, &elem(&1, 0), &elem(&1, 1))))
  end

  defp works_embodying(manifestation_ids) do
    works =
      Map.new(
        Repo.all(
          from b in Embodiment,
            join: x in Expression,
            on: x.id == b.expression_id,
            where: b.manifestation_id in ^manifestation_ids,
            select: {b.manifestation_id, x.work_id}
        )
      )

    for manifestation_id <- manifestation_ids,
        work_id = works[manifestation_id],
        do: work_id
  end

  defp by_arrangement(work_id) do
    Repo.all(
      from a in Aggregation,
        join: aggregating in Expression,
        on: aggregating.id == a.aggregating_expression_id,
        join: aggregated in Expression,
        on: aggregated.id == a.aggregated_expression_id,
        where: aggregating.work_id == ^work_id,
        order_by: [asc_nulls_last: a.arrangement, asc: aggregated.id],
        select: aggregated.work_id
    )
  end

  defp aggregating(work_id), do: aggregating_each([work_id])[work_id]

  defp aggregating_each(work_ids) do
    Map.new(
      Repo.all(
        from a in Aggregation,
          join: aggregated in Expression,
          on: aggregated.id == a.aggregated_expression_id,
          join: aggregating in Expression,
          on: aggregating.id == a.aggregating_expression_id,
          where: aggregated.work_id in ^work_ids,
          distinct: aggregated.work_id,
          order_by: [aggregated.work_id, aggregating.work_id],
          select: {aggregated.work_id, aggregating.work_id}
      )
    )
  end

  defp enclosing(work_id) do
    with manifestation_id when is_binary(manifestation_id) <- any_manifestation(work_id),
         %{^manifestation_id => outermost} <- outermost_of([manifestation_id]),
         %{^outermost => grouping} when grouping != work_id <- works_embodied_by([outermost]) do
      grouping
    else
      _no_enclosing_manifestation -> nil
    end
  end

  defp works_embodied_by(manifestation_ids) do
    Map.new(
      Repo.all(
        from b in Embodiment,
          join: x in Expression,
          on: x.id == b.expression_id,
          where: b.manifestation_id in ^manifestation_ids,
          distinct: b.manifestation_id,
          order_by: [b.manifestation_id, b.augmentation, x.work_id],
          select: {b.manifestation_id, x.work_id}
      )
    )
  end

  defp any_manifestation(work_id) do
    Repo.one(
      from b in Embodiment,
        join: x in Expression,
        on: x.id == b.expression_id,
        where: x.work_id == ^work_id,
        order_by: b.manifestation_id,
        limit: 1,
        select: b.manifestation_id
    )
  end

  defp outermost_of(manifestation_ids) do
    carriers = wholes_of(manifestation_ids)

    if carriers == %{}, do: carriers, else: climbed(carriers)
  end

  defp climbed(carriers) do
    above = carriers |> Map.values() |> Enum.uniq() |> wholes_of()

    if above == %{},
      do: carriers,
      else: climbed(Map.new(carriers, fn {id, whole} -> {id, Map.get(above, whole, whole)} end))
  end

  defp wholes_of(manifestation_ids) do
    Map.new(
      Repo.all(
        from p in ManifestationPart,
          where: p.part_id in ^manifestation_ids,
          distinct: p.part_id,
          order_by: [p.part_id, p.whole_id],
          select: {p.part_id, p.whole_id}
      )
    )
  end
end
