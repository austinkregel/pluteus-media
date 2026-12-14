defmodule PluteusWeb.Subsonic.Lists do
  @moduledoc """
  The list and search endpoints of spec-07 §6.3.

  Every list that orders by consumption — `highest`, `frequent`, `recent`,
  `starred`, `getStarred`, `getTopSongs`, `getNowPlaying` — reads only the requesting
  principal's own stars, ratings, plays and sessions (§6.5). No list is
  ordered or counted by anyone else's.

  Search matches every name a res carries, not only the one it is shown
  under (spec-01 §7.4); an empty query, as clients send to list everything,
  matches all.
  """

  alias Pluteus.Consumption
  alias Pluteus.Consumption.NowPlaying
  alias Pluteus.Events
  alias Pluteus.Music
  alias Pluteus.Music.Billing
  alias Pluteus.Music.Listing
  alias Pluteus.Music.Shelf
  alias Pluteus.Principals
  alias PluteusWeb.Subsonic.Request
  alias PluteusWeb.Subsonic.Response
  alias PluteusWeb.Subsonic.Shape

  @folder "1"
  @played "played"

  @endpoints ~w(getAlbumList getAlbumList2 getRandomSongs getSongsByGenre getTopSongs
                getNowPlaying getStarred getStarred2 search2 search3)

  @behaviour PluteusWeb.Subsonic.Surface

  # These order by the requesting principal's own consumption — highest, frequent,
  # recent, starred — or report their own sessions, so they need it granted as well
  # as the catalog. `getAlbumList` is classified by that widest reading rather than
  # by its `type` parameter, since making the answer depend on a parameter would
  # make authorization depend on validation order.
  @consumption ~w(getAlbumList getAlbumList2 getTopSongs getNowPlaying getStarred getStarred2)

  @impl true
  @spec endpoints() :: [String.t()]
  def endpoints, do: @endpoints

  @impl true
  @spec operations(String.t()) :: [atom()]
  def operations(endpoint) when endpoint in @consumption, do: [:read_catalog, :own_consumption]

  def operations(endpoint) when endpoint in @endpoints, do: [:read_catalog]

  @impl true
  @spec handle(String.t(), Plug.Conn.t()) :: Plug.Conn.t()
  def handle(endpoint, conn) do
    case answer(endpoint, conn) do
      {:ok, key, body} -> Response.ok(conn, key, body)
      {:error, code, message} -> Response.error(conn, code, message)
    end
  end

  # --- Album lists --------------------------------------------------------------

  defp answer(endpoint, conn) when endpoint in ["getAlbumList", "getAlbumList2"] do
    with {:ok, type} <- Request.required(conn, "type"),
         {:ok, size} <- Request.integer(conn, "size", 10, 0..500),
         {:ok, offset} <- Request.integer(conn, "offset", 0, 0..1_000_000),
         :ok <- folder(conn),
         {:ok, album_ids} <- album_list(type, conn) do
      page = album_ids |> Enum.drop(offset) |> Enum.take(size)
      shown = Music.listings(page, Request.profile(conn))
      context = Shape.context(conn, page)

      case endpoint do
        "getAlbumList" ->
          {:ok, "albumList", %{"album" => Enum.map(shown, &shape_album(&1, :child, context))}}

        "getAlbumList2" ->
          {:ok, "albumList2", %{"album" => Enum.map(shown, &shape_album(&1, :id3, context))}}
      end
    end
  end

  defp answer("getRandomSongs", conn) do
    with {:ok, size} <- Request.integer(conn, "size", 10, 0..500),
         {:ok, from_year} <- Request.integer(conn, "fromYear", nil, 0..9999),
         {:ok, to_year} <- Request.integer(conn, "toYear", nil, 0..9999),
         :ok <- folder(conn) do
      tracks =
        Shelf.album_ids()
        |> Shelf.tracks()
        |> tagged(Request.optional(conn, "genre"), from_year, to_year)
        |> Enum.shuffle()
        |> Enum.take(size)

      {:ok, "randomSongs", %{"song" => shape_songs(conn, tracks)}}
    end
  end

  defp answer("getSongsByGenre", conn) do
    with {:ok, genre} <- Request.required(conn, "genre"),
         {:ok, count} <- Request.integer(conn, "count", 10, 0..500),
         {:ok, offset} <- Request.integer(conn, "offset", 0, 0..1_000_000),
         :ok <- folder(conn) do
      tracks =
        Shelf.album_ids()
        |> Shelf.tracks()
        |> tagged(genre, nil, nil)
        |> Enum.drop(offset)
        |> Enum.take(count)

      {:ok, "songsByGenre", %{"song" => shape_songs(conn, tracks)}}
    end
  end

  # The artist's songs the principal has played, the most played first and, of those played
  # as often, the one played last. `id` takes the place of `artist` where both are given. A
  # name is every artist's that carries it.
  defp answer("getTopSongs", conn) do
    with {:ok, count} <- Request.integer(conn, "count", 50, 0..500),
         {:ok, artist_ids} <- named_artists(conn) do
      tracks = Music.tracks_by(artist_ids, Request.profile(conn))
      plays = Events.plays(conn.assigns.principal.id, Enum.map(tracks, & &1.id), @played)

      top =
        tracks
        |> Enum.filter(&Map.has_key?(plays, &1.id))
        |> Enum.sort_by(fn %{id: id} ->
          {times, last} = plays[id]
          {-times, -DateTime.to_unix(last, :microsecond), id}
        end)
        |> Enum.take(count)

      {:ok, "topSongs", %{"song" => shape_songs(conn, top)}}
    end
  end

  defp answer("getNowPlaying", conn) do
    principal_id = conn.assigns.principal.id
    playing = Consumption.now_playing(principal_id)
    songs = songs_by_id(conn, Enum.map(playing, & &1.res_id))
    context = Shape.context(conn, Map.keys(songs))
    devices = Map.new(Principals.devices_of(principal_id), &{&1.id, &1})
    now = DateTime.utc_now()

    entries =
      for session <- playing,
          {song, album} <- List.wrap(songs[session.res_id]),
          duration_ms <- [song.duration_s && song.duration_s * 1000],
          not NowPlaying.over?(session, now, duration_ms) do
        song
        |> Shape.song(album, context)
        |> Map.merge(%{
          "username" => conn.assigns.principal.username,
          "minutesAgo" => div(DateTime.diff(now, session.updated_at), 60),
          "playerId" => devices[session.device_id].player_number,
          "playerName" => devices[session.device_id].label,
          "state" => session.state && Atom.to_string(session.state),
          "positionMs" => NowPlaying.position_ms(session, now, duration_ms),
          "playbackRate" => session.playback_rate
        })
      end

    {:ok, "nowPlaying", %{"entry" => entries}}
  end

  defp answer(endpoint, conn) when endpoint in ["getStarred", "getStarred2"] do
    starred = Enum.map(Consumption.starred(conn.assigns.principal.id), & &1.res_id)
    profile = Request.profile(conn)
    context = Shape.context(conn, starred)

    found = %{
      artists: Music.artists_among(starred, profile),
      albums: Music.listings(live_in_order(starred), profile),
      songs: Music.songs(starred, profile)
    }

    case endpoint do
      "getStarred" -> {:ok, "starred", shape_found(found, :child, context)}
      "getStarred2" -> {:ok, "starred2", shape_found(found, :id3, context)}
    end
  end

  # --- Search -------------------------------------------------------------------

  defp answer(endpoint, conn) when endpoint in ["search2", "search3"] do
    with {:ok, artist_count} <- Request.integer(conn, "artistCount", 20, 0..500),
         {:ok, artist_offset} <- Request.integer(conn, "artistOffset", 0, 0..1_000_000),
         {:ok, album_count} <- Request.integer(conn, "albumCount", 20, 0..500),
         {:ok, album_offset} <- Request.integer(conn, "albumOffset", 0, 0..1_000_000),
         {:ok, song_count} <- Request.integer(conn, "songCount", 20, 0..500),
         {:ok, song_offset} <- Request.integer(conn, "songOffset", 0, 0..1_000_000),
         :ok <- folder(conn) do
      query =
        conn |> Request.optional("query") |> Kernel.||("") |> String.trim("\"") |> String.trim()

      profile = Request.profile(conn)
      {album_ids, tracks, artists} = matching(query, profile)

      album_ids = album_ids |> Enum.drop(album_offset) |> Enum.take(album_count)
      tracks = tracks |> Enum.drop(song_offset) |> Enum.take(song_count)
      artists = artists |> Enum.drop(artist_offset) |> Enum.take(artist_count)

      context =
        Shape.context(
          conn,
          album_ids ++
            Enum.map(tracks, & &1.id) ++ for({artist, _album_ids} <- artists, do: artist.id)
        )

      found = %{
        artists: artists,
        albums: Music.listings(album_ids, profile),
        songs: Music.on_albums(tracks, profile)
      }

      case endpoint do
        "search2" -> {:ok, "searchResult2", shape_found(found, :child, context)}
        "search3" -> {:ok, "searchResult3", shape_found(found, :id3, context)}
      end
    end
  end

  # The albums, songs and artists matching, the artists by name: those albums are by, and
  # those credited on songs alone with the albums holding them.
  defp matching(query, profile) do
    album_ids = Shelf.album_ids()
    tracks = Shelf.tracks(album_ids)
    %{albums: by_album, songs: by_song} = Billing.of(album_ids, tracks, profile)

    artists =
      (Billing.artists(album_ids, by_album) ++ Billing.performers(tracks, by_song))
      |> Enum.uniq_by(fn {artist, _album_ids} -> artist.id end)
      |> Enum.sort_by(fn {artist, _album_ids} -> {String.downcase(artist.name), artist.id} end)

    matching(query, {album_ids, tracks, artists}, by_album, by_song)
  end

  defp matching("", everything, _by_album, _by_song), do: everything

  defp matching(query, {album_ids, tracks, artists}, by_album, by_song) do
    credited = [by_album, by_song] |> Enum.flat_map(&Map.values/1) |> Enum.concat() |> Enum.uniq()

    named =
      Music.named_containing(
        album_ids ++ Enum.map(tracks, & &1.id) ++ Enum.map(credited, & &1.id),
        query
      )

    matched =
      for artist <- credited, artist_matches?(artist, named, query), into: named, do: artist.id

    by_match? = fn artists -> Enum.any?(artists, &(&1.id in matched)) end

    # A person searching for a band means its records, not only whatever happens
    # to carry the band's name in its own title.
    {Enum.filter(album_ids, &(&1 in matched or by_match?.(by_album[&1]))),
     Enum.filter(
       tracks,
       &(&1.id in matched or by_match?.(by_song[&1.id]) or by_match?.(by_album[&1.album_id]))
     ), Enum.filter(artists, fn {artist, _album_ids} -> artist.id in matched end)}
  end

  # An artist matches by any name it carries, and by the name the credit
  # states, which is what a release says however the artist is catalogued.
  defp artist_matches?(%{id: id, name: name}, named, query) do
    id in named or String.contains?(String.downcase(name), String.downcase(query))
  end

  # --- The album lists' orders --------------------------------------------------

  # Each answers with the identifiers of every album listed, in the list's order.

  defp album_list("random", _conn), do: {:ok, Enum.shuffle(Shelf.album_ids())}

  defp album_list("newest", _conn) do
    album_ids = Shelf.album_ids()
    created = Shelf.created(album_ids)

    {:ok, Enum.sort_by(album_ids, &{DateTime.to_unix(created[&1], :microsecond), &1}, :desc)}
  end

  defp album_list("alphabeticalByName", conn) do
    album_ids = Shelf.album_ids()
    names = Shelf.names(album_ids, Request.profile(conn))

    {:ok, Enum.sort_by(album_ids, &{String.downcase(names[&1]), &1})}
  end

  defp album_list("alphabeticalByArtist", conn) do
    profile = Request.profile(conn)
    album_ids = Shelf.album_ids()
    names = Shelf.names(album_ids, profile)
    by_album = Billing.of_albums(album_ids, profile)
    artist = fn album_id -> Enum.map_join(by_album[album_id], ", ", & &1.name) end

    {:ok,
     Enum.sort_by(album_ids, &{String.downcase(artist.(&1)), String.downcase(names[&1]), &1})}
  end

  defp album_list("starred", conn) do
    {:ok,
     conn.assigns.principal.id
     |> Consumption.starred()
     |> Enum.map(& &1.res_id)
     |> live_in_order()}
  end

  defp album_list("highest", conn) do
    album_ids = Shelf.album_ids()
    ratings = Consumption.ratings(conn.assigns.principal.id, album_ids)

    {:ok,
     album_ids
     |> Enum.filter(&Map.has_key?(ratings, &1))
     |> Enum.sort_by(&{-ratings[&1], &1})}
  end

  defp album_list("frequent", conn) do
    {:ok, played_albums(conn, fn plays -> plays |> Enum.map(&elem(&1, 0)) |> Enum.sum() end)}
  end

  defp album_list("recent", conn) do
    {:ok,
     played_albums(conn, fn plays ->
       plays |> Enum.map(fn {_count, at} -> DateTime.to_unix(at, :microsecond) end) |> Enum.max()
     end)}
  end

  # An album's year is its first track's.
  defp album_list("byYear", conn) do
    with {:ok, from_year} <- required_integer(conn, "fromYear"),
         {:ok, to_year} <- required_integer(conn, "toYear") do
      first = Shelf.album_ids() |> Shelf.tracks() |> Enum.uniq_by(& &1.album_id)
      described = Shelf.described(first)

      album_ids =
        for %{id: id, album_id: album_id} <- first,
            year = described[id].year,
            within?(year, min(from_year, to_year), max(from_year, to_year)),
            do: {year, album_id}

      album_ids = album_ids |> Enum.sort() |> Enum.map(&elem(&1, 1))

      {:ok, if(from_year > to_year, do: Enum.reverse(album_ids), else: album_ids)}
    end
  end

  defp album_list("byGenre", conn) do
    with {:ok, genre} <- Request.required(conn, "genre") do
      {:ok,
       Shelf.album_ids()
       |> Shelf.tracks()
       |> tagged(genre, nil, nil)
       |> Enum.map(& &1.album_id)
       |> Enum.uniq()}
    end
  end

  defp album_list(type, _conn), do: {:error, 0, "Unknown album list type: #{type}"}

  # The albums the principal has played songs of, the highest by `rank` first: `rank` is
  # given how often and when last it played each of the album's songs that it played.
  defp played_albums(conn, rank) do
    tracks = Shelf.tracks(Shelf.album_ids())
    plays = Events.plays(conn.assigns.principal.id, Enum.map(tracks, & &1.id), @played)

    tracks
    |> Enum.filter(&Map.has_key?(plays, &1.id))
    |> Enum.group_by(& &1.album_id, &plays[&1.id])
    |> Enum.sort_by(fn {album_id, played} -> {-rank.(played), album_id} end)
    |> Enum.map(&elem(&1, 0))
  end

  # --- Common -------------------------------------------------------------------

  defp named_artists(conn) do
    case Request.optional(conn, "id") do
      nil ->
        with {:ok, name} <- Request.required(conn, "artist"), do: {:ok, Billing.called(name)}

      id ->
        artist_of_id(conn, id)
    end
  end

  defp artist_of_id(conn, id) do
    with {:ok, uuid} <- Request.uuid(id) do
      if Music.artist(uuid, Request.profile(conn)),
        do: {:ok, [uuid]},
        else: Request.not_found(id)
    end
  end

  # The live albums among the res given, in the order given.
  defp live_in_order(res_ids) do
    live = res_ids |> Shelf.albums_among() |> MapSet.new()
    Enum.filter(res_ids, &(&1 in live))
  end

  # The tracks whose files name the genre and a year in the range, each where it is asked
  # for.
  defp tagged(tracks, nil, nil, nil), do: tracks

  defp tagged(tracks, genre, from_year, to_year) do
    described = Shelf.described(tracks)

    Enum.filter(tracks, fn %{id: id} ->
      (is_nil(genre) or genre in described[id].genres) and
        within?(described[id].year, from_year, to_year)
    end)
  end

  defp songs_by_id(conn, song_ids) do
    song_ids
    |> Music.songs(Request.profile(conn))
    |> Map.new(fn {song, album} -> {song.id, {song, album}} end)
  end

  defp shape_songs(conn, tracks) do
    context = Shape.context(conn, Enum.map(tracks, & &1.id))

    tracks
    |> Music.on_albums(Request.profile(conn))
    |> Enum.map(fn {song, album} -> Shape.song(song, album, context) end)
  end

  # Artists, albums and songs together, the albums as directory entries or as ID3 albums.
  defp shape_found(%{artists: artists, albums: albums, songs: songs}, albums_as, context) do
    %{
      "artist" => Enum.map(artists, fn {artist, ids} -> Shape.artist(artist, ids, context) end),
      "album" => Enum.map(albums, &shape_album(&1, albums_as, context)),
      "song" => Enum.map(songs, fn {song, album} -> Shape.song(song, album, context) end)
    }
  end

  defp shape_album(%Listing{artists: artists} = album, :child, context),
    do: Shape.album_child(album, List.first(for artist <- artists, do: artist.id), context)

  defp shape_album(%Listing{} = album, :id3, context), do: Shape.album(album, context)

  defp folder(conn) do
    case Request.optional(conn, "musicFolderId") do
      nil -> :ok
      @folder -> :ok
      other -> Request.not_found(other)
    end
  end

  defp required_integer(conn, key) do
    case Request.integer(conn, key, nil, 0..9999) do
      {:ok, nil} -> Request.missing(key)
      other -> other
    end
  end

  defp within?(_year, nil, nil), do: true
  defp within?(nil, _from, _to), do: false
  defp within?(year, from, to), do: (is_nil(from) or year >= from) and (is_nil(to) or year <= to)
end
