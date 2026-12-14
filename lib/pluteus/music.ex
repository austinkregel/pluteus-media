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

  Albums and songs are read in full here, for the ones being shown.
  `Pluteus.Music.Shelf` and `Pluteus.Music.Billing` read what a list of them is
  ordered, filtered and counted by.

  Names are resolved under the profile given. Only live res appear: a recycled
  or purged album, medium or track is left out wherever it would be shown.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Streams
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Music.Billing
  alias Pluteus.Music.Shelf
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
      :tags,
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

  defmodule Listing do
    @moduledoc """
    An album as a list shows it: its songs counted, their lengths added up, the year its
    first song names and every genre any of them names.
    """
    defstruct [:id, :work_id, :name, :artists, :created, :song_count, :duration_s, :year, :genres]
    @type t :: %__MODULE__{}
  end

  # --- Albums -----------------------------------------------------------------

  @doc """
  One live album with its songs, or nil where the identifier names none.
  """
  @spec album(Ecto.UUID.t(), Profile.t()) :: Album.t() | nil
  def album(album_id, profile) do
    case Shelf.albums_among([album_id]) do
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
    held = Shelf.placed(track_ids)
    album_ids = held |> Enum.map(& &1.album_id) |> Enum.uniq()
    works = Billing.works(album_ids)
    names = Shelf.names(album_ids, profile)

    held
    |> Enum.uniq_by(& &1.id)
    |> Map.new(fn %{id: id, album_id: album_id, position: position} ->
      album = %{id: album_id, work_id: works[album_id], name: names[album_id]}
      {id, %{track: position, album: album}}
    end)
  end

  @doc """
  The live album a release work is published as, or nil where the work is published as
  none — a track's work, or a release whose manifestation is recycled.
  """
  @spec album_of_work(Ecto.UUID.t(), Profile.t()) :: Album.t() | nil
  def album_of_work(work_id, profile) do
    found = Shelf.album_of_work(work_id)
    found && hd(albums([found], profile))
  end

  @doc """
  One live song, with the album it is on, or nil where the identifier names
  none. A song on several albums is given with the one minted first.
  """
  @spec song(Ecto.UUID.t(), Profile.t()) :: {Song.t(), Listing.t()} | nil
  def song(song_id, profile), do: [song_id] |> songs(profile) |> List.first()

  @doc """
  The songs with the given identifiers that are live, in the order given, each with the
  album it is on. A song on several albums is given with the one minted first.
  """
  @spec songs([Ecto.UUID.t()], Profile.t()) :: [{Song.t(), Listing.t()}]
  def songs(song_ids, profile) do
    placed = song_ids |> Enum.uniq() |> Shelf.placed() |> Enum.uniq_by(& &1.id)
    found = Map.new(on_albums(placed, profile), fn {song, album} -> {song.id, {song, album}} end)

    for id <- song_ids, pair = found[id], do: pair
  end

  @doc """
  The songs the given tracks are, in the order given, each with the album the track is on.
  """
  @spec on_albums([Shelf.track()], Profile.t()) :: [{Song.t(), Listing.t()}]
  def on_albums([], _profile), do: []

  def on_albums(tracks, profile) do
    album_ids = tracks |> Enum.map(& &1.album_id) |> Enum.uniq()
    listings = Map.new(listings(album_ids, profile), &{&1.id, &1})
    found = gathered(album_ids, tracks, Billing.of([], tracks, profile), profile)

    Enum.map(tracks, &{song_of(&1, found), listings[&1.album_id]})
  end

  @doc """
  Albums as a list shows them, for identifiers already known to be live albums.
  """
  @spec listings([Ecto.UUID.t()], Profile.t()) :: [Listing.t()]
  def listings([], _profile), do: []

  def listings(album_ids, profile) do
    tracks = Shelf.tracks(album_ids)
    described = Shelf.described(tracks)
    by_album = Enum.group_by(tracks, & &1.album_id, &described[&1.id])
    works = Billing.works(album_ids)
    artists = Billing.of_albums(album_ids, profile)
    names = Shelf.names(album_ids, profile)
    created = Shelf.created(album_ids)

    Enum.map(album_ids, fn id ->
      %Listing{
        id: id,
        work_id: works[id],
        name: names[id],
        artists: artists[id],
        created: created[id]
      }
      |> counted(Map.get(by_album, id, []))
    end)
  end

  @doc """
  An album already read with its songs, as a list shows it.
  """
  @spec listing(Album.t()) :: Listing.t()
  def listing(%Album{songs: songs} = album) do
    described =
      Enum.map(songs, &%{genres: genres(&1), year: year(&1), duration_s: &1.duration_s})

    %Listing{
      id: album.id,
      work_id: album.work_id,
      name: album.name,
      artists: album.artists,
      created: album.created
    }
    |> counted(described)
  end

  defp counted(%Listing{} = listing, described) do
    first = List.first(described)

    %{
      listing
      | song_count: length(described),
        duration_s: described |> Enum.map(&(&1.duration_s || 0)) |> Enum.sum(),
        year: first && first.year,
        genres: described |> Enum.flat_map(& &1.genres) |> Enum.uniq()
    }
  end

  @doc """
  Albums with their songs, for identifiers already known to be live albums.
  """
  @spec albums([Ecto.UUID.t()], Profile.t()) :: [Album.t()]
  def albums([], _profile), do: []

  def albums(album_ids, profile) do
    tracks = Shelf.tracks(album_ids)
    found = gathered(album_ids, tracks, Billing.of(album_ids, tracks, profile), profile)

    songs_by_album = tracks |> Enum.map(&song_of(&1, found)) |> Enum.group_by(& &1.album_id)

    Enum.map(album_ids, &album_of(&1, Map.get(songs_by_album, &1, []), found))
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
      {song, _album} ->
        song

      nil ->
        alone = %{id: track_id, album_id: nil, disc: nil, position: nil}
        song_of(alone, gathered([], [alone], Billing.of([], [alone], profile), profile))
    end
  end

  # Everything a song or an album is drawn from, for the albums and tracks named, in a
  # bounded number of queries however many there are.
  defp gathered(album_ids, tracks, billing, profile) do
    track_ids = Enum.map(tracks, & &1.id)
    items = Shelf.items(album_ids ++ track_ids)
    assets = assets_of(Map.values(items))
    masters = for {{_item, :normalized}, asset} <- assets, do: asset.id
    nomens = nomens(album_ids ++ track_ids ++ masters, profile)

    %{
      billing: billing,
      items: items,
      assets: assets,
      probes: probes_of(album_ids ++ track_ids, items, assets),
      names: Map.new(nomens, fn {id, nomen} -> {id, nomen.nomen_string} end),
      nomens: nomens,
      created: Shelf.created(album_ids ++ track_ids),
      extents: Shelf.extents(track_ids),
      tempos: Annotations.current_by_tool(track_ids, "measurements", "tempo_bpm")
    }
  end

  defp song_of(%{id: track_id, album_id: album_id} = track, found) do
    item = found.items[track_id]
    master = item && found.assets[{item, :normalized}]
    extent = found.extents[track_id]
    probe = found.probes[track_id] || (extent && found.probes[album_id])

    %Song{
      id: track_id,
      work_id: found.billing.works[track_id],
      album_id: album_id,
      title: found.names[track_id],
      disc: track.disc,
      track: track.position,
      artists: found.billing.songs[track_id],
      digital_item_id: item,
      master: master,
      original: item && found.assets[{item, :acquired}],
      suffix: suffix(master, found.names),
      extent: extent,
      probe: probe,
      tags: Streams.tags(probe),
      created: found.created[track_id],
      duration_s: Shelf.duration_s(extent, found.probes[track_id]),
      bpm: measure(found.tempos[track_id], "tempo_bpm"),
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

  defp album_of(album_id, songs, found) do
    item = found.items[album_id]

    %Album{
      id: album_id,
      work_id: found.billing.works[album_id],
      name: found.names[album_id],
      artists: found.billing.albums[album_id],
      songs: songs,
      created: found.created[album_id],
      original: item && found.assets[{item, :acquired}],
      probe: found.probes[album_id]
    }
  end

  defp assets_of(digital_item_ids) do
    Map.new(
      Repo.all(
        from [a, r] in Shelf.assets(digital_item_ids, [:normalized, :acquired]),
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

  defp nomens(res_ids, profile) do
    res_ids
    |> Enum.uniq()
    |> Resolution.resolve_many(profile)
  end

  defp suffix(nil, _names), do: nil

  defp suffix(asset, names) do
    case Path.extname(names[asset.id] || "") do
      "." <> extension -> String.downcase(extension)
      "" -> nil
    end
  end

  # --- What a song's probe says ----------------------------------------------

  @doc """
  The genres a song's probe names, in order.
  """
  @spec genres(Song.t()) :: [String.t()]
  def genres(%Song{tags: tags}), do: Shelf.genres(tags)

  @doc """
  The year a song's probe names, where it names one.
  """
  @spec year(Song.t()) :: pos_integer() | nil
  def year(%Song{tags: tags}), do: Shelf.year(tags)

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
  def tag(%Song{tags: tags}, keys), do: Streams.first(tags, keys)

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
  Every album artist, with the identifiers of the albums credited to it, by name.
  """
  @spec artists(Profile.t()) :: [{Artist.t(), [Ecto.UUID.t()]}]
  def artists(profile) do
    album_ids = Shelf.album_ids()
    Billing.artists(album_ids, Billing.of_albums(album_ids, profile))
  end

  @doc """
  One artist, with the identifiers of its albums, or nil where the identifier names none.
  """
  @spec artist(Ecto.UUID.t(), Profile.t()) :: {Artist.t(), [Ecto.UUID.t()]} | nil
  def artist(id, profile), do: [id] |> artists_among(profile) |> List.first()

  @doc """
  The artists among the res given, in the order given, each with the identifiers of its
  albums: those credited to it or, for an artist credited on songs alone, those holding
  its songs.
  """
  @spec artists_among([Ecto.UUID.t()], Profile.t()) :: [{Artist.t(), [Ecto.UUID.t()]}]
  def artists_among(ids, profile) do
    with_albums = profile |> artists() |> Map.new(&by_artist/1)

    {tracks, by_song} =
      ids |> Enum.reject(&is_map_key(with_albums, &1)) |> Billing.songs_by(profile)

    performers = tracks |> Billing.performers(by_song) |> Map.new(&by_artist/1)

    for id <- ids, found = with_albums[id] || performers[id], do: found
  end

  defp by_artist({%Artist{id: id}, _album_ids} = entry), do: {id, entry}

  @doc """
  The live tracks of the songs by any of the artists given, each on the album minted
  first of those it is on.
  """
  @spec tracks_by([Ecto.UUID.t()], Profile.t()) :: [Shelf.track()]
  def tracks_by(artist_ids, profile) do
    {tracks, _by_song} = Billing.songs_by(artist_ids, profile)
    Enum.uniq_by(tracks, & &1.id)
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
