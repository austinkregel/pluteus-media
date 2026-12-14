defmodule Pluteus.Playback do
  @moduledoc """
  What playing a holding acts on: the bytes, their type, and the region of them the
  holding is.

  §8.1 requires the primary action resolve to a specific expression and digital item
  without asking, and `Pluteus.Catalog.Selection` is what answers that. This is the step
  after it: the file a digital item holds, as the assets a client can be pointed at.

  ## A track of a release held in one file is a region, not a file

  spec-04 §6.4 records a track's extent within a single-file release as a temporal address
  against the manifestation carrying the bytes, linked to the track's own manifestation.
  So such a track has no digital item of its own and is reached the other way round: the
  address says which manifestation holds the bytes and which part of them the track is.

  Cutting that region into a file of its own is a transcode, which is why the OpenSubsonic
  surface refuses it. A media element is not: it is given the whole and told where to
  begin and end. The region is answered, not refused, and nothing is re-encoded.

  ## A holding in several files is one sequence

  A reading in several parts is one digital item carrying an asset per part, and an
  address against it is against the whole reading rather than against any one part. So
  the parts are answered in order and a position is against the sequence, which is what
  lets a chapter address and a resume position mean the same thing.

  That only works where each part's own length is known, and a part's length comes from
  its own probe — which spec-04 §6.1 records against the asset whose bytes it read, so a
  part has one. A sequence with a part nothing measured is refused rather than answered
  with a position that cannot be placed in it.

  ## Nothing to play is an answer, not a failure

  A holding the household describes and holds no file for, and one whose bytes have not
  been normalized yet, both reach a surface as something it cannot act on. Each is named,
  because they are different facts and the second resolves itself.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Extent
  alias Pluteus.Catalog.Grouping
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.Selection
  alias Pluteus.Consumption
  alias Pluteus.Events
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Streams
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Listening
  alias Pluteus.Presentation
  alias Pluteus.Repo
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @typedoc """
  One file of a holding. `duration_ms` is nil only where the holding is one file, since
  a client playing one file reads its own length and a sequence cannot.
  """
  @type part :: %{
          asset_id: Ecto.UUID.t(),
          media_type: String.t(),
          duration_ms: non_neg_integer() | nil
        }

  @typedoc """
  What a client is pointed at. `from_ms` and `to_ms` are against the sequence the parts
  make, and are nil where the holding is the whole of what it is carried by.
  """
  @type playable :: %{
          parts: [part()],
          from_ms: non_neg_integer() | nil,
          to_ms: non_neg_integer() | nil
        }

  @typedoc """
  Why there is nothing to play.
  """
  @type refusal ::
          {:holds_no_file, Ecto.UUID.t()}
          | {:not_normalized, Ecto.UUID.t()}
          | {:sequence_unmeasured, Ecto.UUID.t()}

  @typedoc """
  One place in the queue as a surface shows it.
  """
  @type queued :: %{
          res_id: Ecto.UUID.t(),
          name: String.t(),
          queued_from: Ecto.UUID.t() | nil
        }

  @typedoc """
  What the transport is showing: the entry that is current, where in it the principal is,
  and the queue around it.

  `playable` carries the refusal where there is nothing to play, so the controls can say
  why they cannot act.
  """
  @type current :: %{
          res_id: Ecto.UUID.t(),
          name: String.t(),
          category: String.t() | nil,
          chapters: [Listening.chapter()],
          playable: {:ok, playable()} | {:error, refusal()},
          credited: [String.t()],
          cover: Ecto.UUID.t() | nil,
          position_ms: non_neg_integer(),
          extent_ms: non_neg_integer() | nil,
          index: non_neg_integer(),
          queue: [queued()]
        }

  @doc """
  What the transport shows for one principal, or nil where nothing is current.

  A saved queue with no current entry is not something playing, so no transport is drawn
  for it.
  """
  @spec current(Ecto.UUID.t(), Profile.t()) :: current() | nil
  def current(principal_id, %Profile{} = profile) do
    case Consumption.play_queue(principal_id) do
      nil -> nil
      %{current_index: nil} -> nil
      queue -> showing(queue, profile)
    end
  end

  defp showing(queue, profile) do
    entries = Enum.sort_by(queue.entries, & &1.position)
    names = Resolution.visible_many(Enum.map(entries, & &1.res_id), profile)
    current = Enum.at(entries, queue.current_index)
    category = Catalog.category_of(Catalog.work_of(current.res_id), Place.category_scheme())

    %{
      res_id: current.res_id,
      name: named(names, current.res_id, profile),
      category: category,
      chapters: chapters_of(category, current.res_id, profile),
      playable: for_manifestation(current.res_id),
      credited: credited_for(current, profile),
      cover: cover_of(current),
      position_ms: queue.position_ms,
      extent_ms: extent_ms(current.res_id),
      index: queue.current_index,
      queue:
        for entry <- entries do
          %{
            res_id: entry.res_id,
            name: named(names, entry.res_id, profile),
            queued_from: entry.queued_from
          }
        end
    }
  end

  # What the transport's thumbnail is drawn from: the cover a holding's own page is known
  # by, at the width the thumbnail asks for.
  @thumbnail_profile "image-320"

  defp cover_of(current) do
    case Presentation.cover(@thumbnail_profile, current.res_id, current.queued_from) do
      nil -> nil
      {_from, subject} -> subject
    end
  end

  # The chapters of what is playing, where its category is presented with a chapter list
  # (§12.1): a reading moves chapter by chapter, and a track of a release has none to move
  # by. A holding nothing has categorized has no presentation to ask.
  defp chapters_of(nil, _res_id, _profile), do: []

  defp chapters_of(category, res_id, profile) do
    if "chapters" in Map.fetch!(Surfaces.category_presentation(category), "requires"),
      do: Listening.chapters(res_id, profile),
      else: []
  end

  # A track crediting nobody is by whoever its release is by: a container names an album
  # artist and leaves the track's own blank where they are the same person.
  defp credited_for(entry, profile) do
    case credited(Catalog.work_of(entry.res_id), profile) do
      [] -> credited(entry.queued_from, profile)
      credited -> credited
    end
  end

  defp credited(nil, _profile), do: []

  defp credited(work_id, profile) do
    agents =
      Repo.all(
        from c in Credit.in_force(),
          where: c.work_id == ^work_id,
          where: not is_nil(c.agent_id),
          order_by: [c.role, c.position],
          select: c.agent_id
      )

    named = agents |> Enum.uniq() |> Resolution.resolve_many(profile)

    agents |> Enum.map(&named[&1]) |> Enum.reject(&is_nil/1) |> Enum.map(& &1.nomen_string)
  end

  # spec-01 §8.4's recorded figure, which §13.2's thresholds also measure against.
  defp extent_ms(res_id) do
    case Addressing.get_extent(res_id, :millisecond) do
      nil -> nil
      %Extent{magnitude: magnitude} -> magnitude
    end
  end

  # A queue entry with no name this profile may see raises.
  defp named(names, res_id, profile) do
    case names[res_id] do
      nil -> raise ArgumentError, "queued res #{res_id} resolves to no name this profile may see"
      nomens -> Resolution.choose(nomens, profile).nomen_string
    end
  end

  @doc """
  The queue playing a res fills, and which of its entries is the one asked for.

  Playing a grouping fills the queue with its members, and playing a member fills it with
  the grouping's members and starts at that one — so what follows a track is the rest of
  its release, which is what §12.4's question is answered from.
  A holding that is a member of nothing and carries no members is a queue of one.

  Each entry records the grouping it came in with, which §12.3 requires: a track reached
  from its release and the same track reached on its own are different queue entries, and
  only the record tells them apart.
  """
  @spec queue_for(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) ::
          {[Consumption.entry()], non_neg_integer()}
  def queue_for(work_id, principal_id, %Profile{} = profile) do
    case members(work_id, principal_id, profile) do
      [] -> from_its_grouping(work_id, principal_id, profile)
      members -> {entries(members, work_id), 0}
    end
  end

  # The grouping this copy is on, before any the work is arranged in: a recording on two
  # releases is played from the one whose file the selection gave, and a track somebody
  # also put in a set is played from its release.
  defp from_its_grouping(work_id, principal_id, profile) do
    mine = own_manifestation!(work_id, principal_id, profile)

    case Grouping.memberships([mine])[mine] do
      {:carried, grouping, members} ->
        {entries(members, grouping), at(members, mine, grouping)}

      _not_carried ->
        arranged(mine, Grouping.grouping_of(work_id), principal_id, profile)
    end
  end

  defp arranged(mine, nil, _principal_id, _profile),
    do: {[%{res_id: mine, queued_from: nil}], 0}

  defp arranged(mine, set, principal_id, profile) do
    members = members(set, principal_id, profile)

    {entries(members, set), at(members, mine, set)}
  end

  # A grouping whose own file structure carries its members names their manifestations. One
  # that only arranges them — a set the household made — names works, and which copy of
  # each is played is the selection's answer, as it is for any work. A release in a set
  # contributes its tracks, as it does on its own.
  #
  # Two sets may each hold the other, so one met again inside itself adds nothing: what it
  # holds is already in the walk.
  defp members(work_id, principal_id, profile, within \\ []) do
    case Grouping.member_manifestations_of(work_id) do
      [] ->
        for member <- Grouping.members_of(work_id),
            member not in [work_id | within],
            manifestation <- played_as(member, [work_id | within], principal_id, profile),
            do: manifestation

      manifestations ->
        manifestations
    end
  end

  defp played_as(work_id, within, principal_id, profile) do
    case members(work_id, principal_id, profile, within) do
      [] -> [own_manifestation!(work_id, principal_id, profile)]
      members -> members
    end
  end

  @doc """
  The manifestation playing a work plays, under the requesting principal's own selection.

  What a position is recorded against ([spec-01] §8.4), so a surface holding its own
  medium and the queue's transport report about the same res.
  """
  @spec manifestation_for(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) :: Ecto.UUID.t() | nil
  def manifestation_for(work_id, principal_id, %Profile{} = profile) do
    selected = Selection.for_principal(work_id, principal_id, profile)

    embodied_by(selected.expression.id)
  end

  defp own_manifestation!(work_id, principal_id, profile) do
    manifestation_for(work_id, principal_id, profile) ||
      raise ArgumentError, "#{work_id} resolves to an expression embodying no manifestation"
  end

  # A grouping that does not carry the member it was reached through is a broken
  # relation.
  defp at(members, manifestation_id, grouping) do
    Enum.find_index(members, &(&1 == manifestation_id)) ||
      raise ArgumentError,
            "#{manifestation_id} belongs to #{grouping}, which does not carry it as a member"
  end

  defp entries(members, queued_from) do
    for res_id <- members, do: %{res_id: res_id, queued_from: queued_from}
  end

  @doc """
  Starts a res playing on one device: fills the queue from it, makes its entry current,
  and resumes where this principal left it.

  The position is the one §13.3 names among this principal's own reports. §13.2 gives a
  category one unit, so a res whose position is measured in anything but milliseconds is
  a res with two units and not a place a queue can carry: it raises.

  A res whose category is read or looked at is refused here, not only in the surface that
  offered it. A document has a file and a media type, so without this check every later
  step succeeds: the queue saves, the holding becomes what the principal is playing, and
  the only sign of the error is a transport showing a book.
  """
  @spec play(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) ::
          :ok | {:error, {:not_played, String.t()}}
  def play(principal_id, device_id, work_id, %Profile{} = profile) do
    with :ok <- played(work_id) do
      started(principal_id, device_id, work_id, profile)
    end
  end

  @doc """
  Puts a res at the end of the principal's queue, after whatever is already in it.

  What is current and how far into it the principal is are untouched: queueing something
  is not starting it. A principal with no queue is given one holding only this, with
  nothing current, which is a queue nobody has started (§12.3). Refused for a res that is
  not played, as `play/4` refuses it.
  """
  @spec enqueue(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) ::
          :ok | {:error, {:not_played, String.t()}}
  def enqueue(principal_id, device_id, work_id, %Profile{} = profile) do
    with :ok <- played(work_id) do
      {added, _index} = queue_for(work_id, principal_id, profile)
      {held, current, position} = held_queue(principal_id)

      {:ok, _queue} =
        Consumption.save_play_queue(principal_id, held ++ added, current, position, device_id)

      :ok
    end
  end

  @doc """
  Starts several holdings playing as one queue: each holding's own entries one after
  another in the order given, or every entry of all of them shuffled.

  What an agent's Play and Shuffle start (§8.4's band 2 on its page). Each entry keeps
  the grouping it came in with, as `queue_for/3` records it, so a shuffled track still
  says which release it is from (§12.3). Refused, as `play/4` refuses, where any of the
  holdings is not something that plays. Which of a person's holdings to play is the
  caller's choice; a refused holding refuses the whole call, so the queue is never shorter
  than what was asked for.
  """
  @spec play_all(
          Ecto.UUID.t(),
          Ecto.UUID.t(),
          [Ecto.UUID.t(), ...],
          :in_order | :shuffled,
          Profile.t()
        ) :: :ok | {:error, {:not_played, String.t()}}
  def play_all(principal_id, device_id, [_first | _rest] = work_ids, order, %Profile{} = profile)
      when order in [:in_order, :shuffled] do
    with :ok <- all_played(work_ids) do
      entries =
        work_ids
        |> Enum.flat_map(fn work_id -> work_id |> queue_for(principal_id, profile) |> elem(0) end)
        |> ordered(order)

      %{res_id: first} = hd(entries)

      {:ok, _queue} =
        Consumption.save_play_queue(
          principal_id,
          entries,
          0,
          resumed(principal_id, first),
          device_id
        )

      Consumption.playing(principal_id, device_id, first)
    end
  end

  defp all_played(work_ids) do
    Enum.find_value(work_ids, :ok, fn work_id ->
      case played(work_id) do
        :ok -> nil
        refused -> refused
      end
    end)
  end

  defp ordered(entries, :in_order), do: entries
  defp ordered(entries, :shuffled), do: Enum.shuffle(entries)

  # The principal's queue as it stands, with what is current and how far into it: what an
  # addition goes after and leaves alone. No queue is an empty one that nothing is playing.
  defp held_queue(principal_id) do
    case Consumption.play_queue(principal_id) do
      nil ->
        {[], nil, 0}

      queue ->
        held =
          for e <- Enum.sort_by(queue.entries, & &1.position),
              do: Map.take(e, ~w(res_id queued_from)a)

        {held, queue.current_index, queue.position_ms}
    end
  end

  # A holding with no recorded category is played: §5.2 makes an unrecorded category
  # *not yet examined*, not *not playable*.
  defp played(work_id) do
    case Catalog.category_of(work_id, Place.category_scheme()) do
      nil -> :ok
      category -> if Surfaces.plays?(category), do: :ok, else: {:error, {:not_played, category}}
    end
  end

  defp started(principal_id, device_id, work_id, profile) do
    {entries, index} = queue_for(work_id, principal_id, profile)
    current = Enum.at(entries, index).res_id

    {:ok, _queue} =
      Consumption.save_play_queue(
        principal_id,
        entries,
        index,
        resumed(principal_id, current),
        device_id
      )

    Consumption.playing(principal_id, device_id, current)
  end

  @doc """
  Makes another entry of the queue current, at its own resume position.

  The queue itself is untouched: jumping to an entry is §12.3's own operation and does
  not reorder or shorten what a person assembled.
  """
  @spec jump(Ecto.UUID.t(), Ecto.UUID.t(), non_neg_integer()) ::
          :ok | {:error, :current_outside_queue | :no_queue}
  def jump(principal_id, device_id, index) do
    case Consumption.play_queue(principal_id) do
      nil ->
        {:error, :no_queue}

      queue ->
        entries = Enum.sort_by(queue.entries, & &1.position)

        with {:ok, entry} <- at_index(entries, index),
             {:ok, _queue} <- save(principal_id, device_id, entries, index, entry) do
          Consumption.playing(principal_id, device_id, entry.res_id)
        end
    end
  end

  defp at_index(entries, index) do
    case Enum.at(entries, index) do
      nil -> {:error, :current_outside_queue}
      entry -> {:ok, entry}
    end
  end

  defp save(principal_id, device_id, entries, index, entry) do
    Consumption.save_play_queue(
      principal_id,
      for(e <- entries, do: %{res_id: e.res_id, queued_from: e.queued_from}),
      index,
      resumed(principal_id, entry.res_id),
      device_id
    )
  end

  @doc """
  The entry after the one that is current, or nil where it is the last.

  §12.4's question: the offer at the end exists only where a next member does.
  """
  @spec next_after(current()) :: queued() | nil
  def next_after(%{queue: queue, index: index}), do: Enum.at(queue, index + 1)

  @typedoc """
  The member that comes after one in the grouping both belong to, and how many between
  them there is nothing to play of.
  """
  @type following :: %{
          work_id: Ecto.UUID.t(),
          name: String.t(),
          category: String.t() | nil,
          missing: non_neg_integer()
        }

  @doc """
  The next member after a work that can be played, or nil where there is none.

  §12.4's question for a surface that holds its own medium and plays outside the queue. A
  run of episodes with a gap in it offers the one after the gap and says how many were
  passed over.

  Nothing follows an episode its series does not number, nor does one of those follow
  another: which comes after which is something nobody has recorded, and the order they are
  listed in is not an answer to it.
  """
  @spec following(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) :: following() | nil
  def following(work_id, principal_id, %Profile{} = profile) do
    mine = own_manifestation!(work_id, principal_id, profile)

    case [mine] |> Grouping.memberships() |> following_each(principal_id, profile) do
      %{^mine => %{res_id: next, missing: missing}} ->
        work = Catalog.work_of(next)

        %{
          work_id: work,
          name: named(Resolution.visible_many([next], profile), next, profile),
          category: Catalog.category_of(work, Place.category_scheme()),
          missing: missing
        }

      %{} ->
        nil
    end
  end

  @doc """
  The next member that can be played after each manifestation, given how each is a member
  of something, as `Pluteus.Catalog.Grouping.memberships/1` answers it. One that nothing
  is known to follow is absent.
  """
  @spec following_each(
          %{Ecto.UUID.t() => Grouping.membership()},
          Ecto.UUID.t(),
          Profile.t()
        ) :: %{Ecto.UUID.t() => %{res_id: Ecto.UUID.t(), missing: non_neg_integer()}}
  def following_each(memberships, principal_id, %Profile{} = profile) do
    {carried, arranged} = Enum.split_with(memberships, &match?({_mine, {:carried, _, _}}, &1))

    Map.merge(
      following_parts(carried),
      for(
        {mine, {:arranged, set}} <- arranged,
        next = following_in(set, mine, principal_id, profile),
        into: %{},
        do: {mine, next}
      )
    )
  end

  defp following_parts(carried) do
    numbered = carried |> Enum.map(&elem(&1, 0)) |> Grouping.numbered()

    followed =
      ahead(
        for {mine, {:carried, grouping, members}} <- carried, MapSet.member?(numbered, mine) do
          {mine, Enum.drop(members, at(members, mine, grouping) + 1), 0}
        end
      )

    placed = followed |> Map.values() |> Enum.map(& &1.res_id) |> Grouping.numbered()

    Map.filter(followed, fn {_mine, next} -> MapSet.member?(placed, next.res_id) end)
  end

  # The first playable of the members after each. The next two of each are read, then twice
  # as many for each that has found none.
  defp ahead(waiting, reach \\ 2, found \\ %{})

  defp ahead(waiting, reach, found) do
    case Enum.reject(waiting, fn {_mine, later, _missing} -> later == [] end) do
      [] ->
        found

      waiting ->
        playables =
          waiting
          |> Enum.flat_map(fn {_mine, later, _missing} -> Enum.take(later, reach) end)
          |> Enum.uniq()
          |> for_manifestations()

        {next, further} =
          waiting
          |> Enum.map(&looked(&1, reach, playables))
          |> Enum.split_with(&match?({_mine, %{res_id: _next}}, &1))

        ahead(further, reach * 2, Map.merge(found, Map.new(next)))
    end
  end

  defp looked({mine, later, missing}, reach, playables) do
    {near, far} = Enum.split(later, reach)
    {passed, rest} = Enum.split_while(near, &match?({:error, _refusal}, playables[&1]))

    case rest do
      [next | _further] -> {mine, %{res_id: next, missing: missing + length(passed)}}
      [] -> {mine, far, missing + length(passed)}
    end
  end

  # A set names works. The principal's selection says which copy of each is played.
  defp following_in(set, mine, principal_id, profile) do
    works = Grouping.members_of(set)

    works
    |> Enum.drop(at(works, Catalog.work_of(mine), set) + 1)
    |> Stream.flat_map(&played_as(&1, [set], principal_id, profile))
    |> Enum.reduce_while(0, fn next, missing ->
      case for_manifestation(next) do
        {:ok, _playable} -> {:halt, %{res_id: next, missing: missing}}
        {:error, _refusal} -> {:cont, missing + 1}
      end
    end)
    |> case do
      %{} = next -> next
      _every_one_missing -> nil
    end
  end

  defp resumed(principal_id, res_id) do
    case Events.resume_position(principal_id, res_id) do
      nil ->
        0

      %{unit: :millisecond, position: position} ->
        position

      %{unit: unit} ->
        raise ArgumentError,
              "the position held for #{res_id} is measured in #{unit} and a queue's is in " <>
                "milliseconds, so this res is tracked in two units"
    end
  end

  @doc """
  The bytes playing one manifestation acts on.

  The manifestation rather than the work, because that is what a position is measured
  against and what a queue names.
  """
  @spec for_manifestation(Ecto.UUID.t()) :: {:ok, playable()} | {:error, refusal()}
  def for_manifestation(manifestation_id),
    do: Map.fetch!(for_manifestations([manifestation_id]), manifestation_id)

  @doc """
  The bytes playing each of several manifestations acts on.
  """
  @spec for_manifestations([Ecto.UUID.t()]) ::
          %{Ecto.UUID.t() => {:ok, playable()} | {:error, refusal()}}
  def for_manifestations(manifestation_ids) do
    own = carriers(manifestation_ids)

    # A manifestation with no file of its own may be a region of another's.
    regions = manifestation_ids |> Enum.reject(&is_map_key(own, &1)) |> extents_of()
    items = regions |> Enum.map(fn {_id, region} -> region.target_id end) |> carriers()
    held = [own, items] |> Enum.flat_map(&Map.values/1) |> Enum.uniq()
    files = %{masters: masters(held), durations: durations(held)}

    Map.new(manifestation_ids, fn id ->
      case regions do
        %{^id => %{target_id: target, start_ms: from, end_ms: to}} ->
          {id, bounded(parts(id, items[target], files), from, to)}

        %{} ->
          {id, bounded(parts(id, own[id], files), nil, nil)}
      end
    end)
  end

  defp bounded({:ok, parts}, from, to), do: {:ok, %{parts: parts, from_ms: from, to_ms: to}}
  defp bounded({:error, refusal}, _from, _to), do: {:error, refusal}

  @doc """
  The bytes playing a work acts on, under the requesting principal's own selection.

  §8.1's selection answers which expression a principal is given; which of that
  expression's manifestations is then taken by identifier, so a holding carrying several
  resolves to the same one across calls as §7.4 requires of what a surface shows.
  """
  @spec for_work(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) ::
          {:ok, playable()} | {:error, refusal()}
  def for_work(work_id, principal_id, %Profile{} = profile) do
    case manifestation_for(work_id, principal_id, profile) do
      nil -> {:error, {:holds_no_file, work_id}}
      manifestation_id -> for_manifestation(manifestation_id)
    end
  end

  # The address spec-04 §6.4 wrote: it is linked to the manifestation whose region it
  # describes, and its target is the manifestation carrying the bytes. A manifestation is
  # one region, so a second address for it raises.
  defp extents_of([]), do: %{}

  defp extents_of(manifestation_ids) do
    Repo.all(
      from a in Association,
        join: address in Address,
        on: address.id == a.subject_id,
        where: a.refinement == "extent-of",
        where: a.object_id in ^manifestation_ids,
        select:
          {a.object_id,
           %{
             target_id: address.target_id,
             start_ms: address.start_ms,
             end_ms: address.end_ms
           }}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, [region]} -> {id, region} end)
  end

  defp embodied_by(expression_id) do
    Repo.one(
      from b in Embodiment,
        where: b.expression_id == ^expression_id,
        order_by: b.manifestation_id,
        limit: 1,
        select: b.manifestation_id
    )
  end

  # The digital item holding each manifestation's file, the lowest identifier where several
  # do.
  defp carriers([]), do: %{}

  defp carriers(manifestation_ids) do
    Map.new(
      Repo.all(
        from d in DigitalItem,
          where: d.manifestation_id in ^manifestation_ids,
          distinct: d.manifestation_id,
          order_by: [d.manifestation_id, d.id],
          select: {d.manifestation_id, d.id}
      )
    )
  end

  defp parts(res_id, nil, _files), do: {:error, {:holds_no_file, res_id}}

  defp parts(res_id, item_id, files) do
    case files.masters do
      %{^item_id => masters} ->
        measured(res_id, masters, Map.get(files.durations, item_id, %{}))

      %{} ->
        {:error, {:not_normalized, res_id}}
    end
  end

  # In part order, so a sequence plays in the order it was read. A holding in one file
  # records no sequence, which sorts ahead of any.
  defp masters([]), do: %{}

  defp masters(item_ids) do
    Repo.all(
      from a in Asset,
        join: r in AssetRole,
        on: r.asset_id == a.id,
        where: a.digital_item_id in ^item_ids,
        where: r.role_class == :normalized,
        where: a.id not in subquery(from b in RecycledRes, select: b.res_id),
        where: a.id not in subquery(from t in Tombstone, select: t.res_id),
        order_by: [asc_nulls_first: a.part_sequence, asc: a.id],
        select: {a.digital_item_id, %{id: a.id, format: a.format, part_sequence: a.part_sequence}}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # spec-04 §6.1 records a probe against the asset whose bytes it read — the acquired
  # one — so the two are paired by the part they are of.
  defp durations([]), do: %{}

  defp durations(item_ids) do
    acquired =
      Repo.all(
        from a in Asset,
          join: r in AssetRole,
          on: r.asset_id == a.id,
          where: a.digital_item_id in ^item_ids,
          where: r.role_class == :acquired,
          select: {a.digital_item_id, a.id, a.part_sequence}
      )

    bodies = acquired |> Enum.map(&elem(&1, 1)) |> Annotations.current_bodies("probe")

    for {item_id, asset_id, sequence} <- acquired, reduce: %{} do
      measured ->
        length = bodies[asset_id] && Streams.duration_ms(bodies[asset_id])

        Map.update(measured, item_id, %{sequence => length}, &Map.put(&1, sequence, length))
    end
  end

  @typedoc """
  A stream of the medium a person may choose between: an audio track, a subtitle track.
  """
  @type track :: %{
          index: non_neg_integer(),
          kind: String.t(),
          codec: String.t(),
          language: String.t() | nil,
          title: String.t() | nil,
          channels: pos_integer() | nil,
          channel_layout: String.t() | nil,
          default?: boolean(),
          disposition: [String.t()]
        }

  @doc """
  What the medium itself offers: the tracks a person may choose between, and the
  chapters it is divided into.

  Read from the bytes' own record rather than from the catalog, because which audio
  tracks a file carries is a property of that file and not of the work. A holding in
  several parts answers for its first part.

  §12.2 keeps audio selection, subtitle selection and subtitle visibility apart, so
  this reports the tracks and says nothing about what is chosen or shown.
  """
  @spec medium(playable()) :: %{
          audio: [track()],
          subtitle: [track()],
          chapters: [map()]
        }
  def medium(%{parts: [%{asset_id: asset_id} | _rest]}) do
    streams =
      case Repo.get(Acquisition, asset_id) do
        %Acquisition{streams: streams} when is_list(streams) -> streams
        _no_record_of_the_bytes -> []
      end

    probe = [asset_id] |> Annotations.current_bodies("probe") |> Map.get(asset_id)
    titles = titles(probe)

    tracks =
      streams
      |> Enum.with_index()
      |> Enum.map(fn {_, at} = stream -> track(stream, titles[at]) end)

    %{
      audio: Enum.filter(tracks, &(&1.kind == "audio")),
      subtitle: Enum.filter(tracks, &(&1.kind == "subtitle")),
      chapters: Streams.chapters(probe)
    }
  end

  # What each stream of the file is titled, by its place in the file.
  defp titles(nil), do: %{}

  defp titles(probe) do
    for {%{"tags" => %{"title" => title}}, at} <- Enum.with_index(probe["streams"]),
        into: %{},
        do: {at, title}
  end

  defp track({stream, index}, title) do
    %{
      index: index,
      kind: stream["kind"],
      codec: stream["codec"],
      language: stream["language"],
      title: title,
      channels: stream["channels"],
      channel_layout: stream["channel_layout"],
      default?: "default" in Map.fetch!(stream, "disposition"),
      disposition: Map.fetch!(stream, "disposition")
    }
  end

  defp measured(_res_id, [only], durations) do
    {:ok, [part(only, durations[only.part_sequence])]}
  end

  defp measured(res_id, masters, durations) do
    parts = Enum.map(masters, &part(&1, durations[&1.part_sequence]))

    if Enum.any?(parts, &is_nil(&1.duration_ms)),
      do: {:error, {:sequence_unmeasured, res_id}},
      else: {:ok, parts}
  end

  defp part(master, duration_ms) do
    %{
      asset_id: master.id,
      media_type: Registry.media_type(master.format),
      duration_ms: duration_ms
    }
  end

  @doc """
  What a surface says where there is nothing to play.

  Each of the three is a different fact and has its own words.
  """
  @spec why({atom(), Ecto.UUID.t()}) :: String.t()
  def why({:holds_no_file, _work_id}),
    do: "No file is held for this."

  def why({:not_normalized, _work_id}),
    do: "The bytes of this are not normalized."

  def why({:sequence_unmeasured, _work_id}),
    do:
      "This is held in several files and one of them has no measured length, " <>
        "so a position in it cannot be placed."
end
