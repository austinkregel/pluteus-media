defmodule Pluteus.Findings.Recordings do
  @moduledoc "Damaged recordings by folder, how much of each plays, and playing them through again."

  import Ecto.Query

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Profile
  alias Pluteus.Findings
  alias Pluteus.Findings.Causes
  alias Pluteus.Findings.Group
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.PlayThrough
  alias Pluteus.Library
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Music
  alias Pluteus.Music.Billing
  alias Pluteus.Music.Shelf
  alias Pluteus.Playback
  alias Pluteus.Repo

  @kinds ~w(recording_cut_short recording_partly_unwritten recording_sound_misplaced)

  @causes %{"folder" => :folder, "library" => :library, "inbox" => :inbox, "unread" => :unread}

  @folders 20
  @rows 50
  @again 8
  @week 7
  @gap_bytes 65_536

  @typedoc "How many recordings are damaged, by kind, when the latest was found, and how many were never played."
  @type summary :: %{
          open: non_neg_integer(),
          latest_at: DateTime.t() | nil,
          unplayed: non_neg_integer(),
          kinds: %{String.t() => %{count: pos_integer(), folders: pos_integer()}}
        }

  @typedoc "The damaged recordings of one kind in a folder, and the least and most that plays of them."
  @type folder :: %{
          key: String.t(),
          cause: Group.cause(),
          value: String.t() | nil,
          library: String.t() | nil,
          count: pos_integer(),
          plays: {float(), float()} | nil,
          played_ms: {non_neg_integer(), non_neg_integer()}
        }

  @typedoc "Whether a recording's file is held, and as what."
  @type standing :: :held | :unplaced | :missing | :recycled | :gone

  @typedoc "Where in a file a part was never written."
  @type gap :: :start | :within | :end

  @typedoc "A damaged recording."
  @type row :: %{
          finding: Finding.t(),
          library: String.t() | nil,
          folder: String.t() | nil,
          file: String.t() | nil,
          work_id: Ecto.UUID.t() | nil,
          manifestation_id: Ecto.UUID.t() | nil,
          title: String.t() | nil,
          artists: [String.t()],
          album: String.t() | nil,
          played_ms: non_neg_integer(),
          stated_ms: non_neg_integer() | nil,
          sound_ms: non_neg_integer() | nil,
          gaps: [gap()],
          standing: standing(),
          playable?: boolean()
        }

  @typedoc "Recordings asked to be played through again: those waiting, and how those played this week went."
  @type played_again :: %{
          waiting: non_neg_integer(),
          whole: non_neg_integer(),
          damaged: non_neg_integer(),
          rows: [map()]
        }

  @doc "The kinds of finding playing a recording through makes."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "How many recordings are damaged, by kind, when the latest was found, and how many were never played."
  @spec summary() :: summary()
  def summary do
    counted =
      Repo.all(
        from c in subquery(Causes.of(@kinds, :open)),
          group_by: c.kind,
          select: {c.kind, count(c.id), count(c.key, :distinct), max(c.recorded_at)}
      )

    %{
      open: Enum.sum_by(counted, &elem(&1, 1)),
      latest_at: counted |> Enum.map(&elem(&1, 3)) |> Enum.max(DateTime, fn -> nil end),
      unplayed: Repo.aggregate(unplayed(), :count),
      kinds:
        Map.new(counted, fn {kind, count, folders, _latest} ->
          {kind, %{count: count, folders: folders}}
        end)
    }
  end

  @doc "The folders of one kind's damaged recordings, the one holding the least that plays first."
  @spec folders(String.t(), limit: pos_integer()) :: [folder()]
  def folders(kind, opts \\ []) when kind in @kinds do
    Repo.all(
      from p in subquery(played([kind])),
        group_by: [p.key, p.cause, p.value, p.root],
        order_by: [asc_nulls_last: min(p.plays), asc: min(p.played_ms), asc: p.key],
        limit: ^Keyword.get(opts, :limit, @folders),
        select: %{
          key: p.key,
          cause: p.cause,
          value: p.value,
          library: p.root,
          count: count(p.id),
          plays: {min(p.plays), max(p.plays)},
          played_ms: {min(p.played_ms), max(p.played_ms)}
        }
    )
    |> Enum.map(&folder/1)
  end

  defp folder(%{cause: cause, plays: plays} = counted) do
    %{
      counted
      | cause: Map.fetch!(@causes, cause),
        plays: if(plays != {nil, nil}, do: plays)
    }
  end

  @doc "The damaged recordings of each folder named by its kind and key, the least that plays first."
  @spec recordings([{String.t(), String.t()}], Profile.t(), limit: pos_integer()) ::
          %{{String.t(), String.t()} => [row()]}
  def recordings(folders, profile, opts \\ [])
  def recordings([], %Profile{}, _opts), do: %{}

  def recordings(folders, %Profile{} = profile, opts) do
    named = for {kind, key} when kind in @kinds <- folders, do: "#{kind}:#{key}"

    ranked =
      from p in subquery(played(@kinds)),
        where: fragment("? || ':' || ?", p.kind, p.key) in ^named,
        windows: [
          folder: [
            partition_by: [p.kind, p.key],
            order_by: [asc_nulls_last: p.plays, asc: p.played_ms, asc: p.place, asc: p.id]
          ]
        ],
        select: %{id: p.id, kind: p.kind, key: p.key, rank: over(row_number(), :folder)}

    found =
      Repo.all(
        from r in subquery(ranked),
          join: f in Finding,
          on: f.id == r.id,
          left_join: a in Acquisition,
          on: a.id == f.acquisition_id,
          where: r.rank <= ^Keyword.get(opts, :limit, @rows),
          order_by: r.rank,
          select: %{folder: {r.kind, r.key}, finding: f, file: a}
      )

    known = known(Enum.map(found, & &1.file), profile)

    Enum.group_by(found, & &1.folder, &row(&1, known))
  end

  @doc "Asks for the recordings of each target to be played through again, and counts those that cannot be."
  @spec play_again([Findings.target()], Ecto.UUID.t()) :: %{
          asked: non_neg_integer(),
          left: non_neg_integer()
        }
  def play_again(targets, principal_id) do
    beyond = Repo.all(out_of_reach())

    asked =
      Enum.sum_by(targets, &Findings.try_again(&1, principal_id, except: beyond))

    %{asked: asked, left: left(targets, MapSet.new(beyond))}
  end

  defp left(targets, beyond) do
    if MapSet.size(beyond) == 0,
      do: 0,
      else: targets |> Enum.flat_map(&Findings.ids/1) |> Enum.count(&MapSet.member?(beyond, &1))
  end

  defp out_of_reach do
    from f in Finding.in_state(Finding, :open),
      left_join: a in subquery(at_hand()),
      on: a.id == f.acquisition_id,
      where: f.kind in @kinds,
      where: is_nil(a.id) or a.id in subquery(recycled()) or a.id in subquery(purged()),
      select: f.id
  end

  @doc "The recordings asked to be played through again: those waiting, and how those played this week went."
  @spec played_again(Profile.t(), limit: pos_integer(), now: DateTime.t()) :: played_again()
  def played_again(%Profile{} = profile, opts \\ []) do
    limit = Keyword.get(opts, :limit, @again)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    asked = told(DateTime.add(now, -@week, :day))

    counts =
      Map.new(
        Repo.all(from t in subquery(asked), group_by: t.outcome, select: {t.outcome, count(t.id)})
      )

    found =
      Repo.all(
        from t in subquery(asked),
          join: a in Acquisition,
          on: a.id == t.id,
          order_by: [
            desc: t.outcome == "waiting",
            desc: t.outcome == "damaged",
            desc: t.asked_at,
            asc: t.id
          ],
          limit: ^limit,
          select: %{outcome: t.outcome, asked_at: t.asked_at, file: a}
      )

    known = known(Enum.map(found, & &1.file), profile)

    %{
      waiting: Map.get(counts, "waiting", 0),
      whole: Map.get(counts, "whole", 0),
      damaged: Map.get(counts, "damaged", 0),
      rows: Enum.map(found, &again(&1, known))
    }
  end

  defp again(%{outcome: outcome, asked_at: asked_at, file: file}, known) do
    file
    |> held(known)
    |> Map.merge(%{
      id: file.id,
      outcome: outcome(outcome),
      asked_at: asked_at,
      played_ms: file.decoded_ms
    })
  end

  defp outcome("waiting"), do: :waiting
  defp outcome("whole"), do: :whole
  defp outcome("damaged"), do: :damaged

  defp told(since) do
    asked =
      from f in Finding,
        where: f.kind in @kinds and not is_nil(f.cleared_at),
        distinct: f.acquisition_id,
        order_by: [asc: f.acquisition_id, desc: f.cleared_at],
        select: %{
          file: f.acquisition_id,
          asked_at: f.cleared_at,
          played_ms: type(fragment("(? ->> 'decoded_ms')::bigint", f.detail), :integer)
        }

    standing =
      from a in subquery(at_hand()),
        join: q in subquery(asked),
        on: q.file == a.id,
        left_join: f in Finding,
        on: f.acquisition_id == a.id and f.kind in @kinds and is_nil(f.cleared_at),
        where: a.id not in subquery(recycled()) and a.id not in subquery(purged()),
        where: is_nil(a.decoded_ms) or q.asked_at > ^since,
        distinct: a.id,
        select: %{
          id: a.id,
          asked_at: q.asked_at,
          outcome:
            fragment(
              "CASE WHEN ? IS NULL THEN 'waiting' WHEN ? IS NOT NULL THEN 'damaged' WHEN ? > ? THEN 'whole' END",
              a.decoded_ms,
              f.id,
              a.decoded_ms,
              q.played_ms
            )
        }

    from t in subquery(standing), where: not is_nil(t.outcome)
  end

  defp at_hand, do: Library.roots() |> Enum.map(& &1.name) |> PlayThrough.at_hand()

  defp unplayed do
    asked =
      from f in Finding,
        where: f.kind in @kinds and not is_nil(f.acquisition_id),
        select: f.acquisition_id

    from a in at_hand(),
      where: is_nil(a.decoded_ms) and a.id not in subquery(asked),
      where: a.id not in subquery(recycled()) and a.id not in subquery(purged())
  end

  defp recycled, do: from(b in RecycledRes, select: b.res_id)
  defp purged, do: from(t in Tombstone, select: t.res_id)

  defp played(kinds) do
    from c in subquery(Causes.of(kinds, :open)),
      join: f in Finding,
      on: f.id == c.id,
      select: %{
        id: c.id,
        kind: c.kind,
        key: c.key,
        cause: c.cause,
        value: c.value,
        root: c.root,
        place: c.place,
        played_ms: type(fragment("(? ->> 'decoded_ms')::bigint", f.detail), :integer),
        plays:
          type(
            fragment(
              "(? ->> 'decoded_ms')::float / nullif((? ->> 'stated_ms')::float, 0)",
              f.detail,
              f.detail
            ),
            :float
          )
      }
  end

  defp known(files, profile) do
    files = Enum.reject(files, &is_nil/1)
    ids = Enum.map(files, & &1.id)
    items = for %{digital_item_id: item} when item != nil <- files, uniq: true, do: item

    held =
      Map.new(
        Repo.all(from d in DigitalItem, where: d.id in ^items, select: {d.id, d.manifestation_id})
      )

    tracks = held |> Map.values() |> Enum.uniq()
    places = Music.places(tracks, profile)
    albums = for {_track, %{album: %{id: album}}} <- places, uniq: true, do: album
    placed = for track <- tracks, do: %{id: track, album_id: album_of(places, track)}

    %{
      items: held,
      places: places,
      works: Catalog.works_of_many(tracks),
      names: Shelf.names(tracks, profile),
      billing: Billing.of(albums, placed, profile),
      playables: Playback.for_manifestations(tracks),
      recycled: among(RecycledRes, ids),
      purged: among(Tombstone, ids)
    }
  end

  defp album_of(places, track) do
    with %{album: %{id: album}} <- places[track], do: album
  end

  defp among(marked, ids) do
    MapSet.new(Repo.all(from m in marked, where: m.res_id in ^ids, select: m.res_id))
  end

  defp row(%{finding: %Finding{detail: detail} = finding, file: file}, known) do
    held = held(file, known)
    played_ms = Map.fetch!(detail, "decoded_ms")

    Map.merge(held, %{
      finding: finding,
      played_ms: played_ms,
      stated_ms: detail["stated_ms"],
      sound_ms: detail["sound_ms"],
      gaps: if(finding.kind == "recording_partly_unwritten", do: gaps(detail["bytes"]), else: []),
      playable?: held.playable? and played_ms > 0
    })
  end

  defp held(nil, _known) do
    %{
      library: nil,
      folder: nil,
      file: nil,
      work_id: nil,
      manifestation_id: nil,
      title: nil,
      artists: [],
      album: nil,
      standing: :gone,
      playable?: false
    }
  end

  defp held(%Acquisition{} = file, known) do
    track = known.items[file.digital_item_id]
    album = track && known.places[track]
    standing = standing(file, known)

    %{
      library: file.root,
      folder: file.inbox_path && Path.dirname(file.inbox_path),
      file: file.inbox_path && Path.basename(file.inbox_path),
      work_id: track && known.works[track],
      manifestation_id: track,
      title: track && known.names[track],
      artists: if(track, do: artists(known.billing, track, album), else: []),
      album: album && album.album.name,
      standing: standing,
      playable?: standing == :held and match?({:ok, _playable}, known.playables[track])
    }
  end

  defp artists(billing, track, album) do
    credited =
      case {Map.fetch!(billing.songs, track), album} do
        {[], %{album: %{id: id}}} -> Map.fetch!(billing.albums, id)
        {credited, _album} -> credited
      end

    Enum.map(credited, & &1.name)
  end

  defp standing(file, known) do
    cond do
      MapSet.member?(known.purged, file.id) -> :gone
      MapSet.member?(known.recycled, file.id) -> :recycled
      file.missing_since != nil -> :missing
      file.digital_item_id == nil -> :unplaced
      true -> :held
    end
  end

  defp gaps(%{"size" => size, "empty" => empty, "data_from" => from, "data_to" => to})
       when is_integer(from) and is_integer(to) do
    before = if from >= @gap_bytes, do: from, else: 0
    beyond = if size - to >= @gap_bytes, do: size - to, else: 0

    for {gap, true} <- [
          start: before > 0,
          within: empty - before - beyond >= @gap_bytes,
          end: beyond > 0
        ],
        do: gap
  end
end
