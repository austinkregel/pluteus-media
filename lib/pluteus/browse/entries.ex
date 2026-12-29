defmodule Pluteus.Browse.Entries do
  @moduledoc "What a browse surface lists: one entry per holding."

  import Ecto.Query

  alias Pluteus.Browse.Continue
  alias Pluteus.Browse.Query
  alias Pluteus.Browse.Search
  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Category
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Work
  alias Pluteus.Events.Event
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo
  alias Pluteus.Sets

  @doc "Every work a browse surface may list, before any narrowing."
  @spec base() :: Ecto.Query.t()
  def base, do: from(w in with_extras(), where: not exists(extra_of_something_held()))

  defp extra_of_something_held do
    from l in Association,
      join: e in Embodiment,
      on: e.manifestation_id == l.subject_id,
      join: x in Expression,
      on: x.id == e.expression_id,
      where: l.refinement == ^Place.extra_link(),
      where: x.work_id == parent_as(:work).id,
      where: l.object_id not in subquery(from b in RecycledRes, select: b.res_id),
      where: l.object_id not in subquery(from t in Tombstone, select: t.res_id),
      select: 1
  end

  defp with_extras do
    from w in Work,
      as: :work,
      where: w.id not in subquery(from b in RecycledRes, select: b.res_id),
      where: w.id not in subquery(from t in Tombstone, select: t.res_id),
      where: not exists(aggregated()),
      where: exists(embodies_a_whole()),
      where: not exists(companion())
  end

  defp companion do
    from c in Category,
      where: c.res_id == parent_as(:work).id,
      where: c.scheme == ^Place.category_scheme(),
      where: c.value in ^Registry.companion_kinds(),
      select: 1
  end

  defmacrop hashed(membership), do: quote(do: fragment("(?) IS TRUE", unquote(membership)))

  @doc "The works a query holds, narrowed by every facet it carries."
  @spec narrow(Ecto.Query.t(), Query.t()) :: Ecto.Query.t()
  def narrow(query, %Query{} = browse), do: narrow(query, browse, &with_a_value/3)

  defp narrow(query, browse, with_a_value) do
    browse
    |> Query.narrowings()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.reduce(query, &on(&1, &2, browse, with_a_value))
  end

  defp with_a_value(query, axis, values) do
    from [work: w] in query, where: hashed(w.id in subquery(carrying(axis, values)))
  end

  @doc "What a mode selects of the catalogue, before any facet narrows it."
  @spec selected(Query.t()) :: Ecto.Query.t()
  def selected(%Query{} = browse), do: browse.mode |> selects(browse) |> searched(browse)

  defp searched(query, %Query{term: nil}), do: query

  defp searched(_query, %Query{profile: nil}) do
    raise ArgumentError, "a search matches the names a profile may see, and this query has none"
  end

  defp searched(query, %Query{term: term, profile: profile}) do
    from [work: w] in query, where: w.id in subquery(Search.works(term, profile))
  end

  @doc "Every identifier a query holds, in no particular order."
  @spec held(Query.t()) :: [Ecto.UUID.t()]
  def held(%Query{} = browse) do
    browse |> selected() |> narrow(browse) |> select([work: w], w.id) |> Repo.all()
  end

  defp selects("everything", _browse), do: base()
  defp selects("recently_added", _browse), do: base()
  defp selects("time", _browse), do: base()
  defp selects("people", _browse), do: base()
  defp selects("places", _browse), do: base()
  defp selects("sets", _browse), do: from(w in base(), where: exists(aggregates()))

  defp selects("continue", %Query{} = browse) do
    from w in with_extras(), where: w.id in ^continued(browse)
  end

  defp continued(%Query{principal_id: nil}) do
    raise ArgumentError, "Continue is one principal's own, and this query names none"
  end

  defp continued(%Query{continued: nil, principal_id: principal_id, profile: profile}) do
    principal_id |> Continue.entries(profile || %Profile{}) |> Enum.map(& &1.holding)
  end

  defp continued(%Query{continued: holdings}), do: holdings

  @doc "How many works a query holds."
  @spec count(Query.t()) :: non_neg_integer()
  def count(%Query{} = browse) do
    Repo.aggregate(from(w in narrow(selected(browse), browse), select: w.id), :count)
  end

  @doc "The identifiers a query holds, in the order its mode puts them in, bounded."
  @spec ids(Query.t(), pos_integer()) :: [Ecto.UUID.t()]
  def ids(%Query{mode: "continue"} = browse, limit) do
    holdings = continued(browse)
    left_off = holdings |> Enum.with_index() |> Map.new()

    %{browse | continued: holdings}
    |> selected()
    |> narrow(browse)
    |> select([work: w], w.id)
    |> Repo.all()
    |> Enum.sort_by(&Map.fetch!(left_off, &1))
    |> Enum.take(limit)
  end

  def ids(%Query{} = browse, limit) do
    browse
    |> selected()
    |> narrow(browse)
    |> ordered(browse.mode)
    |> limit(^limit)
    |> select([work: w], w.id)
    |> Repo.all()
  end

  defp ordered(query, "recently_added") do
    from w in query,
      left_join: arrived in subquery(arrivals()),
      on: arrived.work_id == w.id,
      order_by: [desc_nulls_last: arrived.at, desc: w.id]
  end

  defp ordered(query, _mode), do: order_by(query, [work: w], w.id)

  @doc "When each work some file of has arrived did, as the latest arrival among them."
  @spec arrivals() :: Ecto.Query.t()
  def arrivals do
    own =
      from r in "reached",
        join: e in Embodiment,
        on: e.manifestation_id == r.manifestation_id,
        join: x in Expression,
        on: x.id == e.expression_id,
        select: %{work_id: x.work_id, at: r.at}

    presented =
      from r in "reached",
        join: e in Embodiment,
        on: e.manifestation_id == r.manifestation_id,
        join: g in Aggregation,
        on: g.aggregated_expression_id == e.expression_id,
        join: x in Expression,
        on: x.id == g.aggregating_expression_id,
        select: %{work_id: x.work_id, at: r.at}

    from(a in subquery(union_all(own, ^presented)),
      group_by: a.work_id,
      select: %{work_id: a.work_id, at: type(max(a.at), :utc_datetime_usec)}
    )
    |> recursive_ctes(true)
    |> with_cte("reached", as: ^reached())
  end

  defp reached do
    received =
      from a in Acquisition,
        join: d in DigitalItem,
        on: d.id == a.digital_item_id,
        where: not is_nil(a.inbox_released_at),
        select: %{manifestation_id: d.manifestation_id, at: a.inbox_released_at}

    wholes =
      from p in ManifestationPart,
        join: r in "reached",
        on: r.manifestation_id == p.part_id,
        select: %{manifestation_id: p.whole_id, at: r.at}

    union(received, ^wholes)
  end

  @doc "The day each work arrived, as the arrived facet carries it."
  @spec arrival_days() :: Ecto.Query.t()
  def arrival_days do
    from a in subquery(arrivals()),
      select: %{res_id: a.work_id, value: fragment("to_char(?, 'YYYY-MM-DD')", a.at)}
  end

  defp aggregates do
    from x in Expression,
      join: a in Aggregation,
      on: a.aggregating_expression_id == x.id,
      where: parent_as(:work).id == x.work_id,
      select: 1
  end

  @doc "The effective category of each work, one row per work."
  @spec effective_categories() :: Ecto.Query.t()
  def effective_categories do
    ranks = Enum.map(Nomen.provenance_rank(), &Atom.to_string/1)

    from c in Category,
      where: c.scheme == ^Place.category_scheme(),
      distinct: c.res_id,
      order_by: [
        asc: c.res_id,
        asc: fragment("array_position(?::text[], ?::text)", ^ranks, c.provenance)
      ],
      select: %{res_id: c.res_id, value: c.value}
  end

  @doc "The effective category of each of many works, keyed by work."
  @spec categories_of([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => String.t()}
  def categories_of([]), do: %{}

  def categories_of(work_ids) do
    Repo.all(
      from c in subquery(effective_categories()),
        where: c.res_id in ^work_ids,
        select: {c.res_id, c.value}
    )
    |> Map.new()
  end

  @doc "The same selection with each work's effective category beside it, bound as :category."
  @spec with_category(Ecto.Query.t()) :: Ecto.Query.t()
  def with_category(query) do
    from [work: w] in query,
      join: c in subquery(effective_categories()),
      as: :category,
      on: c.res_id == w.id
  end

  @doc "The same selection holding only the works no category row names a kind for."
  @spec without_category(Ecto.Query.t()) :: Ecto.Query.t()
  def without_category(query) do
    from [work: w] in query, where: not exists(records_a_kind())
  end

  defp records_a_kind do
    from c in Category,
      where: c.res_id == parent_as(:work).id,
      where: c.scheme == ^Place.category_scheme(),
      select: 1
  end

  @doc "The decade each work's date falls in."
  @spec decades() :: Ecto.Query.t()
  def decades, do: decades_of(subquery(dates()))

  defp decades_of(dates) do
    from d in dates,
      distinct: true,
      select: %{res_id: d.res_id, value: fragment("substr(?, 1, 3) || '0s'", d.value)}
  end

  @doc "The year each work's date falls in, where a date states one."
  @spec years() :: Ecto.Query.t()
  def years, do: years_of(subquery(dates()))

  defp years_of(dates) do
    from d in dates,
      where: fragment("? ~ '^[0-9]{4}'", d.value),
      distinct: true,
      select: %{res_id: d.res_id, value: fragment("substr(?, 1, 4)", d.value)}
  end

  @doc "Every date each work's containers stated, as they stated it."
  @spec dates() :: Ecto.Query.t()
  def dates, do: dates_of(Expression)

  defp dates_of(expressions) do
    refinement = Refinements.name!("time-of-publication-or-manufacture")

    from m in subquery(answers_for(expressions)),
      join: a in subquery(Association.in_force()),
      on: a.subject_id == m.manifestation_id and a.refinement == ^refinement,
      join: n in Nomen,
      on: n.res_id == a.object_id and is_nil(n.assigner_id),
      distinct: true,
      select: %{res_id: m.work_id, value: n.nomen_string}
  end

  defp answers_for(expressions) do
    own =
      from x in expressions,
        join: e in Embodiment,
        on: e.expression_id == x.id,
        select: %{work_id: x.work_id, manifestation_id: e.manifestation_id}

    presented =
      from x in expressions,
        join: g in Aggregation,
        on: g.aggregating_expression_id == x.id,
        join: e in Embodiment,
        on: e.expression_id == g.aggregated_expression_id,
        select: %{work_id: x.work_id, manifestation_id: e.manifestation_id}

    union(own, ^presented)
  end

  @doc "The agents each work credits."
  @spec creditors() :: Ecto.Query.t()
  def creditors do
    from c in Credit.in_force(),
      where: not is_nil(c.work_id),
      distinct: true,
      select: %{res_id: c.work_id, value: type(c.agent_id, :string)}
  end

  @doc "The works some credit names."
  @spec credited_works() :: Ecto.Query.t()
  def credited_works, do: from(c in subquery(creditors()), select: c.res_id)

  defp dated_works, do: from(d in subquery(dates()), select: d.res_id)

  @doc "Every place each work was made in, and every place containing one of those."
  @spec places() :: Ecto.Query.t()
  def places do
    capture = Refinements.name!("place-of-capture")
    within = Refinements.name!("place-within-place")

    captured =
      from a in subquery(Association.in_force()),
        where: a.refinement == ^capture,
        select: %{work_id: a.subject_id, place_id: a.object_id}

    outward =
      from a in subquery(Association.in_force()),
        join: p in "placed",
        on: p.place_id == a.subject_id,
        where: a.refinement == ^within,
        select: %{work_id: p.work_id, place_id: a.object_id}

    from(p in "placed",
      select: %{
        res_id: type(p.work_id, Ecto.UUID),
        value: type(p.place_id, :string)
      }
    )
    |> recursive_ctes(true)
    |> with_cte("placed", as: ^union(captured, ^outward))
  end

  @doc "The works some place of capture is recorded for."
  @spec placed_works() :: Ecto.Query.t()
  def placed_works do
    capture = Refinements.name!("place-of-capture")

    from a in subquery(Association.in_force()),
      where: a.refinement == ^capture,
      select: a.subject_id
  end

  @doc "The works a principal has looked at."
  @spec looked_at(Ecto.UUID.t()) :: Ecto.Query.t()
  def looked_at(principal_id) do
    events = from e in Event, where: e.principal_id == ^principal_id

    directly = from e in events, join: w in Work, on: w.id == e.res_id, select: %{id: w.id}

    through_expressions =
      from e in events, join: x in Expression, on: x.id == e.res_id, select: %{id: x.work_id}

    through_manifestations =
      from e in events,
        join: m in Embodiment,
        on: m.manifestation_id == e.res_id,
        join: x in Expression,
        on: x.id == m.expression_id,
        select: %{id: x.work_id}

    through_carriers =
      from e in events,
        join: d in DigitalItem,
        on: d.id == e.res_id,
        join: m in Embodiment,
        on: m.manifestation_id == d.manifestation_id,
        join: x in Expression,
        on: x.id == m.expression_id,
        select: %{id: x.work_id}

    directly
    |> union(^through_expressions)
    |> union(^through_manifestations)
    |> union(^through_carriers)
    |> subquery()
    |> select([reached], reached.id)
  end

  @doc "The value an axis carries for a work that records nothing on it."
  @spec none() :: String.t()
  def none, do: "none"

  @doc "The axes on which a work can record nothing."
  @spec absent_on() :: [String.t()]
  def absent_on, do: ~w(category decade place)

  @doc "The axes this release can narrow on. The rest are named and inert."
  @spec narrowable_axes() :: [String.t()]
  defdelegate narrowable_axes(), to: Query

  @live "live"
  @dated "dated"

  @doc "Each axis's values with how many of its own selection carry them."
  @spec distributions([String.t()], Query.t()) :: %{String.t() => %{String.t() => integer()}}
  def distributions([], _browse), do: %{}

  def distributions(axes, %Query{} = browse) do
    live = from w in selected(browse), select: %{id: w.id}
    [first | rest] = Enum.map(axes, &distribution_of(&1, browse))

    narrowed_on =
      for {axis, _value} <- Query.narrowings(browse), axis in narrowable_axes(), do: axis

    counted =
      rest
      |> Enum.reduce(first, fn branch, union -> union_all(union, ^branch) end)
      |> with_cte(@live, as: ^live, materialized: true)
      |> with_cte(@dated, as: ^dates_of(expressions_of_the_live()), materialized: true)

    (axes ++ narrowed_on)
    |> Enum.uniq()
    |> Enum.reduce(counted, fn axis, query ->
      with_cte(query, ^carried(axis), as: ^live_values_of(axis), materialized: true)
    end)
    |> Repo.all()
    |> Enum.group_by(& &1.axis, &{&1.value, &1.count})
    |> Map.new(fn {axis, counted} -> {axis, Map.new(counted)} end)
  end

  defp carried(axis), do: "carried_#{axis}"

  defp distribution_of(axis, browse) do
    from c in narrowed(axis, browse),
      group_by: c.value,
      select: %{axis: type(^axis, :string), value: c.value, count: count(c.res_id)}
  end

  defp narrowed(axis, browse) do
    case {Query.narrowings(browse), Query.on(browse, axis)} do
      {[], []} ->
        from(c in carried(axis))

      {_narrowings, []} ->
        from c in carried(axis), where: hashed(c.res_id in subquery(among_the_live(browse)))

      {_narrowings, [_one | _more]} ->
        from c in carried(axis),
          where: hashed(c.res_id in subquery(among_the_live(Query.without(browse, axis)))),
          where: c.res_id not in subquery(among_the_live(browse))
    end
  end

  defp among_the_live(browse) do
    from [work: w] in narrow(from(l in @live, as: :work), browse, &live_with_a_value/3),
      select: w.id
  end

  defp live_with_a_value(query, axis, values) do
    carrying = from c in carried(axis), where: c.value in ^values, select: c.res_id

    from [work: w] in query, where: hashed(w.id in subquery(carrying))
  end

  defp expressions_of_the_live,
    do: from(x in Expression, where: x.work_id in subquery(from l in @live, select: l.id))

  defp live_values_of("category"), do: of_the_live_or_none(effective_categories())
  defp live_values_of("decade"), do: of_the_live_or_none(decades_of(@dated))
  defp live_values_of("year"), do: years_of(@dated)
  defp live_values_of("arrived"), do: of_the_live(arrival_days())
  defp live_values_of("person"), do: of_the_live(creditors())
  defp live_values_of("place"), do: of_the_live_or_none(places())

  defp of_the_live(values) do
    from v in subquery(values),
      join: l in @live,
      on: l.id == v.res_id,
      select: %{res_id: l.id, value: v.value}
  end

  defp of_the_live_or_none(values) do
    from l in @live,
      left_join: v in subquery(values),
      on: v.res_id == l.id,
      select: %{res_id: l.id, value: coalesce(v.value, ^none())}
  end

  defp values_of("category"), do: or_none(effective_categories(), "category")
  defp values_of("decade"), do: or_none(decades(), "decade")
  defp values_of("year"), do: years()
  defp values_of("arrived"), do: arrival_days()
  defp values_of("person"), do: creditors()
  defp values_of("place"), do: or_none(places(), "place")

  defp or_none(values, axis) do
    from(v in subquery(values), select: %{res_id: v.res_id, value: v.value})
    |> union(^recording_none(axis))
  end

  defp recording_none(axis) do
    from w in Work,
      where: w.id not in subquery(recorded_on(axis)),
      select: %{res_id: w.id, value: type(^none(), :string)}
  end

  defp recorded_on("category"), do: from(c in subquery(effective_categories()), select: c.res_id)
  defp recorded_on("decade"), do: dated_works()
  defp recorded_on("place"), do: placed_works()

  defp carrying(axis, values),
    do: from(v in subquery(values_of(axis)), where: v.value in ^values, select: v.res_id)

  defp on({axis, values}, query, _browse, with_a_value)
       when axis in ["category", "decade", "year", "arrived", "person", "place"],
       do: with_a_value.(query, axis, values)

  defp on({"looked", ["no"]}, _query, %Query{principal_id: nil}, _with_a_value) do
    raise ArgumentError, "what a person has looked at is theirs, and this query names nobody"
  end

  defp on({"looked", ["no"]}, query, %Query{principal_id: principal_id}, _with_a_value) do
    from [work: w] in query, where: w.id not in subquery(looked_at(principal_id))
  end

  defp on({axis, _values}, _query, _browse, _with_a_value) do
    raise ArgumentError,
          "#{inspect(axis)} is not a facet axis this release narrows on. " <>
            "The axes it narrows on are: #{Enum.join(narrowable_axes(), ", ")}."
  end

  defp aggregated do
    from x in Expression,
      join: a in Aggregation,
      on: a.aggregated_expression_id == x.id,
      join: gathering in Expression,
      on: gathering.id == a.aggregating_expression_id,
      where: gathering.work_id in subquery(Sets.categorized()),
      where: parent_as(:work).id == x.work_id,
      select: 1
  end

  defp embodies_a_whole do
    from x in Expression,
      join: e in Embodiment,
      on: e.expression_id == x.id,
      where: parent_as(:work).id == x.work_id,
      where: not e.augmentation,
      where: e.manifestation_id not in subquery(from p in ManifestationPart, select: p.part_id),
      select: 1
  end

  @doc "Whether a res is live: neither recycled nor tombstoned."
  @spec live?(Ecto.UUID.t()) :: boolean()
  def live?(res_id) do
    Repo.exists?(
      from r in Res,
        where: r.id == ^res_id,
        where: r.id not in subquery(from b in RecycledRes, select: b.res_id),
        where: r.id not in subquery(from t in Tombstone, select: t.res_id)
    )
  end
end
