defmodule Pluteus.Browse.Continue do
  @moduledoc """
  A principal's Continue list ([spec-10] §13.4).

  An entry is a holding, and what to go back to in it: the film itself, or the episode of a
  series. A holding is listed for:

    * a position held in it, or in something it carries;
    * a finished member of an ordered grouping, where a later member can be played.

  Each holding has one entry, for what the principal did in it last, and the most recent
  comes first. A dismissed holding has none until the principal does something in it again.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Extent
  alias Pluteus.Catalog.Grouping
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Consumption
  alias Pluteus.Events
  alias Pluteus.Ingest.Registry, as: Formats
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Playback
  alias Pluteus.Principals.Device
  alias Pluteus.Repo
  alias Pluteus.Serials

  @typedoc """
  A holding to go back to. `work` is what is opened, which is `holding` itself where the
  holding carries no members. `stopped` is nil for a next member nothing has been played
  of, and `missing` is how many members before it have nothing to play.
  """
  @type entry :: %{
          holding: Ecto.UUID.t(),
          work: Ecto.UUID.t(),
          res: Ecto.UUID.t(),
          at: DateTime.t(),
          stopped: Events.ResumePosition.t() | nil,
          missing: non_neg_integer()
        }

  @typedoc """
  Where in its grouping a member is: the season and number its serial gives it, or its
  place in the order of everything the grouping carries.
  """
  @type place ::
          {:numbered, season :: pos_integer() | nil, number :: non_neg_integer()}
          | {:of, pos_integer(), pos_integer()}

  @typedoc """
  What a surface says of an entry. `name` is nil where what is opened is the holding
  itself. `position` is nil for a next member nothing has been played of, and `extent` is
  in its unit.
  """
  @type described :: %{
          work: Ecto.UUID.t(),
          category: String.t() | nil,
          name: String.t() | nil,
          place: place() | nil,
          missing: non_neg_integer(),
          position: non_neg_integer() | nil,
          unit: atom() | nil,
          extent: pos_integer() | nil,
          device: %{id: Ecto.UUID.t(), label: String.t()} | nil
        }

  @doc """
  A principal's entries, most recent first.
  """
  @spec entries(Ecto.UUID.t(), Profile.t()) :: [entry()]
  def entries(principal_id, %Profile{} = profile) do
    positions = Events.resumable(principal_id)
    held = Map.new(positions, &{&1.res_id, &1})
    followed = followed(principal_id, profile)
    ids = Enum.uniq(Map.keys(held) ++ Enum.map(followed, & &1.res))

    works = Catalog.works_of_many(ids)
    holdings = Map.merge(works, Grouping.presented_by(ids))
    gone = gone(ids ++ Map.values(works))

    left_off = for p <- positions, do: %{res: p.res_id, at: p.reported_at, missing: 0}

    (left_off ++ followed)
    |> Enum.reject(&(works[&1.res] == nil or &1.res in gone or works[&1.res] in gone))
    |> Enum.map(
      &Map.merge(&1, %{
        holding: Map.fetch!(holdings, &1.res),
        work: Map.fetch!(works, &1.res),
        stopped: held[&1.res]
      })
    )
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
    |> Enum.uniq_by(& &1.holding)
    |> undismissed(principal_id)
  end

  @doc """
  What a surface says of each entry, keyed by holding.
  """
  @spec describe([entry()], Profile.t()) :: %{Ecto.UUID.t() => described()}
  def describe(entries, %Profile{} = profile) do
    ids = Enum.map(entries, & &1.res)
    categories = entries |> Enum.flat_map(&[&1.work, &1.holding]) |> Entries.categories_of()
    members = for %{work: work, holding: holding} <- entries, work != holding, do: work
    names = Resolution.resolve_many(members, profile)
    places = places(entries, categories)
    extents = extents(ids)
    devices = devices(for %{stopped: %{device_id: id}} <- entries, do: id)

    Map.new(entries, fn entry ->
      {entry.holding,
       Map.merge(
         %{
           work: entry.work,
           category: categories[entry.work],
           name: if(entry.work != entry.holding, do: Map.fetch!(names, entry.work).nomen_string),
           place: places[entry.res],
           missing: entry.missing
         },
         stopped(entry.stopped, extents, devices)
       )}
    end)
  end

  # The next member after the one finished last in each grouping, at the time that was
  # finished.
  defp followed(principal_id, profile) do
    finished = Events.last_recorded(principal_id, "completed")
    memberships = finished |> Map.keys() |> Grouping.memberships()

    latest =
      memberships
      |> Enum.group_by(fn {_res, membership} -> elem(membership, 1) end)
      |> Map.new(fn {_grouping, members} ->
        Enum.max_by(members, fn {res, _how} -> finished[res] end, DateTime)
      end)

    for {res, next} <- Playback.following_each(latest, principal_id, profile) do
      %{res: next.res_id, at: finished[res], missing: next.missing}
    end
  end

  defp gone(ids) do
    MapSet.new(
      Repo.all(
        from(r in RecycledRes,
          where: r.res_id in ^ids,
          select: r.res_id,
          union: ^from(t in Tombstone, where: t.res_id in ^ids, select: t.res_id)
        )
      )
    )
  end

  # Anything done in a holding after it was dismissed brings it back.
  defp undismissed(entries, principal_id) do
    dismissed = Consumption.dismissed_at(principal_id, Enum.map(entries, & &1.holding))

    Enum.reject(entries, fn %{holding: holding, at: at} ->
      dismissed[holding] != nil and DateTime.compare(dismissed[holding], at) != :lt
    end)
  end

  defp places(entries, categories) do
    ids = Enum.map(entries, & &1.res)
    holdings = Map.new(entries, &{&1.res, &1.holding})

    positions =
      Map.new(
        Repo.all(
          from p in ManifestationPart, where: p.part_id in ^ids, select: {p.part_id, p.position}
        )
      )

    for {id, {:carried, _grouping, members}} <- Grouping.memberships(ids),
        place = place(id, categories[holdings[id]], positions[id], members),
        into: %{},
        do: {id, place}
  end

  # A serial's positions are its own numbering, so a member it gives none has no place. What
  # any other grouping carries is counted along its order.
  defp place(id, category, position, members) do
    if category in Formats.serial_categories() do
      case Serials.seasoned(position, Formats.season_stride(category)) do
        {_season, nil} -> nil
        {season, number} -> {:numbered, season, number}
      end
    else
      {:of, Enum.find_index(members, &(&1 == id)) + 1, length(members)}
    end
  end

  defp extents(ids) do
    Map.new(
      Repo.all(
        from x in Extent, where: x.res_id in ^ids, select: {{x.res_id, x.unit}, x.magnitude}
      )
    )
  end

  defp devices(ids),
    do: Map.new(Repo.all(from d in Device, where: d.id in ^ids, select: {d.id, d.label}))

  defp stopped(nil, _extents, _devices),
    do: %{position: nil, unit: nil, extent: nil, device: nil}

  defp stopped(held, extents, devices) do
    %{
      position: held.position,
      unit: held.unit,
      extent: extents[{held.res_id, held.unit}],
      device: %{id: held.device_id, label: Map.fetch!(devices, held.device_id)}
    }
  end
end
