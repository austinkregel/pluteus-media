defmodule Pluteus.Browse do
  @moduledoc "What a browse surface needs to render, assembled in one call."
  import Ecto.Query

  alias Pluteus.Browse.Alike
  alias Pluteus.Browse.Continue
  alias Pluteus.Browse.Counts
  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Browse.Search
  alias Pluteus.Browse.Unfinished
  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Cover
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Registry, as: IngestRegistry
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Repo
  alias Pluteus.Representation.Absence
  alias Pluteus.Sets

  @typedoc "A rendered surface's own facts."
  @type surface :: %{
          query: Query.t(),
          entries: [Ecto.UUID.t()],
          names: %{Ecto.UUID.t() => String.t()},
          categories: %{Ecto.UUID.t() => String.t()},
          borne: %{Ecto.UUID.t() => Ecto.UUID.t()},
          geometry: %{Ecto.UUID.t() => Geometry.t()},
          evidence: %{Ecto.UUID.t() => Absence.t()},
          formats: %{Ecto.UUID.t() => String.t()},
          dates: %{Ecto.UUID.t() => String.t()},
          members: %{Ecto.UUID.t() => non_neg_integer()},
          in_sets: %{
            Ecto.UUID.t() => [%{name: String.t(), position: pos_integer(), of: pos_integer()}]
          },
          credited: %{Ecto.UUID.t() => [String.t()]},
          covers: %{Ecto.UUID.t() => Ecto.UUID.t()},
          continue: %{Ecto.UUID.t() => Continue.described()} | nil,
          ordering: Search.basis() | nil,
          matched: %{Ecto.UUID.t() => [String.t()]},
          alike: %{Ecto.UUID.t() => String.t()},
          labels: %{String.t() => String.t()},
          agents: %{Ecto.UUID.t() => atom()},
          total: non_neg_integer(),
          catalogue: non_neg_integer(),
          bytes: non_neg_integer(),
          first_acquired: DateTime.t() | nil,
          uncredited: non_neg_integer(),
          facets: %{String.t() => Counts.facet()},
          unfinished: [Unfinished.door()] | nil
        }

  @window 60

  @doc "How many entries a surface shows at first, and how many more each step adds."
  @spec window() :: pos_integer()
  def window, do: @window

  @doc "Everything a browse surface renders from, with `entries` bounded by `limit`."
  @spec surface(Query.t(), Ecto.UUID.t(), Profile.t(), pos_integer()) :: surface()
  def surface(%Query{} = query, principal_id, %Profile{} = profile, limit \\ @window) do
    asked = %{query | principal_id: principal_id, profile: profile}
    continued = continued(asked)
    query = %{asked | continued: continued && Enum.map(continued, & &1.holding)}

    {entries, ordering} = listed(query, limit)
    figures = figures(query)
    facets = Counts.for_query(query, figures.total)
    borne = borne(entries)

    facts = facts(entries, profile)

    Map.merge(facts, %{
      labels: labelled(facets, query, profile),
      agents: kinded(facets),
      query: asked,
      entries: entries,
      continue: described(continued, entries, profile),
      ordering: ordering,
      matched: matched(entries, query),
      alike: Alike.among(entries, facts),
      borne: borne,
      geometry: Geometry.for_res(Map.values(borne)),
      evidence: Absence.for_res(entries),
      members: membered(entries),
      in_sets: in_sets(entries, profile),
      covers: Cover.for_works(entries),
      total: figures.total,
      catalogue: figures.catalogue,
      bytes: bytes(figures.bytes),
      first_acquired: figures.first_acquired,
      uncredited: figures.uncredited,
      facets: facets,
      unfinished: if(Query.gateway?(query), do: unfinished(facets, principal_id))
    })
  end

  defp unfinished(facets, principal_id) do
    Unfinished.for_principal(principal_id, %{
      undated: recording_none(facets["decade"]),
      unkinded: recording_none(facets["category"])
    })
  end

  defp recording_none({:available, values}) do
    none = Entries.none()
    Enum.find_value(values, 0, fn {value, count} -> value == none && count end)
  end

  defp facts(entries, profile) do
    %{
      names: named(entries, profile),
      categories: categorised(entries),
      formats: formatted(entries),
      dates: dated(entries),
      credited: credited(entries, profile)
    }
  end

  @typedoc "What arrived most recently, with what a tile draws of each."
  @type recent :: %{
          entries: [Ecto.UUID.t()],
          names: %{Ecto.UUID.t() => String.t()},
          categories: %{Ecto.UUID.t() => String.t()},
          alike: %{Ecto.UUID.t() => String.t()},
          covers: %{Ecto.UUID.t() => Ecto.UUID.t()}
        }

  @doc "The holdings that arrived most recently, the latest first, at most `limit` of them."
  @spec recent(Profile.t(), pos_integer()) :: recent()
  def recent(%Profile{} = profile, limit) do
    entries = Entries.ids(%Query{mode: "recently_added"}, limit)
    facts = facts(entries, profile)

    %{
      entries: entries,
      names: facts.names,
      categories: facts.categories,
      alike: Alike.among(entries, facts),
      covers: Cover.for_works(entries)
    }
  end

  @doc "Every holding a query holds, with what a page listing all of them draws of each."
  @spec holdings(Query.t(), Ecto.UUID.t(), Profile.t()) :: %{
          entries: [Ecto.UUID.t()],
          total: non_neg_integer(),
          borne: %{Ecto.UUID.t() => [Ecto.UUID.t()]},
          names: %{Ecto.UUID.t() => String.t()},
          categories: %{Ecto.UUID.t() => String.t()},
          dates: %{Ecto.UUID.t() => String.t()},
          covers: %{Ecto.UUID.t() => Ecto.UUID.t()}
        }
  def holdings(%Query{} = query, principal_id, %Profile{} = profile) do
    query = %{query | principal_id: principal_id, profile: profile}
    total = Entries.count(query)
    entries = Entries.ids(query, total)

    %{
      entries: entries,
      total: total,
      borne: borne(entries),
      names: named(entries, profile),
      categories: categorised(entries),
      dates: dated(entries),
      covers: Cover.for_works(entries)
    }
  end

  defp continued(%Query{mode: "continue"} = query),
    do: Continue.entries(query.principal_id, query.profile)

  defp continued(%Query{}), do: nil

  defp described(nil, _entries, _profile), do: nil

  defp described(continued, entries, profile) do
    shown = MapSet.new(entries)

    continued |> Enum.filter(&MapSet.member?(shown, &1.holding)) |> Continue.describe(profile)
  end

  defp in_sets(entries, profile) do
    shown = MapSet.new(entries)

    for set <- Sets.all(profile),
        {work, position} <- Enum.with_index(set.members, 1),
        MapSet.member?(shown, work),
        reduce: %{} do
      found ->
        placed = %{name: set.name, position: position, of: length(set.members)}
        Map.update(found, work, [placed], &(&1 ++ [placed]))
    end
  end

  defp listed(%Query{term: nil} = query, limit), do: {Entries.ids(query, limit), nil}

  defp listed(%Query{} = query, limit) do
    {ordered, basis} = query |> Entries.held() |> Search.ordered(query.profile)

    {Enum.take(ordered, limit), basis}
  end

  defp matched(_entries, %Query{term: nil}), do: %{}
  defp matched(entries, %Query{} = query), do: Search.matched(entries, query.term, query.profile)

  defp figures(%Query{} = query) do
    credited = Entries.credited_works()
    disk = from a in Asset, select: sum(a.size)
    earliest = from a in Acquisition, select: min(a.inbox_released_at)

    figures =
      Repo.one(
        from [work: w] in Entries.narrow(Entries.selected(query), query),
          select: %{
            total: count(w.id),
            uncredited: filter(count(w.id), w.id not in subquery(credited)),
            bytes: subquery(disk),
            first_acquired: subquery(earliest)
          }
      )

    Map.put(figures, :catalogue, catalogue(query, figures.total))
  end

  defp catalogue(query, total) do
    if Query.narrowed?(query),
      do: Repo.aggregate(Entries.selected(Query.unnarrowed(query)), :count),
      else: total
  end

  defp bytes(nil), do: 0
  defp bytes(%Decimal{} = total), do: Decimal.to_integer(total)
  defp bytes(total) when is_integer(total), do: total

  defp named([], _profile), do: %{}

  defp named(entries, profile) do
    for {id, nomen} <- Resolution.resolve_many(entries, profile),
        into: %{},
        do: {id, nomen.nomen_string}
  end

  @identified ~w(person place)

  defp labelled(facets, query, profile) do
    ids =
      @identified
      |> Enum.flat_map(fn axis -> offered_on(facets[axis]) ++ Map.get(query.facets, axis, []) end)
      |> Enum.uniq()
      |> List.delete(Entries.none())

    resolved = Resolution.resolve_many(ids, profile)

    case ids -- Map.keys(resolved) do
      [] ->
        Map.new(resolved, fn {id, nomen} -> {id, nomen.nomen_string} end)

      unnamed ->
        raise Resolution.NoNomenError,
          message: "#{Enum.join(unnamed, ", ")} carry no nomen visible to this profile"
    end
  end

  defp offered_on({:available, values}), do: Enum.map(values, &elem(&1, 0))
  defp offered_on(_nothing_identified), do: []

  defp kinded(facets) do
    case facets["person"] do
      {:available, [_one | _more] = values} ->
        ids = values |> Enum.map(&elem(&1, 0)) |> List.delete(Entries.none())

        Map.new(Repo.all(from r in Res, where: r.id in ^ids, select: {r.id, r.kind}))

      _nothing_identified ->
        %{}
    end
  end

  defp credited([], _profile), do: %{}

  defp credited(entries, profile) do
    credits =
      Repo.all(
        from c in Credit.in_force(),
          where: c.work_id in ^entries,
          where: not is_nil(c.agent_id),
          order_by: [c.role, c.position],
          select: {c.work_id, c.agent_id}
      )

    named =
      credits
      |> Enum.map(&elem(&1, 1))
      |> Enum.uniq()
      |> Resolution.resolve_many(profile)

    credits
    |> Enum.group_by(&elem(&1, 0), &named[elem(&1, 1)])
    |> Map.new(fn {work_id, nomens} ->
      {work_id, nomens |> Enum.reject(&is_nil/1) |> Enum.map(& &1.nomen_string) |> Enum.uniq()}
    end)
  end

  defp categorised(entries), do: Entries.categories_of(entries)

  defp borne([]), do: %{}

  defp borne(entries) do
    Repo.all(
      from x in Expression,
        join: e in Embodiment,
        on: e.expression_id == x.id,
        where: x.work_id in ^entries,
        distinct: x.work_id,
        order_by: [x.work_id, e.manifestation_id],
        select: {x.work_id, e.manifestation_id}
    )
    |> Map.new()
  end

  defp formatted([]), do: %{}

  defp formatted(entries) do
    Repo.all(
      from w in Expression,
        join: e in Embodiment,
        on: e.expression_id == w.id,
        join: i in DigitalItem,
        on: i.manifestation_id == e.manifestation_id,
        join: a in Asset,
        on: a.digital_item_id == i.id,
        where: w.work_id in ^entries,
        group_by: w.work_id,
        having: count(a.format, :distinct) == 1,
        select: {w.work_id, min(a.format)}
    )
    |> Map.new(fn {id, format} -> {id, IngestRegistry.format_name(format)} end)
  end

  defp dated([]), do: %{}

  defp dated(entries) do
    Repo.all(
      from d in subquery(Entries.dates()),
        where: d.res_id in ^entries,
        group_by: d.res_id,
        select: {d.res_id, min(d.value)}
    )
    |> Map.new()
  end

  defp membered([]), do: %{}

  defp membered(entries) do
    Repo.all(
      from x in Expression,
        join: a in Aggregation,
        on: a.aggregating_expression_id == x.id,
        where: x.work_id in ^entries,
        group_by: x.work_id,
        select: {x.work_id, count(a.aggregated_expression_id)}
    )
    |> Map.new()
  end
end
