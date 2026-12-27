defmodule Pluteus.Serials do
  @moduledoc "What a serial work gathers, as the surface listing it reads."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Extent
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Events
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry, as: Formats
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo
  alias Pluteus.Representation.ComposedName

  @typedoc "One member of a serial, as a surface lists it."
  @type member :: %{
          work_id: Ecto.UUID.t() | nil,
          manifestation_id: Ecto.UUID.t(),
          category: String.t() | nil,
          position: pos_integer() | nil,
          season: pos_integer() | nil,
          number: non_neg_integer() | nil,
          name: String.t(),
          named?: boolean(),
          held?: boolean(),
          issued: String.t() | nil,
          extent_ms: non_neg_integer() | nil,
          resumed_ms: non_neg_integer() | nil,
          watched?: boolean()
        }

  @doc "The members of a serial work, in the order its manifestation arranges them."
  @spec members(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) :: [member()]
  def members(work_id, principal_id, %Profile{} = profile) do
    with true <- serial?(work_id),
         manifestation when is_binary(manifestation) <- gathering(work_id) do
      stride = Formats.season_stride(Catalog.category_of(work_id, Place.category_scheme()))

      gathered(manifestation, stride, principal_id, profile)
    else
      _not_a_serial_or_nothing_embodies_it -> []
    end
  end

  @doc "Whether a work is a serial."
  @spec serial?(Ecto.UUID.t()) :: boolean()
  def serial?(work_id) do
    Catalog.category_of(work_id, Place.category_scheme()) in Formats.serial_categories()
  end

  @doc "The manifestation a serial work arranges its members on, or nil."
  @spec gathering(Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def gathering(work_id) do
    with [expression | _rest] <- Catalog.expressions_of(work_id),
         [manifestation | _more] <- Catalog.manifestations_of(expression.id) do
      manifestation.id
    else
      _nothing_embodies_it -> nil
    end
  end

  defp gathered(manifestation_id, stride, principal_id, profile),
    do: manifestation_id |> Catalog.parts_of() |> described(stride, principal_id, profile)

  @doc "The extras of a film or a series, by name, as a surface lists its members."
  @spec extras(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) :: [member()]
  def extras(work_id, principal_id, %Profile{} = profile) do
    from(l in Association,
      join: e in Embodiment,
      on: e.manifestation_id == l.object_id,
      join: x in Expression,
      on: x.id == e.expression_id,
      where: x.work_id == ^work_id and l.refinement == ^Place.extra_link(),
      where: l.subject_id not in subquery(from r in RecycledRes, select: r.res_id),
      where: l.subject_id not in subquery(from t in Tombstone, select: t.res_id),
      distinct: true,
      select: %{part_id: l.subject_id, position: nil}
    )
    |> Repo.all()
    |> described(nil, principal_id, profile)
    |> Enum.sort_by(&{String.downcase(&1.name), &1.manifestation_id})
  end

  @doc "The film or series an extra belongs to, or nil."
  @spec extra_of(Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def extra_of(work_id) do
    Repo.one(
      from l in Association,
        join: e in Embodiment,
        on: e.manifestation_id == l.subject_id,
        join: x in Expression,
        on: x.id == e.expression_id,
        join: held in Embodiment,
        on: held.manifestation_id == l.object_id and not held.augmentation,
        join: main in Expression,
        on: main.id == held.expression_id,
        where: x.work_id == ^work_id and l.refinement == ^Place.extra_link(),
        where: main.work_id not in subquery(from r in RecycledRes, select: r.res_id),
        where: main.work_id not in subquery(from t in Tombstone, select: t.res_id),
        order_by: main.work_id,
        limit: 1,
        select: main.work_id
    )
  end

  defp described(parts, stride, principal_id, profile) do
    ids = Enum.map(parts, & &1.part_id)

    works = Catalog.works_of_many(ids)
    names = named(ids, works, profile)
    categories = categories(works)
    held = held(ids)
    issued = issued(ids)
    extents = extents(ids)
    resumed = resumed(principal_id)
    watched = Events.plays(principal_id, ids, "played")

    for part <- parts do
      id = part.part_id
      {season, number} = seasoned(part.position, stride)

      %{
        work_id: works[id],
        manifestation_id: id,
        category: categories[works[id]],
        position: part.position,
        season: season,
        number: number,
        name: Map.fetch!(names, id).said,
        named?: Map.fetch!(names, id).named?,
        held?: MapSet.member?(held, id),
        issued: issued[id],
        extent_ms: extents[id],
        resumed_ms: resumed[id],
        watched?: Map.get(watched, id, 0) > 0
      }
    end
  end

  @doc "The season a member is in and its number within it, from the one integer placement arranges it by."
  @spec seasoned(non_neg_integer() | nil, pos_integer() | nil) ::
          {pos_integer() | nil, non_neg_integer() | nil}
  def seasoned(nil, _stride), do: {nil, nil}
  def seasoned(position, nil), do: {nil, position}
  def seasoned(position, stride) when position < stride, do: {nil, position}
  def seasoned(position, stride), do: {div(position, stride), rem(position, stride)}

  defp categories(works) do
    ids = works |> Map.values() |> Enum.uniq()
    scheme = Place.category_scheme()

    for {work_id, categories} <- Catalog.categories_of_many(ids),
        effective = effective(categories, scheme),
        into: %{} do
      {work_id, effective}
    end
  end

  defp effective(categories, scheme) do
    categories
    |> Enum.filter(&(&1.scheme == scheme))
    |> Enum.min_by(&rank/1, fn -> nil end)
    |> value()
  end

  defp rank(category),
    do: Enum.find_index(Nomen.provenance_rank(), &(&1 == category.provenance))

  defp value(nil), do: nil
  defp value(category), do: category.value

  defp named([], _works, _profile), do: %{}

  defp named(ids, works, profile) do
    subjects = Map.new(ids, fn id -> {id, works[id] || id} end)
    resolved = subjects |> Map.values() |> Resolution.resolve_many(profile)
    unnamed = for {_id, subject} <- subjects, not Map.has_key?(resolved, subject), do: subject
    composed = ComposedName.for_many(Repo.all(from r in Res, where: r.id in ^unnamed), profile)

    Map.new(subjects, fn {id, subject} ->
      case resolved[subject] do
        nil -> {id, %{said: Map.fetch!(composed, subject), named?: false}}
        nomen -> {id, %{said: nomen.nomen_string, named?: true}}
      end
    end)
  end

  defp held([]), do: MapSet.new()

  defp held(ids) do
    MapSet.new(
      Repo.all(
        from d in DigitalItem,
          where: d.manifestation_id in ^ids,
          where: d.id not in subquery(from r in RecycledRes, select: r.res_id),
          where: d.id not in subquery(from t in Tombstone, select: t.res_id),
          select: d.manifestation_id
      )
    )
  end

  defp issued([]), do: %{}

  defp issued(ids) do
    refinement = Refinements.name!("time-of-publication-or-manufacture")

    Map.new(
      Repo.all(
        from a in Association,
          join: n in Nomen,
          on: n.res_id == a.object_id and is_nil(n.assigner_id),
          where: a.subject_id in ^ids and a.refinement == ^refinement,
          order_by: [asc: a.subject_id, asc: n.id],
          select: {a.subject_id, n.nomen_string}
      )
    )
  end

  defp extents([]), do: %{}

  defp extents(ids) do
    Map.new(
      Repo.all(
        from x in Extent,
          where: x.res_id in ^ids and x.unit == :millisecond,
          select: {x.res_id, x.magnitude}
      )
    )
  end

  defp resumed(principal_id) do
    Map.new(Events.resumable(principal_id), fn position ->
      {position.res_id, position.position}
    end)
  end
end
