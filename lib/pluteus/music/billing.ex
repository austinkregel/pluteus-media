defmodule Pluteus.Music.Billing do
  @moduledoc """
  Who albums and songs are credited to (spec-04 §6.4, spec-07 §6.4).

  A song is by those credited on its recording where any are, and otherwise by those
  credited on its work: a work gathers every performance of a song, a cover and a live
  take among them (spec-01 §6.4), so a recording's own credits come first.

  An album is by its album artists, and one credited to none is by its songs' artists.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Music.Artist
  alias Pluteus.Music.Shelf
  alias Pluteus.Repo

  @type t :: %{
          works: %{Ecto.UUID.t() => Ecto.UUID.t()},
          albums: %{Ecto.UUID.t() => [Artist.t()]},
          songs: %{Ecto.UUID.t() => [Artist.t()]}
        }

  @doc """
  Who the albums given and the tracks given are by, with the work each is of.

  `tracks` holds every track of each of the albums.
  """
  @spec of([Ecto.UUID.t()], [Shelf.track()], Profile.t()) :: t()
  def of(album_ids, tracks, profile) do
    %{albums: stated} = credited = credited(album_ids, Enum.map(tracks, & &1.id), profile)
    by_album = Enum.group_by(tracks, & &1.album_id, &credited.songs[&1.id])

    albums =
      Map.new(stated, fn
        {album_id, []} -> {album_id, by_album |> Map.get(album_id, []) |> together()}
        {album_id, artists} -> {album_id, artists}
      end)

    %{credited | albums: albums}
  end

  @doc """
  Who each of the albums given is by.
  """
  @spec of_albums([Ecto.UUID.t()], Profile.t()) :: %{Ecto.UUID.t() => [Artist.t()]}
  def of_albums(album_ids, profile) do
    %{albums: stated} = credited(album_ids, [], profile)
    unstated = Enum.filter(album_ids, &(stated[&1] == []))

    Map.merge(stated, of(unstated, Shelf.tracks(unstated), profile).albums)
  end

  @doc """
  Every artist the albums are by, each with the identifiers of its albums in the order
  given, by name.
  """
  @spec artists([Ecto.UUID.t()], %{Ecto.UUID.t() => [Artist.t()]}) ::
          [{Artist.t(), [Ecto.UUID.t()]}]
  def artists(album_ids, by_album) do
    album_ids
    |> Enum.flat_map(fn album_id -> Enum.map(by_album[album_id], &{&1, album_id}) end)
    |> Enum.group_by(&elem(&1, 0).id)
    |> Enum.map(fn {_id, [{artist, _album_id} | _] = pairs} ->
      {artist, Enum.map(pairs, &elem(&1, 1))}
    end)
    |> Enum.sort_by(fn {artist, _album_ids} -> {String.downcase(artist.name), artist.id} end)
  end

  @doc """
  Every artist the songs are by, each with the identifiers of the albums its songs are on
  in the order the tracks are given, by name.
  """
  @spec performers([Shelf.track()], %{Ecto.UUID.t() => [Artist.t()]}) ::
          [{Artist.t(), [Ecto.UUID.t()]}]
  def performers(tracks, by_song) do
    by_album = Enum.group_by(tracks, & &1.album_id, &by_song[&1.id])

    tracks
    |> Enum.map(& &1.album_id)
    |> Enum.uniq()
    |> artists(Map.new(by_album, fn {album_id, songs} -> {album_id, together(songs)} end))
  end

  @doc """
  The places on live albums of the songs by any of the agents given, ordered by song and
  then by album, with who each song is by.
  """
  @spec songs_by([Ecto.UUID.t()], Profile.t()) ::
          {[Shelf.track()], %{Ecto.UUID.t() => [Artist.t()]}}
  def songs_by(agent_ids, profile) do
    placed = agent_ids |> performing() |> Shelf.placed()
    %{songs: by_song} = of([], placed, profile)
    by_one? = fn track -> Enum.any?(by_song[track.id], &(&1.id in agent_ids)) end

    {Enum.filter(placed, by_one?), by_song}
  end

  # What embodies a work or a recording crediting one of the agents as its artist. A
  # recording with credits of its own may be by others than its work is.
  defp performing([]), do: []

  defp performing(agent_ids) do
    credited =
      Repo.all(
        from c in Credit.in_force(),
          where: c.role == :artist and c.agent_id in ^agent_ids,
          select: {c.work_id, c.expression_id}
      )

    works = for {work_id, nil} <- credited, do: work_id
    recordings = for {nil, expression_id} <- credited, do: expression_id

    Repo.all(
      from e in Embodiment,
        join: x in Expression,
        on: x.id == e.expression_id,
        where: not e.augmentation,
        where: x.work_id in ^works or x.id in ^recordings,
        distinct: true,
        select: e.manifestation_id
    )
  end

  @doc """
  The agents a credit in force names by the name given, or that carry it as any of their
  names, ignoring case.
  """
  @spec called(String.t()) :: [Ecto.UUID.t()]
  def called(name) do
    Repo.all(
      from c in Credit.in_force(),
        left_join: n in Nomen,
        on: n.res_id == c.agent_id,
        where: c.role in [:artist, :album_artist] and not is_nil(c.agent_id),
        where:
          fragment("lower(?) = lower(?)", c.name, ^name) or
            fragment("lower(?) = lower(?)", n.nomen_string, ^name),
        distinct: true,
        select: c.agent_id
    )
  end

  defp together(artists), do: artists |> Enum.concat() |> Enum.uniq_by(& &1.id)

  defp credited(album_ids, track_ids, profile) do
    works = works(album_ids ++ track_ids)
    recordings = recordings(track_ids)
    credits = in_force(Map.values(works), Map.values(recordings))
    agents = for {_key, list} <- credits, credit <- list, credit.agent_id, do: credit.agent_id
    names = Shelf.names(agents, profile)

    %{
      works: works,
      albums:
        Map.new(album_ids, &{&1, named(Map.get(credits, {works[&1], :album_artist}, []), names)}),
      songs:
        Map.new(track_ids, fn track_id ->
          performers =
            credits[{recordings[track_id], :artist}] || credits[{works[track_id], :artist}] || []

          {track_id, named(performers, names)}
        end)
    }
  end

  defp named(credits, names) do
    for(
      %Credit{agent_id: agent_id} = credit when not is_nil(agent_id) <- credits,
      do: %Artist{
        id: agent_id,
        name: names[agent_id] || credit.name,
        musicbrainz_id: credit.musicbrainz_id
      }
    )
    |> Enum.uniq_by(& &1.id)
  end

  @doc """
  The work each manifestation is of.
  """
  @spec works([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => Ecto.UUID.t()}
  def works(manifestation_ids) do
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

  defp recordings(track_ids) do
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

  defp in_force(work_ids, expression_ids) do
    Repo.all(
      from c in Credit.in_force(),
        where: c.work_id in ^work_ids or c.expression_id in ^expression_ids,
        order_by: c.position
    )
    |> Enum.group_by(&{&1.work_id || &1.expression_id, &1.role})
  end
end
