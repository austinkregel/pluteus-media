defmodule PluteusWeb.Subsonic.Own do
  @moduledoc "The requesting principal's own data on the OpenSubsonic surface."

  alias Pluteus.Authorization
  alias Pluteus.Consumption
  alias Pluteus.Music
  alias Pluteus.Music.Shelf
  alias Pluteus.Principals
  alias PluteusWeb.Subsonic.Request
  alias PluteusWeb.Subsonic.Response
  alias PluteusWeb.Subsonic.Shape

  @endpoints ~w(star unstar setRating scrobble reportPlayback getPlaylists getPlaylist
                createPlaylist updatePlaylist deletePlaylist getPlayQueue savePlayQueue
                getPlayQueueByIndex savePlayQueueByIndex getBookmarks createBookmark
                deleteBookmark getUser)

  @behaviour PluteusWeb.Subsonic.Surface

  @with_songs ~w(getPlaylist getPlayQueue getPlayQueueByIndex getBookmarks)

  @impl true
  @spec endpoints() :: [String.t()]
  def endpoints, do: @endpoints

  @impl true
  @spec operations(String.t()) :: [atom()]
  def operations("getUser"), do: []

  def operations(endpoint) when endpoint in @with_songs, do: [:read_catalog, :own_consumption]

  def operations(endpoint) when endpoint in @endpoints, do: [:own_consumption]

  @impl true
  @spec handle(String.t(), Plug.Conn.t()) :: Plug.Conn.t()
  def handle(endpoint, conn) do
    case answer(endpoint, conn) do
      :ok -> Response.ok(conn, nil, %{})
      {:ok, key, body} -> Response.ok(conn, key, body)
      {:error, code, message} -> Response.error(conn, code, message)
    end
  end

  defp answer(endpoint, conn) when endpoint in ["star", "unstar"] do
    with {:ok, targets} <- star_targets(conn) do
      principal_id = principal_id(conn)

      Enum.each(targets, &mark(endpoint, principal_id, &1))
    end
  end

  defp answer("setRating", conn) do
    with {:ok, id} <- Request.required(conn, "id"),
         {:ok, rating} <- Request.integer(conn, "rating", nil, 0..5),
         {:ok, rating} <- present(rating, "rating"),
         {:ok, res_id} <- rateable(conn, id) do
      {:ok, _} = Consumption.rate(principal_id(conn), res_id, rating)
      :ok
    end
  end

  defp answer("scrobble", conn) do
    with {:ok, ids} <- Request.ids(conn, "id"),
         {:ok, ids} <- present(ids, "id"),
         {:ok, submission} <- Request.boolean(conn, "submission", true),
         {:ok, times} <- times(conn),
         :ok <- live_songs(ids) do
      device_id = conn.assigns.device.id

      ids
      |> Enum.with_index()
      |> Enum.each(fn {id, index} ->
        record_play(
          conn,
          device_id,
          submission,
          id,
          Enum.at(times, index) || DateTime.utc_now()
        )
      end)

      :ok
    end
  end

  defp answer("reportPlayback", conn) do
    with {:ok, id} <- Request.id(conn, "mediaId"),
         {:ok, "song"} <- Request.one_of(conn, "mediaType", ~w(song podcast)),
         {:ok, position} <- Request.integer(conn, "positionMs", nil, 0..9_223_372_036_854_775_807),
         {:ok, position} <- present(position, "positionMs"),
         {:ok, state} <- Request.one_of(conn, "state", ~w(starting playing paused stopped)),
         {:ok, rate} <- Request.positive(conn, "playbackRate", 1.0),
         {:ok, ignored} <- Request.boolean(conn, "ignoreScrobble", false),
         {:ok, duration_s} <- length_of(id) do
      Consumption.report_playback(principal_id(conn), conn.assigns.device.id, %{
        res_id: id,
        duration_ms: duration_s && duration_s * 1000,
        state: String.to_existing_atom(state),
        position_ms: position,
        playback_rate: rate,
        count: not ignored
      })
    else
      {:ok, "podcast"} -> Request.not_found(Request.optional(conn, "mediaId"))
      error -> error
    end
  end

  defp answer("getPlaylists", conn) do
    with :ok <- own_username(conn) do
      playlists = Consumption.playlists(principal_id(conn))
      songs = visible_songs(conn, Enum.flat_map(playlists, & &1.entries))

      {:ok, "playlists", %{"playlist" => Enum.map(playlists, &playlist(conn, &1, songs, false))}}
    end
  end

  defp answer("getPlaylist", conn) do
    with {:ok, playlist} <- own_playlist(conn, "id") do
      songs = visible_songs(conn, playlist.entries)
      {:ok, "playlist", playlist(conn, playlist, songs, true)}
    end
  end

  defp answer("createPlaylist", conn) do
    with {:ok, ids} <- Request.ids(conn, "songId"),
         :ok <- live_songs(ids) do
      result = write_playlist(conn, Request.optional(conn, "playlistId"), ids)

      with {:ok, playlist} <- result do
        {:ok, "playlist", playlist(conn, playlist, visible_songs(conn, playlist.entries), true)}
      end
    end
  end

  defp answer("updatePlaylist", conn) do
    with {:ok, playlist} <- own_playlist(conn, "playlistId"),
         {:ok, public} <- Request.boolean(conn, "public", false),
         :ok <- private(public),
         {:ok, append} <- Request.ids(conn, "songIdToAdd"),
         :ok <- live_songs(append),
         {:ok, remove} <- indexes(conn, "songIndexToRemove") do
      shown = shown_positions(playlist.entries)

      changes =
        %{
          append: append,
          remove: for(index <- remove, position = Enum.at(shown, index), position, do: position)
        }
        |> put_present(:name, Request.optional(conn, "name"))
        |> put_present(:comment, Request.optional(conn, "comment"))

      {:ok, _} = Consumption.update_playlist(principal_id(conn), playlist.id, changes)
      :ok
    end
  end

  defp answer("deletePlaylist", conn) do
    with {:ok, playlist} <- own_playlist(conn, "id") do
      :ok = Consumption.delete_playlist(principal_id(conn), playlist.id)
    end
  end

  defp answer("getPlayQueue", conn) do
    {:ok, "playQueue", queue(conn, fn visible_index, ids -> current_id(visible_index, ids) end)}
  end

  defp answer("getPlayQueueByIndex", conn) do
    {:ok, "playQueueByIndex",
     queue(conn, fn visible_index, ids ->
       {"currentIndex", visible_current(visible_index, ids)}
     end)}
  end

  defp answer("savePlayQueue", conn) do
    with {:ok, ids} <- Request.ids(conn, "id"),
         :ok <- live_songs(ids),
         {:ok, position} <- Request.integer(conn, "position", 0, 0..9_223_372_036_854_775_807),
         {:ok, current} <- current_index(conn, ids) do
      save_queue(conn, ids, current, position)
    end
  end

  defp answer("savePlayQueueByIndex", conn) do
    with {:ok, ids} <- Request.ids(conn, "id"),
         :ok <- live_songs(ids),
         {:ok, position} <- Request.integer(conn, "position", 0, 0..9_223_372_036_854_775_807),
         {:ok, current} <-
           Request.integer(conn, "currentIndex", nil, 0..max(length(ids) - 1, 0)) do
      save_queue(conn, ids, current, position)
    end
  end

  defp answer("getBookmarks", conn) do
    bookmarks = Consumption.bookmarks(principal_id(conn))
    songs = visible_songs(conn, bookmarks)
    context = Shape.context(conn, Map.keys(songs))

    {:ok, "bookmarks",
     %{
       "bookmark" =>
         for bookmark <- bookmarks, {song, album} <- List.wrap(songs[bookmark.res_id]) do
           %{
             "position" => bookmark.position,
             "username" => username(conn),
             "comment" => bookmark.comment,
             "created" => Shape.timestamp(bookmark.inserted_at),
             "changed" => Shape.timestamp(bookmark.updated_at),
             "entry" => Shape.song(song, album, context)
           }
         end
     }}
  end

  defp answer("createBookmark", conn) do
    with {:ok, id} <- Request.id(conn, "id"),
         {:ok, position} <- Request.integer(conn, "position", nil, 0..9_223_372_036_854_775_807),
         {:ok, position} <- present(position, "position"),
         :ok <- live_songs([id]) do
      {:ok, _} =
        Consumption.bookmark(
          principal_id(conn),
          id,
          conn.assigns.device.id,
          position,
          Request.optional(conn, "comment")
        )

      :ok
    end
  end

  defp answer("deleteBookmark", conn) do
    with {:ok, id} <- Request.id(conn, "id") do
      case Consumption.delete_bookmark(principal_id(conn), id) do
        :ok -> :ok
        {:error, :not_found} -> Request.not_found(id)
      end
    end
  end

  defp answer("getUser", conn) do
    with {:ok, username} <- Request.required(conn, "username"),
         :ok <- own(conn, username) do
      credential = conn.assigns.credential
      streams = Authorization.granted?(credential, :stream)
      own_consumption = Authorization.granted?(credential, :own_consumption)

      {:ok, "user",
       %{
         "username" => username(conn),
         "scrobblingEnabled" => own_consumption,
         "adminRole" => false,
         "settingsRole" => false,
         "downloadRole" => streams,
         "uploadRole" => false,
         "playlistRole" => own_consumption,
         "coverArtRole" => false,
         "commentRole" => false,
         "podcastRole" => false,
         "streamRole" => streams,
         "jukeboxRole" => false,
         "shareRole" => false,
         "videoConversionRole" => false,
         "folder" => [1]
       }}
    end
  end

  defp mark("star", principal_id, res_id), do: {:ok, _} = Consumption.star(principal_id, res_id)
  defp mark("unstar", principal_id, res_id), do: :ok = Consumption.unstar(principal_id, res_id)

  defp record_play(conn, device_id, true, song_id, at),
    do: {:ok, _} = Consumption.played(principal_id(conn), device_id, song_id, at)

  defp record_play(conn, device_id, false, song_id, at),
    do: :ok = Consumption.playing(principal_id(conn), device_id, song_id, at)

  defp write_playlist(conn, nil, ids) do
    with {:ok, name} <- Request.required(conn, "name"),
         do: Consumption.create_playlist(principal_id(conn), name, ids)
  end

  defp write_playlist(conn, _playlist_id, ids) do
    with {:ok, playlist} <- own_playlist(conn, "playlistId"),
         do: Consumption.update_playlist(principal_id(conn), playlist.id, %{songs: ids})
  end

  defp star_targets(conn) do
    profile = Request.profile(conn)

    targets =
      Enum.map(Request.all(conn, "id"), &song_or_album/1) ++
        Enum.map(Request.all(conn, "albumId"), &album/1) ++
        Enum.map(Request.all(conn, "artistId"), &artist(&1, profile))

    case Enum.find(targets, &match?({:error, _, _}, &1)) do
      nil when targets == [] -> Request.missing("id")
      nil -> {:ok, Enum.map(targets, fn {:ok, id} -> id end)}
      error -> error
    end
  end

  defp rateable(conn, id) do
    case song_or_album(id) do
      {:ok, res_id} -> {:ok, res_id}
      {:error, 70, _} -> artist(id, Request.profile(conn))
    end
  end

  defp song_or_album(id) do
    with {:ok, uuid} <- Request.uuid(id) do
      if Shelf.albums_among([uuid]) != [] or Shelf.placed([uuid]) != [],
        do: {:ok, uuid},
        else: Request.not_found(id)
    end
  end

  defp album(id) do
    with {:ok, uuid} <- Request.uuid(id) do
      if Shelf.albums_among([uuid]) == [], do: Request.not_found(id), else: {:ok, uuid}
    end
  end

  defp artist(id, profile) do
    with {:ok, uuid} <- Request.uuid(id) do
      if Music.artist(uuid, profile), do: {:ok, uuid}, else: Request.not_found(id)
    end
  end

  defp live_songs(ids) do
    live = live(ids)

    case Enum.find(ids, &(&1 not in live)) do
      nil -> :ok
      missing -> Request.not_found(missing)
    end
  end

  defp live(ids), do: ids |> Shelf.placed() |> MapSet.new(& &1.id)

  defp length_of(id) do
    case Shelf.placed([id]) do
      [] -> Request.not_found(id)
      [track | _others] -> {:ok, Shelf.described([track])[id].duration_s}
    end
  end

  defp visible_songs(conn, entries) do
    entries
    |> Enum.map(& &1.res_id)
    |> Enum.uniq()
    |> Music.songs(Request.profile(conn))
    |> Map.new(fn {song, album} -> {song.id, {song, album}} end)
  end

  defp shown_positions(entries) do
    live = entries |> Enum.map(& &1.res_id) |> live()
    for entry <- entries, entry.res_id in live, do: entry.position
  end

  defp own_playlist(conn, key) do
    with {:ok, id} <- Request.id(conn, key) do
      case Consumption.playlist(principal_id(conn), id) do
        nil -> Request.not_found(id)
        playlist -> {:ok, playlist}
      end
    end
  end

  defp playlist(conn, playlist, songs, entries?) do
    shown = for entry <- playlist.entries, pair = songs[entry.res_id], do: pair

    base = %{
      "id" => playlist.id,
      "name" => playlist.name,
      "comment" => playlist.comment,
      "owner" => username(conn),
      "public" => false,
      "songCount" => length(shown),
      "duration" =>
        shown |> Enum.map(fn {song, _album} -> song.duration_s || 0 end) |> Enum.sum(),
      "created" => Shape.timestamp(playlist.inserted_at),
      "changed" => Shape.timestamp(playlist.updated_at)
    }

    if entries? do
      context = Shape.context(conn, Enum.map(shown, fn {song, _album} -> song.id end))

      Map.put(
        base,
        "entry",
        Enum.map(shown, fn {song, album} -> Shape.song(song, album, context) end)
      )
    else
      base
    end
  end

  defp private(true),
    do: {:error, 50, "A playlist is its principal's own and cannot be made public"}

  defp private(false), do: :ok

  defp queue(conn, current) do
    case Consumption.play_queue(principal_id(conn)) do
      nil ->
        %{"entry" => []}

      queue ->
        songs = visible_songs(conn, queue.entries)
        shown = Enum.filter(queue.entries, &Map.has_key?(songs, &1.res_id))
        visible_index = Enum.find_index(shown, &(&1.position == queue.current_index))
        context = Shape.context(conn, Map.keys(songs))
        {key, value} = current.(visible_index, Enum.map(shown, & &1.res_id))

        %{
          key => value,
          "position" => queue.position_ms,
          "username" => username(conn),
          "changed" => Shape.timestamp(queue.updated_at),
          "changedBy" => device_label(conn, queue.changed_by_device_id),
          "entry" =>
            Enum.map(shown, fn entry ->
              {song, album} = songs[entry.res_id]
              Shape.song(song, album, context)
            end)
        }
    end
  end

  defp current_id(nil, []), do: {"current", nil}
  defp current_id(nil, [id | _rest]), do: {"current", id}
  defp current_id(index, ids), do: {"current", Enum.at(ids, index)}

  defp visible_current(nil, []), do: nil
  defp visible_current(nil, _ids), do: 0
  defp visible_current(index, _ids), do: index

  defp current_index(conn, ids) do
    case Request.optional(conn, "current") do
      nil ->
        {:ok, nil}

      current ->
        case Enum.find_index(ids, &(&1 == current)) do
          nil -> {:error, 0, "The current song #{current} is not in the queue"}
          index -> {:ok, index}
        end
    end
  end

  defp save_queue(conn, ids, current, position) do
    case Consumption.save_play_queue(
           principal_id(conn),
           Enum.map(ids, &%{res_id: &1, queued_from: nil}),
           current,
           position,
           conn.assigns.device.id
         ) do
      {:ok, _queue} -> :ok
      {:error, :current_outside_queue} -> {:error, 0, "The current index is outside the queue"}
    end
  end

  defp times(conn) do
    conn
    |> Request.all("time")
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      with {milliseconds, ""} <- Integer.parse(value),
           {:ok, at} <- DateTime.from_unix(milliseconds, :millisecond) do
        {:cont, {:ok, [at | acc]}}
      else
        _invalid -> {:halt, {:error, 0, "time must be milliseconds since the epoch"}}
      end
    end)
    |> case do
      {:ok, times} -> {:ok, Enum.reverse(times)}
      error -> error
    end
  end

  defp indexes(conn, key) do
    conn
    |> Request.all(key)
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      case Integer.parse(value) do
        {index, ""} when index >= 0 -> {:cont, {:ok, [index | acc]}}
        _invalid -> {:halt, {:error, 0, "#{key} must be whole numbers"}}
      end
    end)
  end

  defp own_username(conn) do
    case Request.optional(conn, "username") do
      nil -> :ok
      username -> own(conn, username)
    end
  end

  defp own(conn, asked) do
    if String.downcase(asked) == String.downcase(username(conn)),
      do: :ok,
      else: {:error, 50, "Only the requesting principal's own data is served"}
  end

  defp present(nil, key), do: Request.missing(key)
  defp present([], key), do: Request.missing(key)
  defp present(value, _key), do: {:ok, value}

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp principal_id(conn), do: conn.assigns.principal.id
  defp username(conn), do: conn.assigns.principal.username

  defp device_label(conn, device_id) do
    conn
    |> principal_id()
    |> Principals.devices_of()
    |> Enum.find(&(&1.id == device_id))
    |> Map.fetch!(:label)
  end
end
