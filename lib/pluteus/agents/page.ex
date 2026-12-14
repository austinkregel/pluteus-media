defmodule Pluteus.Agents.Page do
  @moduledoc """
  What an agent's page shows ([spec-10] §8.4): what kind of agent it is and by which
  names, what it is credited on, the facts a person asks of a body of work, and what has
  been written about it.

  What it is credited on is the browse selection narrowed to the agent, so the holdings
  are the ones a browse surface would list rather than every res a credit names: a
  release's tracks each credit the artist, and a page listing them would say one album
  twelve times. They are grouped by what each holding is, under the word the registry
  counts that kind of thing by (§8.5), and each carries what the household knows of its
  bytes, how long it runs, and whether it is what the transport is playing.

  The figures are gathered for the page rather than per holding: the manifestations under
  every holding in one walk, and their acquired assets in one query, because a page whose
  cost grows with each track of each release is a page that stops loading.
  """

  import Ecto.Query, only: [from: 2, recursive_ctes: 2, subquery: 1, union_all: 2, with_cte: 3]

  alias Pluteus.Annotations
  alias Pluteus.Assets
  alias Pluteus.Browse
  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Extent
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest.MusicBrainzArtist
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Playback
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.Representation.ComposedName
  alias Pluteus.Surfaces.Registry, as: Surfaces

  # spec-01 §3.1's three agent kinds, which are the three a credit may name.
  @agents [:artist, :person, :collective_agent]

  # The body an authored account of an agent is written as: what band 7 invites when
  # nothing has been written.
  @history "history"

  @typedoc "One holding the agent is credited on, as the page draws it."
  @type holding :: %{
          id: Ecto.UUID.t(),
          name: String.t(),
          category: String.t() | nil,
          date: String.t() | nil,
          year: integer() | nil,
          cover: Ecto.UUID.t() | nil,
          standing: map() | nil,
          length_ms: non_neg_integer() | nil,
          playing?: boolean(),
          plays?: boolean()
        }

  @doc """
  The body type an authored history of an agent is written as.
  """
  @spec history() :: String.t()
  def history, do: @history

  @doc """
  Everything the page draws for one agent, under the requesting principal's profile.
  """
  @spec of(Res.t(), Ecto.UUID.t(), Profile.t()) :: map()
  def of(%Res{kind: kind, id: id}, principal_id, %Profile{} = profile) when kind in @agents do
    surface = credited_on(id, principal_id, profile)
    tree = tree(surface.borne)
    assets = acquired_assets(tree)
    playing = playing(principal_id, profile)

    holdings =
      surface.entries
      |> Enum.map(&holding(&1, surface, tree, assets, playing))
      |> oldest_first()

    %{
      kind: kind,
      names: names(id, profile),
      narrowed_by: narrowed_by(id),
      total: surface.total,
      groups: grouped(holdings),
      facts: facts(holdings),
      connections: connections(id, holdings),
      notes: notes(id, profile)
    }
  end

  @doc """
  Every holding of the agent's that the transport plays, in the order Play plays them: each
  kind in the order the page draws the kinds, and within one, oldest first. A film is not
  among them, since the transport has no picture to show it on.
  """
  @spec playable(map()) :: [Ecto.UUID.t()]
  def playable(%{groups: groups}) do
    for %{holdings: holdings} <- groups, %{plays?: true, id: id} <- holdings, do: id
  end

  @doc """
  The holdings in the opposite order: newest first, with the undated still last, since an
  undated holding is not older or newer than anything.
  """
  @spec newest_first([holding()]) :: [holding()]
  def newest_first(holdings) do
    {dated, undated} = Enum.split_with(holdings, & &1.year)
    Enum.sort_by(dated, &{&1.year, &1.date}, :desc) ++ undated
  end

  @doc """
  The holdings in the order the page draws them by default.
  """
  @spec oldest_first([holding()]) :: [holding()]
  def oldest_first(holdings) do
    {dated, undated} = Enum.split_with(holdings, & &1.year)
    Enum.sort_by(dated, &{&1.year, &1.date}) ++ Enum.sort_by(undated, & &1.name)
  end

  # Every holding, rather than a page of them: the facts are about the whole of the work,
  # and a span or a count taken over the first sixty would be a false statement about it.
  defp credited_on(agent_id, principal_id, profile) do
    {:ok, query} = Query.parse("everything", %{"person" => agent_id})
    Browse.holdings(query, principal_id, profile)
  end

  defp holding(id, surface, tree, assets, playing) do
    category = surface.categories[id]
    under = Map.get(tree, id, [])

    %{
      id: id,
      name: Map.fetch!(surface.names, id),
      category: category,
      date: surface.dates[id],
      year: year(surface.dates[id]),
      cover: surface.covers[id],
      standing: assets |> Map.get(id, []) |> Assets.standing(),
      length_ms: length_ms(under),
      playing?: playing != nil and Enum.any?(under, &(&1.manifestation_id == playing)),
      plays?: category == nil or sounds?(category)
    }
  end

  # What the transport plays through one after another, which is what Play and Shuffle fill
  # it with. A film plays and is watched, on a surface with a picture.
  defp sounds?(category), do: Surfaces.plays?(category) and not Surfaces.watched?(category)

  # A recorded date begins with its year where it has one; a date known only to a decade
  # or a season does not, and is shown as recorded and ordered with the undated.
  defp year(nil), do: nil

  defp year(date) do
    case Integer.parse(date) do
      {year, _rest} when year > 999 -> year
      _no_year -> nil
    end
  end

  # How long a holding runs: the sum of what each member that carries nothing further is
  # recorded to run (spec-01 §8.4), and nil where any of them has no recorded figure, since
  # a sum missing a term is not the length of the whole.
  defp length_ms([]), do: nil

  defp length_ms(under) do
    leaves = Enum.filter(under, & &1.leaf?)

    if Enum.all?(leaves, & &1.ms), do: leaves |> Enum.map(& &1.ms) |> Enum.sum()
  end

  # Each holding's manifestation and everything beneath it, with whether it carries
  # anything further and its recorded length. One walk for the page.
  defp tree(borne) when map_size(borne) == 0, do: %{}

  defp tree(borne) do
    {work_ids, manifestation_ids} = borne |> Enum.to_list() |> Enum.unzip()

    initial =
      from r in fragment(
             "SELECT * FROM unnest(?::uuid[], ?::uuid[]) AS r(work_id, manifestation_id)",
             type(^work_ids, {:array, Ecto.UUID}),
             type(^manifestation_ids, {:array, Ecto.UUID})
           ),
           select: %{work_id: r.work_id, manifestation_id: r.manifestation_id}

    deeper =
      from p in ManifestationPart,
        join: t in "under",
        on: t.manifestation_id == p.whole_id,
        select: %{work_id: t.work_id, manifestation_id: p.part_id}

    wholes = from p in ManifestationPart, distinct: true, select: %{id: p.whole_id}

    from(t in "under",
      left_join: w in subquery(wholes),
      on: w.id == t.manifestation_id,
      left_join: e in Extent,
      on: e.res_id == t.manifestation_id and e.unit == :millisecond,
      select: %{
        work_id: type(t.work_id, Ecto.UUID),
        manifestation_id: type(t.manifestation_id, Ecto.UUID),
        leaf?: is_nil(w.id),
        ms: e.magnitude
      }
    )
    |> recursive_ctes(true)
    |> with_cte("under", as: ^union_all(initial, ^deeper))
    |> Repo.all()
    |> Enum.group_by(& &1.work_id)
  end

  # The acquired bytes under each holding, which is what §16.2's standing is about: a
  # derived or normalized copy is regenerable from them and a fault in it is not a fault
  # in what the household holds. A recycled or purged digital item holds nothing any more.
  defp acquired_assets(tree) do
    by_manifestation =
      for {work_id, under} <- tree, %{manifestation_id: m} <- under, into: %{}, do: {m, work_id}

    manifestations = Map.keys(by_manifestation)

    Repo.all(
      from d in DigitalItem,
        join: a in Asset,
        on: a.digital_item_id == d.id,
        join: r in AssetRole,
        on: r.asset_id == a.id and r.role_class == :acquired,
        where: d.manifestation_id in ^manifestations,
        where: d.id not in subquery(from x in RecycledRes, select: x.res_id),
        where: d.id not in subquery(from t in Tombstone, select: t.res_id),
        distinct: true,
        select: {d.manifestation_id, a.id}
    )
    |> Enum.group_by(&Map.fetch!(by_manifestation, elem(&1, 0)), &elem(&1, 1))
  end

  # The manifestation the transport is on for this principal, which a holding is playing
  # where it is among the holding's own.
  defp playing(principal_id, profile) do
    case Playback.current(principal_id, profile) do
      nil -> nil
      %{res_id: res_id} -> res_id
    end
  end

  # One group per kind of holding, in the order the registry draws the kinds, each under
  # the word it is counted by. A holding nothing has categorized is counted as what it is
  # known to be: a holding.
  defp grouped(holdings) do
    holdings
    |> Enum.group_by(& &1.category)
    |> Enum.map(fn {category, members} ->
      %{category: category, counted: counted(category), holdings: members}
    end)
    |> Enum.sort_by(&order(&1.category))
  end

  defp counted(nil), do: "holdings"
  defp counted(category), do: Surfaces.category_icon(category).counted

  defp order(nil), do: {1, ""}
  defp order(category), do: {0, Enum.find_index(Surfaces.drawn_categories(), &(&1 == category))}

  # §8.4's band 4 for a body of work: how many of each kind, the years it spans, how long
  # all of it runs, and what the household does not know to be intact.
  defp facts(holdings) do
    years = holdings |> Enum.map(& &1.year) |> Enum.reject(&is_nil/1)
    lengths = Enum.map(holdings, & &1.length_ms)

    %{
      counts: holdings |> grouped() |> Enum.map(&{&1.counted, length(&1.holdings)}),
      span: if(years != [], do: {Enum.min(years), Enum.max(years)}),
      running_ms: lengths |> Enum.reject(&is_nil/1) |> Enum.sum(),
      unmeasured: Enum.count(lengths, &is_nil/1),
      not_known_intact: Enum.filter(holdings, &not_known_intact?/1)
    }
  end

  # §8.4's band 6: the holdings beside these ones. The year the earliest of them came out
  # and the day the earliest of them arrived, each with how many others are there, which
  # is what following it shows that this page does not. One with no others leads nowhere
  # new and is not offered.
  defp connections(agent_id, holdings) do
    [
      beside("everything", "year", earliest_year(holdings), agent_id),
      beside("recently_added", "arrived", earliest_arrival(holdings), agent_id)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp earliest_year(holdings) do
    case holdings |> Enum.map(& &1.year) |> Enum.reject(&is_nil/1) do
      [] -> nil
      years -> years |> Enum.min() |> Integer.to_string()
    end
  end

  defp earliest_arrival(holdings) do
    ids = Enum.map(holdings, & &1.id)

    Repo.one(
      from a in subquery(Entries.arrival_days()), where: a.res_id in ^ids, select: min(a.value)
    )
  end

  defp beside(_mode, _axis, nil, _agent_id), do: nil

  # The value came from the agent's own holdings, so the agent is among what it holds and
  # a distribution without it is a broken invariant rather than a count of nought.
  defp beside(mode, axis, value, agent_id) do
    {:ok, query} = Query.parse(mode, %{axis => value})
    %{"person" => %{^agent_id => own}} = Entries.distributions(["person"], query)

    case Entries.count(query) - own do
      0 -> nil
      others -> %{axis: axis, value: value, others: others, query: query}
    end
  end

  # §16.3: nothing checked, or checked and found wanting. A holding with no bytes has no
  # integrity to know and is not counted as either.
  defp not_known_intact?(%{standing: nil}), do: false
  defp not_known_intact?(%{standing: %{state: state}}), do: state != :verified

  # The name the page is headed by, every other name the agent carries, and whether the
  # one it is headed by is the household's own. An identifier a source gives the agent is
  # how that source points at it, not a name it is known by, so it is not among the others.
  defp names(agent_id, profile) do
    nomens = Map.get(Resolution.visible_many([agent_id], profile), agent_id, [])
    chosen = nomens != [] && Resolution.choose(nomens, profile)

    %{
      also:
        nomens
        |> Enum.filter(&is_nil(&1.scheme))
        |> Enum.map(& &1.nomen_string)
        |> Enum.uniq()
        |> List.delete(chosen && chosen.nomen_string),
      local?: chosen != false and chosen.provenance == :local
    }
  end

  # MusicBrainz's type is the one source that narrows an artist to a person or a group
  # (spec-04 §6.2), so a narrowed agent says so where its kind is shown.
  defp narrowed_by(agent_id) do
    Repo.exists?(
      from m in MusicBrainzArtist,
        where: m.agent_id == ^agent_id and not is_nil(m.type) and not is_nil(m.looked_up_at)
    ) && "MusicBrainz"
  end

  # §8.4's band 7: what members of the household have written about the agent, each
  # attributed to its author by name.
  defp notes(agent_id, profile) do
    authored =
      agent_id
      |> Annotations.current_on()
      |> Enum.filter(& &1.principal_id)
      |> Enum.reject(&(&1.body_type == "absence"))

    authors =
      Repo.all(
        from p in Principal,
          where: p.id in ^Enum.map(authored, & &1.principal_id),
          select: {p.id, p.person_id}
      )
      |> Map.new()

    people = authors |> Map.values() |> Enum.reject(&is_nil/1)
    resolved = Resolution.resolve_many(people, profile)
    composed = ComposedName.for_many(Repo.all(from r in Res, where: r.id in ^people), profile)

    for annotation <- Enum.sort_by(authored, & &1.id) do
      person = Map.fetch!(authors, annotation.principal_id)

      %{
        id: annotation.id,
        body: annotation.body,
        at: annotation.inserted_at,
        by: person && ((resolved[person] && resolved[person].nomen_string) || composed[person])
      }
    end
  end
end
