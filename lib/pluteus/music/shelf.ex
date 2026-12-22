defmodule Pluteus.Music.Shelf do
  @moduledoc "What the music library is ordered, filtered and counted by."

  import Ecto.Query

  alias Pluteus.Annotations
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Manifestation
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Streams
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo

  @genre ["genre"]
  @year ["date", "year", "originaldate", "releasedate"]

  @type track :: %{
          id: Ecto.UUID.t(),
          album_id: Ecto.UUID.t(),
          disc: integer() | nil,
          position: integer() | nil
        }

  @type description :: %{
          genres: [String.t()],
          year: pos_integer() | nil,
          duration_s: integer() | nil
        }

  @doc "Every live album's identifier, in identifier order."
  @spec album_ids() :: [Ecto.UUID.t()]
  def album_ids, do: Repo.all(albums())

  @doc "The identifiers among those given that name live albums, in identifier order."
  @spec albums_among([Ecto.UUID.t()]) :: [Ecto.UUID.t()]
  def albums_among([]), do: []
  def albums_among(ids), do: Repo.all(from [album: m] in albums(), where: m.id in ^ids)

  @doc "The live album a work is published as, or nil where it is published as none."
  @spec album_of_work(Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def album_of_work(work_id),
    do: Repo.one(from [expression: x] in albums(), where: x.work_id == ^work_id, limit: 1)

  defp albums do
    ranks = Enum.map(Nomen.provenance_rank(), &Atom.to_string/1)

    from m in Manifestation,
      as: :album,
      join: e in Embodiment,
      on: e.manifestation_id == m.id,
      join: x in Expression,
      as: :expression,
      on: x.id == e.expression_id,
      where:
        fragment(
          """
          (SELECT c.value FROM categories c
             WHERE c.res_id = ? AND c.scheme = ?
             ORDER BY array_position(?::text[], c.provenance::text) LIMIT 1) = ?
          """,
          x.work_id,
          ^Place.category_scheme(),
          ^ranks,
          ^Registry.release_category()
        ),
      where: m.id not in subquery(from p in ManifestationPart, select: p.part_id),
      where: m.id not in subquery(recycled()),
      where: m.id not in subquery(purged()),
      distinct: true,
      order_by: m.id,
      select: m.id
  end

  @doc "The live tracks of the albums given, in disc and track order, albums in the order given."
  @spec tracks([Ecto.UUID.t()]) :: [track()]
  def tracks([]), do: []

  def tracks(album_ids) do
    by_album =
      from([medium: medium] in parts(), where: medium.whole_id in ^album_ids)
      |> Repo.all()
      |> Enum.sort_by(&{&1.disc || 0, &1.position || 0, &1.id})
      |> Enum.group_by(& &1.album_id)

    Enum.flat_map(album_ids, &Map.get(by_album, &1, []))
  end

  @doc "Every place on a live album the live tracks given have, ordered by track and album."
  @spec placed([Ecto.UUID.t()]) :: [track()]
  def placed([]), do: []

  def placed(track_ids) do
    held = Repo.all(from [track: track] in parts(), where: track.part_id in ^track_ids)
    live = held |> Enum.map(& &1.album_id) |> Enum.uniq() |> albums_among() |> MapSet.new()

    held
    |> Enum.filter(&(&1.album_id in live))
    |> Enum.sort_by(&{&1.id, &1.album_id, &1.disc || 0, &1.position || 0})
  end

  defp parts do
    from medium in ManifestationPart,
      as: :medium,
      join: track in ManifestationPart,
      as: :track,
      on: track.whole_id == medium.part_id,
      where: medium.part_id not in subquery(recycled()),
      where: medium.part_id not in subquery(purged()),
      where: track.part_id not in subquery(recycled()),
      where: track.part_id not in subquery(purged()),
      select: %{
        id: track.part_id,
        album_id: medium.whole_id,
        disc: medium.position,
        position: track.position
      }
  end

  @doc "The name each res is shown under, keyed by res."
  @spec names([Ecto.UUID.t()], Profile.t()) :: %{Ecto.UUID.t() => String.t()}
  def names(res_ids, profile) do
    res_ids
    |> Enum.uniq()
    |> Resolution.resolve_many(profile)
    |> Map.new(fn {id, nomen} -> {id, nomen.nomen_string} end)
  end

  @doc "When each res entered the catalog."
  @spec created([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => DateTime.t()}
  def created(res_ids),
    do: Map.new(Repo.all(from r in Res, where: r.id in ^res_ids, select: {r.id, r.inserted_at}))

  @doc "When the latest of the res given entered the catalog, or nil where none is given."
  @spec last_created([Ecto.UUID.t()]) :: DateTime.t() | nil
  def last_created(res_ids),
    do: Repo.one(from r in Res, where: r.id in ^res_ids, select: max(r.inserted_at))

  @doc "The live digital item each manifestation is held as."
  @spec items([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => Ecto.UUID.t()}
  def items(manifestation_ids) do
    Map.new(
      Repo.all(
        from d in DigitalItem,
          where: d.manifestation_id in ^manifestation_ids,
          where: d.id not in subquery(recycled()),
          where: d.id not in subquery(purged()),
          order_by: [desc: d.id],
          select: {d.manifestation_id, d.id}
      )
    )
  end

  @doc "The live assets in the roles given of the digital items given, as a query."
  @spec assets([Ecto.UUID.t()], [atom()]) :: Ecto.Query.t()
  def assets(digital_item_ids, roles) do
    from a in Asset,
      join: r in AssetRole,
      on: r.asset_id == a.id,
      where: a.digital_item_id in ^digital_item_ids,
      where: r.role_class in ^roles,
      where: a.id not in subquery(recycled()),
      where: a.id not in subquery(purged()),
      order_by: [desc: a.id]
  end

  @doc "The stretch of its release's recording each track is, in milliseconds."
  @spec extents([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => {integer(), integer()}}
  def extents(track_ids) do
    Map.new(
      Repo.all(
        from a in Association,
          join: address in Address,
          on: address.id == a.subject_id,
          where: a.refinement == "extent-of" and a.object_id in ^track_ids,
          select: {a.object_id, {address.start_ms, address.end_ms}}
      )
    )
  end

  @doc "The genres, year and length each track's file names, keyed by track."
  @spec described([track()]) :: %{Ecto.UUID.t() => description()}
  def described(tracks) do
    items = items(Enum.flat_map(tracks, &[&1.id, &1.album_id]))

    acquired =
      Map.new(
        Repo.all(
          from [a, _role] in assets(Map.values(items), [:acquired]),
            select: {a.digital_item_id, a.id}
        )
      )

    probes = probes(Map.values(acquired))
    extents = extents(Enum.map(tracks, & &1.id))
    held = fn manifestation_id -> probes[acquired[items[manifestation_id]]] end

    Map.new(tracks, fn track ->
      own = held.(track.id)
      extent = extents[track.id]
      tags = Streams.tags(own || (extent && held.(track.album_id)))

      {track.id, %{genres: genres(tags), year: year(tags), duration_s: duration_s(extent, own)}}
    end)
  end

  defp probes(asset_ids) do
    wanted = @genre ++ @year

    Map.new(
      Repo.all(
        from a in Annotations.current(asset_ids, "probe"),
          select:
            {a.target_id,
             type(
               fragment(
                 """
                 (SELECT jsonb_build_object(
                    'format', jsonb_build_object(
                      'format_name', format->'format_name',
                      'duration', format->'duration',
                      'tags', (SELECT jsonb_object_agg(key, value)
                                 FROM jsonb_each(format->'tags') WHERE lower(key) = ANY(?))),
                    'streams', CASE WHEN format->>'format_name' = ANY(?) THEN
                      (SELECT jsonb_agg(stream ORDER BY number)
                         FROM jsonb_array_elements(?->'streams')
                           WITH ORDINALITY AS s(stream, number))
                      ELSE '[]' END)
                    FROM (SELECT ?->'format' AS format OFFSET 0) AS probe)
                 """,
                 ^wanted,
                 ^Registry.formats_tagged_on_stream(),
                 a.body,
                 a.body
               ),
               :map
             )}
      )
    )
  end

  @doc "How long a track is in whole seconds, or nil where its container states no duration."
  @spec duration_s({integer(), integer()} | nil, map() | nil) :: integer() | nil
  def duration_s({start_ms, end_ms}, _probe), do: div(end_ms - start_ms, 1000)
  def duration_s(nil, nil), do: nil

  def duration_s(nil, probe) do
    case Streams.duration_ms(probe) do
      nil -> nil
      milliseconds -> div(milliseconds, 1000)
    end
  end

  @doc "The genres a file's tags name, in order."
  @spec genres(map()) :: [String.t()]
  def genres(tags) do
    case Streams.first(tags, @genre) do
      nil -> []
      value -> value |> String.split(";") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    end
  end

  @doc "The year a file's tags name, where they name one."
  @spec year(map()) :: pos_integer() | nil
  def year(tags) do
    with value when is_binary(value) <- Streams.first(tags, @year),
         [_, digits] <- Regex.run(~r/\A(\d{4})/, value) do
      String.to_integer(digits)
    else
      _none -> nil
    end
  end

  defp recycled, do: from(b in RecycledRes, select: b.res_id)
  defp purged, do: from(t in Tombstone, select: t.res_id)
end
