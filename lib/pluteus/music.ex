defmodule Pluteus.Music do
  @moduledoc """
  The catalog read as music (spec-07 §6.4): albums, songs and artists.

  An album is a release manifestation: one embodying an expression of a work
  whose category is the release category, and not itself a part of another
  manifestation, since a release's media embody the same aggregating
  expression. Its songs are the track manifestations that are parts of its
  media, in disc and track order. An artist is the agent a credit names
  (spec-04 §6.4), which is a res like any other and can be starred and rated
  as one.

  A credit that names no artist yet is not shown as one. Placement names an
  artist for every credit it writes, and the credit stage names one for any
  credit that has none, so this is a catalog waiting for that pass rather than
  an artist the household cannot reach.

  Names are resolved under the profile given. Only live res appear: a recycled
  or purged album, medium or track is left out wherever it would be shown.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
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

  defmodule Artist do
    @moduledoc "An artist: the agent a credit names."
    defstruct [:id, :name, :musicbrainz_id]
    @type t :: %__MODULE__{}
  end

  defmodule Song do
    @moduledoc "A track manifestation as a song."
    defstruct [
      :id,
      :work_id,
      :album_id,
      :title,
      :disc,
      :track,
      :artists,
      :digital_item_id,
      :master,
      :original,
      :suffix,
      :extent,
      :probe,
      :created,
      :duration_s,
      :bpm,
      :named_by
    ]

    @type t :: %__MODULE__{}
  end

  defmodule Album do
    @moduledoc """
    A release manifestation as an album, with its songs in order.

    `original` and `probe` are the release's own acquired asset and its reading, which a
    release ripped to one file has and a release held as a file per track does not.
    """
    defstruct [:id, :work_id, :name, :artists, :songs, :created, :original, :probe]
    @type t :: %__MODULE__{}
  end

  # --- Albums -----------------------------------------------------------------

  @doc """
  Every live album's identifier, in identifier order.
  """
  @spec album_ids() :: [Ecto.UUID.t()]
  def album_ids, do: live_albums(Manifestation)

  # The live albums among the manifestations named, asked of those alone rather than of
  # every album, which a page asking about one or a few of them would otherwise pay for.
  defp live_albums_among(ids), do: live_albums(from(m in Manifestation, where: m.id in ^ids))

  defp live_albums(manifestations) do
    ranks = Enum.map(Nomen.provenance_rank(), &Atom.to_string/1)

    Repo.all(
      from m in manifestations,
        join: e in Embodiment,
        on: e.manifestation_id == m.id,
        join: x in Expression,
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
    )
  end

  @doc """
  Every live album, with its songs.
  """
  @spec library(Profile.t()) :: [Album.t()]
  def library(profile), do: albums(album_ids(), profile)

  @doc """
  One live album with its songs, or nil where the identifier names none.
  """
  @spec album(Ecto.UUID.t(), Profile.t()) :: Album.t() | nil
  def album(album_id, profile) do
    case live_albums_among([album_id]) do
      [^album_id] -> hd(albums([album_id], profile))
      [] -> nil
    end
  end

  @doc """
  Where each of the tracks named is held, for a surface listing many of them that says only
  that: the live album each is a track of, with its position there and the album's work and
  name. A track on no live album is not in the answer; one on several is placed on the one
  minted first. In a bounded number of queries however many tracks are named.
  """
  @spec places([Ecto.UUID.t()], Profile.t()) :: %{
          Ecto.UUID.t() => %{track: integer() | nil, album: map()}
        }
  def places([], _profile), do: %{}

  def places(track_ids, profile) do
    held =
      Repo.all(
        from track in ManifestationPart,
          join: medium in ManifestationPart,
          on: medium.part_id == track.whole_id,
          where: track.part_id in ^track_ids,
          where: track.part_id not in subquery(recycled()),
          where: track.part_id not in subquery(purged()),
          where: medium.part_id not in subquery(recycled()),
          where: medium.part_id not in subquery(purged()),
          select: {track.part_id, medium.whole_id, track.position}
      )

    live = held |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> live_albums_among()
    works = works_of(live)
    names = nomens(live, profile)

    held
    |> Enum.filter(fn {_track, album, _position} -> album in live end)
    |> Enum.sort()
    |> Enum.uniq_by(&elem(&1, 0))
    |> Map.new(fn {track, album, position} ->
      name = names[album] && names[album].nomen_string
      {track, %{track: position, album: %{id: album, work_id: works[album], name: name}}}
    end)
  end

  @doc """
  The live album a release work is published as, or nil where the work is published as
  none — a track's work, or a release whose manifestation is recycled.

  The release manifestation is the one embodying the work that is not itself a part of
  another: a release's media embody the same expression and are parts of it.
  """
  @spec album_of_work(Ecto.UUID.t(), Profile.t()) :: Album.t() | nil
  def album_of_work(work_id, profile) do
    ranks = Enum.map(Nomen.provenance_rank(), &Atom.to_string/1)

    found =
      Repo.one(
        from m in Manifestation,
          join: e in Embodiment,
          on: e.manifestation_id == m.id,
          join: x in Expression,
          on: x.id == e.expression_id,
          where: x.work_id == ^work_id,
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
          order_by: m.id,
          limit: 1,
          select: m.id
      )

    found && hd(albums([found], profile))
  end

  @doc """
  One live song, with the album it is on, or nil where the identifier names
  none.
  """
  @spec song(Ecto.UUID.t(), Profile.t()) :: {Song.t(), Album.t()} | nil
  def song(song_id, profile) do
    with [album_id | _] <- albums_of([song_id]),
         %Album{} = album <- album(album_id, profile),
         %Song{} = song <- Enum.find(album.songs, &(&1.id == song_id)) do
      {song, album}
    else
      _none -> nil
    end
  end

  @doc """
  The songs with the given identifiers that are live, in the order given.
  """
  @spec songs([Ecto.UUID.t()], Profile.t()) :: [Song.t()]
  def songs(song_ids, profile) do
    by_id =
      song_ids
      |> albums_of()
      |> live_albums_among()
      |> albums(profile)
      |> Enum.flat_map(& &1.songs)
      |> Map.new(&{&1.id, &1})

    for id <- song_ids, Map.has_key?(by_id, id), do: by_id[id]
  end

  defp albums_of(song_ids) do
    Repo.all(
      from track in ManifestationPart,
        join: medium in ManifestationPart,
        on: medium.part_id == track.whole_id,
        where: track.part_id in ^song_ids,
        distinct: true,
        select: medium.whole_id
    )
  end

  @doc """
  Albums with their songs, for identifiers already known to be live albums.
  """
  @spec albums([Ecto.UUID.t()], Profile.t()) :: [Album.t()]
  def albums([], _profile), do: []

  def albums(album_ids, profile) do
    media = live_parts(album_ids)
    tracks = live_parts(Enum.map(media, &elem(&1, 1)))
    track_ids = Enum.map(tracks, &elem(&1, 1))
    found = gathered(album_ids, track_ids, profile)

    medium_of =
      Map.new(media, fn {album_id, medium_id, disc} -> {medium_id, {album_id, disc}} end)

    songs_by_album =
      tracks
      |> Enum.map(fn {medium_id, track_id, position} ->
        {album_id, disc} = medium_of[medium_id]
        song(track_id, album_id, disc, position, found)
      end)
      |> Enum.sort_by(&{&1.disc || 0, &1.track || 0, &1.id})
      |> Enum.group_by(& &1.album_id)

    Enum.map(album_ids, &album(&1, Map.get(songs_by_album, &1, []), found))
  end

  @doc """
  One recording held as a track manifestation, as a song: with the release it is a track
  of where it is one, and on its own, with no release, disc or position, where it is not.

  What a page about one recording shows of it, whichever of the two it is, is the same
  set of facts read the same way, so both come through the one gathering every album's
  songs come through.
  """
  @spec recording(Ecto.UUID.t(), Profile.t()) :: Song.t()
  def recording(track_id, profile) do
    case song(track_id, profile) do
      {song, _album} -> song
      nil -> song(track_id, nil, nil, nil, gathered([], [track_id], profile))
    end
  end

  # Everything a song or an album is drawn from, for the albums and tracks named, in a
  # bounded number of queries however many there are.
  defp gathered(album_ids, track_ids, profile) do
    works = works_of(album_ids ++ track_ids)
    performances = performances_of(track_ids)
    credits = effective_credits(Map.values(works), Map.values(performances))
    items = digital_items_of(album_ids ++ track_ids)
    assets = assets_of(Map.values(items))
    probes = probes_of(album_ids ++ track_ids, items, assets)
    measurements = Annotations.current_by_tool(track_ids, "measurements")
    agents = for {_key, list} <- credits, credit <- list, credit.agent_id, do: credit.agent_id
    masters = for {{_item, :normalized}, asset} <- assets, do: asset.id
    nomens = nomens(album_ids ++ track_ids ++ agents ++ masters, profile)
    names = Map.new(nomens, fn {id, nomen} -> {id, nomen.nomen_string} end)
    created = created(album_ids ++ track_ids)
    extents = extents_of(track_ids)

    %{
      works: works,
      performances: performances,
      credits: credits,
      items: items,
      assets: assets,
      probes: probes,
      names: names,
      nomens: nomens,
      created: created,
      extents: extents,
      measurements: measurements
    }
  end

  defp song(track_id, album_id, disc, position, found) do
    item = found.items[track_id]
    master = item && found.assets[{item, :normalized}]
    extent = found.extents[track_id]

    %Song{
      id: track_id,
      work_id: found.works[track_id],
      album_id: album_id,
      title: found.names[track_id],
      disc: disc,
      track: position,
      artists: artists(performers(track_id, found), found.names),
      digital_item_id: item,
      master: master,
      original: item && found.assets[{item, :acquired}],
      suffix: suffix(master, found.names),
      extent: extent,
      probe: found.probes[track_id] || (extent && found.probes[album_id]),
      created: found.created[track_id],
      duration_s: duration_s(extent, found.probes[track_id]),
      bpm: measure(found.measurements[track_id], "tempo_bpm"),
      named_by: named_by(found.nomens[track_id])
    }
  end

  @doc """
  One measure of a track, from whichever tool's current body carries it, or nil where
  none does.

  Each tool measures different things of the same bytes, so the measure names the body
  it is in. Two tools carrying one measure would be two accounts of it with nothing to
  choose between them, and that raises rather than showing whichever was read first.
  """
  @spec measure(%{String.t() => %{body: map()}} | nil, String.t()) :: number() | nil
  def measure(nil, _key), do: nil

  def measure(by_tool, key) do
    case for({_tool, %{body: %{^key => value}}} <- by_tool, do: value) do
      [] -> nil
      [value] -> value
      several -> raise ArgumentError, "#{length(several)} tools measured #{key} of one track"
    end
  end

  # Who in the household gave a song the name it is shown under, where the name is the
  # household's own rather than what the release carried.
  defp named_by(%Nomen{provenance: :local, assigner_id: assigner}), do: assigner
  defp named_by(_carried_or_absent), do: nil

  # An album credited to no album artist is credited to its songs' artists.
  defp album(album_id, songs, found) do
    album_artists =
      case artists(found.credits[{found.works[album_id], :album_artist}], found.names) do
        [] -> songs |> Enum.flat_map(& &1.artists) |> Enum.uniq_by(& &1.id)
        credited -> credited
      end

    item = found.items[album_id]

    %Album{
      id: album_id,
      work_id: found.works[album_id],
      name: found.names[album_id],
      artists: album_artists,
      songs: songs,
      created: found.created[album_id],
      original: item && found.assets[{item, :acquired}],
      probe: found.probes[album_id]
    }
  end

  # {whole, part, position} for each live part of the given wholes.
  defp live_parts(whole_ids) do
    Repo.all(
      from p in ManifestationPart,
        where: p.whole_id in ^whole_ids,
        where: p.part_id not in subquery(recycled()),
        where: p.part_id not in subquery(purged()),
        select: {p.whole_id, p.part_id, p.position}
    )
  end

  defp works_of(manifestation_ids) do
    Map.new(
      Repo.all(
        from e in Embodiment,
          join: x in Expression,
          on: x.id == e.expression_id,
          where: e.manifestation_id in ^manifestation_ids,
          order_by: e.expression_id,
          select: {e.manifestation_id, x.work_id}
      )
    )
  end

  # The recording each track embodies. A work gathers every performance of a song — a
  # cover and a live take among them (spec-01 §6.4) — so who a song is by is the
  # performance's to say before it is the work's.
  defp performances_of(track_ids) do
    Map.new(
      Repo.all(
        from e in Embodiment,
          where: e.manifestation_id in ^track_ids,
          where: not e.augmentation,
          order_by: e.expression_id,
          select: {e.manifestation_id, e.expression_id}
      )
    )
  end

  # A song's performers: those credited on its recording where any are, and otherwise those
  # credited on its work, which is where placement credits a track's artists.
  defp performers(track_id, found) do
    found.credits[{found.performances[track_id], :artist}] ||
      found.credits[{found.works[track_id], :artist}]
  end

  defp effective_credits(work_ids, expression_ids) do
    Repo.all(
      from c in Credit.in_force(),
        where: c.work_id in ^work_ids or c.expression_id in ^expression_ids,
        order_by: c.position
    )
    |> Enum.group_by(&{&1.work_id || &1.expression_id, &1.role})
  end

  defp artists(nil, _names), do: []

  defp artists(credits, names) do
    credits
    |> Enum.filter(& &1.agent_id)
    |> Enum.map(fn %Credit{agent_id: agent_id} = credit ->
      %Artist{
        id: agent_id,
        name: names[agent_id] || credit.name,
        musicbrainz_id: credit.musicbrainz_id
      }
    end)
    |> Enum.uniq_by(& &1.id)
  end

  defp digital_items_of(manifestation_ids) do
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

  defp assets_of(digital_item_ids) do
    Map.new(
      Repo.all(
        from a in Asset,
          join: r in AssetRole,
          on: r.asset_id == a.id,
          where: a.digital_item_id in ^digital_item_ids,
          where: r.role_class in [:normalized, :acquired],
          where: a.id not in subquery(recycled()),
          where: a.id not in subquery(purged()),
          order_by: [desc: a.id],
          select: {{a.digital_item_id, r.role_class}, a}
      )
    )
  end

  # spec-04 §6.1 records a probe against the asset whose bytes it read, so the
  # reading for a manifestation is the one on the asset carrying its bytes. That is
  # the Acquired asset: normalization may re-encode, and what a client is told about
  # the release is what arrived.
  defp probes_of(manifestation_ids, items, assets) do
    acquired =
      Map.new(manifestation_ids, fn manifestation_id ->
        {manifestation_id, assets[{items[manifestation_id], :acquired}]}
      end)

    bodies =
      acquired
      |> Map.values()
      |> Enum.reject(&is_nil/1)
      |> Enum.map(& &1.id)
      |> Annotations.current_bodies("probe")

    Map.new(acquired, fn
      {manifestation_id, nil} -> {manifestation_id, nil}
      {manifestation_id, asset} -> {manifestation_id, bodies[asset.id]}
    end)
  end

  defp extents_of(track_ids) do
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

  defp nomens(res_ids, profile) do
    res_ids
    |> Enum.uniq()
    |> Resolution.resolve_many(profile)
  end

  defp created(res_ids) do
    Map.new(Repo.all(from r in Res, where: r.id in ^res_ids, select: {r.id, r.inserted_at}))
  end

  defp suffix(nil, _names), do: nil

  defp suffix(asset, names) do
    case Path.extname(names[asset.id] || "") do
      "." <> extension -> String.downcase(extension)
      "" -> nil
    end
  end

  defp duration_s({start_ms, end_ms}, _probe), do: div(end_ms - start_ms, 1000)
  defp duration_s(nil, nil), do: nil

  # A container that states no duration leaves the length unknown, which §5.2 reports as
  # an absence rather than as nothing playing for no time.
  defp duration_s(nil, probe) do
    case Streams.duration_ms(probe) do
      nil -> nil
      milliseconds -> div(milliseconds, 1000)
    end
  end

  # --- What a song's probe says ----------------------------------------------

  @doc """
  The genres a song's probe names, in order.
  """
  @spec genres(Song.t()) :: [String.t()]
  def genres(%Song{probe: probe}) do
    case Streams.tags(probe)["genre"] do
      nil -> []
      value -> value |> String.split(";") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    end
  end

  @doc """
  The year a song's probe names, where it names one.
  """
  @spec year(Song.t()) :: pos_integer() | nil
  def year(%Song{probe: probe}) do
    with value when is_binary(value) <-
           Streams.first(Streams.tags(probe), ["date", "year", "originaldate", "releasedate"]),
         [_, digits] <- Regex.run(~r/\A(\d{4})/, value) do
      String.to_integer(digits)
    else
      _none -> nil
    end
  end

  @doc """
  The audio stream a song's probe found, which carries what the protocol asks
  of every song: its bit depth, sampling rate and channel count.
  """
  @spec audio_stream(Song.t()) :: map()
  def audio_stream(%Song{probe: nil}), do: %{}

  def audio_stream(%Song{probe: probe}) do
    probe |> Map.get("streams", []) |> Enum.find(%{}, &(&1["codec_type"] == "audio"))
  end

  @doc """
  A tag a song's probe read, where it carries one.
  """
  @spec tag(Song.t(), [String.t()]) :: String.t() | nil
  def tag(%Song{probe: probe}, keys), do: Streams.first(Streams.tags(probe), keys)

  @doc """
  A song's bit rate in kilobits a second, from its probe.
  """
  @spec bit_rate(Song.t()) :: non_neg_integer() | nil
  def bit_rate(%Song{probe: nil}), do: nil

  def bit_rate(%Song{probe: probe}) do
    case Integer.parse(get_in(probe, ["format", "bit_rate"]) || "") do
      {bits, _rest} -> div(bits, 1000)
      :error -> nil
    end
  end

  # --- Artists ----------------------------------------------------------------

  @doc """
  Every album artist, with the albums credited to it, by name.
  """
  @spec artists([Album.t()]) :: [{Artist.t(), [Album.t()]}]
  def artists(albums) do
    albums
    |> Enum.flat_map(fn album -> Enum.map(album.artists, &{&1, album}) end)
    |> Enum.group_by(&elem(&1, 0).id)
    |> Enum.map(fn {_id, [{artist, _} | _] = pairs} ->
      {artist, Enum.map(pairs, &elem(&1, 1))}
    end)
    |> Enum.sort_by(fn {artist, _} -> {String.downcase(artist.name), artist.id} end)
  end

  # --- Search -------------------------------------------------------------------

  @doc """
  The res among `res_ids` carrying any name that contains `query`, ignoring
  case. Every name a res carries is searched, not only the one it is shown
  under (spec-01 §7.4).
  """
  @spec named_containing([Ecto.UUID.t()], String.t()) :: MapSet.t()
  def named_containing(res_ids, query) do
    pattern = "%" <> String.replace(query, ~r/([\\%_])/, "\\\\\\1") <> "%"

    MapSet.new(
      Repo.all(
        from n in Nomen,
          where: n.res_id in ^res_ids,
          where: ilike(n.nomen_string, ^pattern),
          distinct: true,
          select: n.res_id
      )
    )
  end

  # --- Companions ---------------------------------------------------------------

  @doc """
  The stored asset of the companion of a kind linked to a manifestation: the
  acquired original of the companion's digital item.
  """
  @spec companion(Ecto.UUID.t(), String.t()) :: Asset.t() | nil
  def companion(manifestation_id, kind) do
    Repo.one(
      from link in Association,
        join: d in DigitalItem,
        on: d.manifestation_id == link.subject_id,
        join: a in Asset,
        on: a.digital_item_id == d.id,
        join: r in AssetRole,
        on: r.asset_id == a.id and r.role_class == :acquired,
        where: link.refinement == ^Place.companion_link(kind),
        where: link.object_id == ^manifestation_id,
        where: link.subject_id not in subquery(recycled()),
        where: link.subject_id not in subquery(purged()),
        order_by: [desc: a.id],
        limit: 1,
        select: a
    )
  end

  defp recycled, do: from(b in RecycledRes, select: b.res_id)
  defp purged, do: from(t in Tombstone, select: t.res_id)
end
