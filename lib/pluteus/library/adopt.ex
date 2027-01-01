defmodule Pluteus.Library.Adopt do
  @moduledoc "The pass that adopts files where they lie in the library roots, and follows what moves them."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Category
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Identify
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.PlayThrough
  alias Pluteus.Library
  alias Pluteus.Library.Neighbours
  alias Pluteus.Library.Root
  alias Pluteus.Library.Sighting
  alias Pluteus.Library.Surroundings
  alias Pluteus.PlatformEvents
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Storage.Direct

  @removed "library_file_removed"

  @doc "One pass over every configured root, reporting what it did with each file."
  @spec pass(keyword()) :: %{String.t() => map()}
  def pass(opts \\ []), do: Surroundings.remembered(Library.roots(), &pass(&1, opts))

  defp pass(roots, opts) do
    {mounted, unmounted} = Enum.split_with(roots, &Library.mounted?/1)
    names = Enum.map(mounted, & &1.name)
    walks = Map.new(mounted, &{&1.name, Ingest.walk(&1.path)})

    found =
      for root <- mounted,
          {relative, stat} <- Map.fetch!(walks, root.name).candidates,
          do: {root, relative, stat}

    pass = %{
      now: Keyword.get(opts, :now, DateTime.utc_now()),
      settle: settle(opts),
      deadline: deadline(opts),
      recorded: recorded(names),
      sightings: sightings(names),
      seen: [],
      ready: MapSet.new(),
      first_seen: MapSet.new(),
      outcomes: %{},
      unrecorded: [],
      replaced: MapSet.new(),
      gone: [],
      settled: [],
      stored: [],
      every_one_measured: true
    }

    pass =
      pass
      |> at_recorded_paths(found)
      |> recorded_at_no_path(found)
      |> settle_unrecorded()
      |> record_seen()
      |> record_ready(names)
      |> measure_possible_moves()
      |> examine_stored(walks)
      |> adopt_the_rest()

    gone_now =
      if pass.every_one_measured, do: Enum.map(pass.gone, &{&1, gone(&1, pass.now)}), else: []

    if pass.every_one_measured, do: Enum.each(names, &Place.link_waiting_extras/1)

    walked = Map.new(mounted, &{&1.name, report(&1, found, walks, pass, gone_now)})

    Enum.each(unmounted, &Library.ensure_mounted!/1)
    walked
  end

  @doc "One round over the settled files the last walk left ready to adopt, and whether any are left."
  @spec sighted(keyword()) :: :more | :settling | :done
  def sighted(opts \\ []), do: Surroundings.remembered(Library.roots(), &sighted(&1, opts))

  defp sighted(roots, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    settled_by = DateTime.add(now, -settle(opts), :second)
    mounted = Enum.filter(roots, &Library.mounted?/1)
    roots = Map.new(mounted, &{&1.name, &1})

    ready =
      from s in Sighting,
        where: s.ready and s.root in ^Map.keys(roots),
        order_by: [s.root, s.path]

    settled = from s in ready, where: s.seen_at <= ^settled_by

    settled
    |> Repo.all()
    |> Enum.map(&{Map.fetch!(roots, &1.root), &1.path, Map.take(&1, [:size, :mtime])})
    |> adopted_in_turns(deadline(opts), &adopt_as_sighted/3)
    |> Enum.each(&left_to_the_walk/1)

    Enum.each(mounted, &Library.ensure_mounted!/1)

    cond do
      Repo.exists?(settled) -> :more
      Repo.exists?(ready) -> :settling
      true -> :done
    end
  end

  defp adopt_as_sighted(root, relative, %{size: size, mtime: mtime} = sighted) do
    case Direct.lstat(Path.join(root.path, relative)) do
      {:ok, %File.Stat{type: :regular, size: ^size, mtime: ^mtime}} ->
        adopt(root, relative, sighted)

      {:ok, _changed} ->
        :unsettled

      {:error, :enoent} ->
        :absent

      {:error, reason} ->
        unreadable(Storage.library_location(root.name, relative), reason)
    end
  end

  defp left_to_the_walk({root, relative, outcome})
       when outcome in [:unsettled, :absent, :unreadable] do
    Repo.update_all(
      from(s in Sighting, where: s.root == ^root.name and s.path == ^relative),
      set: [ready: false]
    )
  end

  defp left_to_the_walk({_root, _relative, :deferred}), do: :ok
  defp left_to_the_walk({_root, _relative, {:adopted, _examined}}), do: :ok

  defp settle(opts), do: Keyword.get_lazy(opts, :settle_seconds, &Ingest.settle_seconds/0)

  defp deadline(opts) do
    budget =
      Keyword.get_lazy(opts, :budget_seconds, fn ->
        :pluteus |> Application.fetch_env!(Library) |> Keyword.fetch!(:adopt_budget_seconds)
      end)

    System.monotonic_time(:second) + budget
  end

  defp at_recorded_paths(pass, found), do: Enum.reduce(found, pass, &at_recorded_path/2)

  defp at_recorded_path({root, relative, stat} = file, pass) do
    case Map.fetch(pass.recorded, {root.name, relative}) do
      :error ->
        %{pass | unrecorded: [file | pass.unrecorded]}

      {:ok, %Acquisition{size: size, mtime: mtime} = acquisition}
      when size == stat.size and mtime == stat.mtime ->
        case as_recorded(acquisition) do
          :stored -> %{pass | stored: [{root, relative, acquisition} | pass.stored]}
          outcome -> put_outcome(pass, root, relative, outcome)
        end

      {:ok, acquisition} ->
        if settled?(pass, file) do
          replace(acquisition, pass.now)

          %{
            pass
            | unrecorded: [file | pass.unrecorded],
              replaced: MapSet.put(pass.replaced, {root.name, relative})
          }
        else
          pass |> saw(file) |> put_outcome(root, relative, :unsettled)
        end
    end
  end

  defp recorded_at_no_path(pass, found) do
    present = MapSet.new(found, fn {root, relative, _stat} -> {root.name, relative} end)

    %{
      pass
      | gone: for({key, a} <- pass.recorded, not MapSet.member?(present, key), do: a)
    }
  end

  defp settle_unrecorded(pass) do
    {settled, unsettled} =
      pass.unrecorded
      |> Enum.reverse()
      |> Enum.split_with(&settled?(pass, &1))

    sizes = gone_sizes(pass)
    waiting = Enum.any?(unsettled, fn {_root, _rel, stat} -> stat.size in sizes end)

    pass =
      Enum.reduce(unsettled, pass, fn {root, relative, _stat} = file, pass ->
        pass |> saw(file) |> put_outcome(root, relative, :unsettled)
      end)

    %{pass | settled: settled, every_one_measured: pass.every_one_measured and not waiting}
  end

  defp gone_sizes(pass), do: MapSet.new(pass.gone, & &1.size)

  defp measure_possible_moves(pass) do
    sizes = gone_sizes(pass)
    {could_have_moved, others} = Enum.split_with(pass.settled, &(elem(&1, 2).size in sizes))

    could_have_moved
    |> Enum.reduce(%{pass | settled: others}, &possible_move/2)
  end

  defp possible_move({root, relative, stat}, pass) do
    if over?(pass.deadline) do
      pass |> put_outcome(root, relative, :deferred) |> Map.put(:every_one_measured, false)
    else
      case measure(root, relative, stat) do
        {:ok, measured} ->
          moved_or_new(pass, root, relative, measured)

        {:not_measured, outcome} ->
          pass |> put_outcome(root, relative, outcome) |> Map.put(:every_one_measured, false)
      end
    end
  end

  defp moved_or_new(pass, root, relative, measured) do
    case recorded_as(measured, pass.gone, Path.join(root.path, relative)) do
      {:ok, nil} ->
        put_outcome(pass, root, relative, record(root, relative, measured))

      {:ok, moved} ->
        pass
        |> put_outcome(root, relative, move(moved, root, relative, measured))
        |> Map.put(:gone, List.delete(pass.gone, moved))

      {:error, reason} ->
        location = Storage.library_location(root.name, relative)

        pass
        |> put_outcome(root, relative, unreadable(location, reason))
        |> Map.put(:every_one_measured, false)
    end
  end

  defp recorded_as(measured, gone, source) do
    {sampled, unsampled} =
      gone |> Enum.filter(&(&1.size == measured.size)) |> Enum.split_with(& &1.sample)

    case {Enum.find(sampled, &(&1.sample == measured.sample)), unsampled} do
      {nil, [_one | _more]} ->
        with {:ok, digest} <- Storage.digest_file(source, :sha256),
             do: {:ok, Enum.find(unsampled, &(&1.digest == digest))}

      {found, _unsampled} ->
        {:ok, found}
    end
  end

  defp adopt_the_rest(%{settled: settled, deadline: deadline} = pass) do
    settled
    |> adopted_in_turns(deadline, &adopt/3)
    |> Enum.reduce(pass, fn {root, relative, outcome}, pass ->
      put_outcome(pass, root, relative, outcome)
    end)
  end

  defp adopted_in_turns(files, deadline, adopt) do
    files
    |> in_turns()
    |> Task.async_stream(&adopt_before(&1, deadline, adopt),
      max_concurrency: at_once(),
      timeout: :infinity
    )
    |> Enum.map(fn
      {:ok, {:done, adopted}} -> adopted
      {:ok, {:raised, error, stacktrace}} -> reraise error, stacktrace
    end)
  end

  defp adopt_before({root, relative, stat}, deadline, adopt) do
    outcome = if over?(deadline), do: :deferred, else: adopt.(root, relative, stat)
    {:done, {root, relative, outcome}}
  rescue
    error -> {:raised, error, __STACKTRACE__}
  end

  defp in_turns(files) do
    files
    |> Enum.group_by(fn {root, _relative, _stat} -> root.name end)
    |> Enum.flat_map(fn {_root, files} -> Enum.with_index(files) end)
    |> Enum.sort_by(fn {_file, turn} -> turn end)
    |> Enum.map(fn {file, _turn} -> file end)
  end

  defp at_once,
    do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(:at_once)

  defp put_outcome(pass, root, relative, outcome),
    do: %{pass | outcomes: Map.put(pass.outcomes, {root.name, relative}, outcome)}

  defp report(%Root{name: name}, found, walks, pass, gone_now) do
    files =
      for {%Root{name: ^name}, relative, _stat} <- found do
        outcome = Map.fetch!(pass.outcomes, {name, relative})

        if MapSet.member?(pass.replaced, {name, relative}),
          do: {relative, {:replaced, outcome}},
          else: {relative, outcome}
      end

    %{
      files: files,
      first_seen: Enum.count(pass.first_seen, fn {root, _relative} -> root == name end),
      walk_again: walk_again(name, pass),
      held_back: Map.fetch!(walks, name).held_back,
      gone: for({%Acquisition{root: ^name} = a, outcome} <- gone_now, do: {a.inbox_path, outcome})
    }
  end

  defp walk_again(name, pass) do
    left =
      for {{^name, _relative} = file, outcome} <- pass.outcomes,
          outcome in [:deferred, :unsettled],
          not MapSet.member?(pass.ready, file),
          do: {file, outcome}

    cond do
      Enum.any?(left, fn {_file, outcome} -> outcome == :deferred end) -> :now
      Enum.any?(left, fn {file, _outcome} -> file in pass.first_seen end) -> :once_settled
      true -> :not_needed
    end
  end

  defp over?(deadline), do: System.monotonic_time(:second) >= deadline

  defp recorded(names) do
    from(a in Acquisition,
      where: a.root in ^names and is_nil(a.inbox_released_at),
      select: struct(a, ^(Acquisition.__schema__(:fields) -- [:probe, :streams, :container_tags]))
    )
    |> Repo.all()
    |> Map.new(&{{&1.root, &1.inbox_path}, &1})
  end

  defp sightings(names) do
    from(s in Sighting, where: s.root in ^names)
    |> Repo.all()
    |> Map.new(&{{&1.root, &1.path}, &1})
  end

  defp as_recorded(acquisition) do
    cond do
      acquisition.missing_since != nil -> returned(acquisition)
      acquisition.state != :stored -> :unchanged
      held_back?(acquisition) -> :held_back
      true -> :stored
    end
  end

  defp examine_stored(%{stored: []} = pass, _walks), do: pass

  defp examine_stored(pass, walks) do
    neighbours = Map.new(walks, fn {name, walk} -> {name, Neighbours.of(walk)} end)
    run = Oban.config().node
    said = said_undecided(pass.stored)

    {as_before, to_examine} =
      pass.stored
      |> Enum.reverse()
      |> Enum.map(fn {root, relative, acquisition} ->
        among = Neighbours.digest(Map.fetch!(neighbours, root.name), relative, run)
        {root, relative, {acquisition, among}}
      end)
      |> Enum.split_with(fn {_root, _relative, {acquisition, among}} ->
        acquisition.examined_among == among and acquisition.id in said
      end)

    pass =
      Enum.reduce(as_before, pass, fn {root, relative, _examined}, pass ->
        put_outcome(pass, root, relative, :undecided)
      end)

    to_examine
    |> adopted_in_turns(pass.deadline, &examine_again/3)
    |> Enum.reduce(pass, fn {root, relative, outcome}, pass ->
      put_outcome(pass, root, relative, outcome)
    end)
  end

  defp said_undecided(stored) do
    ids = for {_root, _relative, acquisition} <- stored, do: acquisition.id

    from(f in Finding,
      where: f.acquisition_id in ^ids and f.stage == :examine and is_nil(f.cleared_at),
      select: f.acquisition_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp examine_again(root, _relative, {%Acquisition{id: id}, among}) do
    outcome = examine(root, Repo.get!(Acquisition, id))

    if outcome == :undecided do
      Repo.update_all(
        from(a in Acquisition, where: a.id == ^id and not is_nil(a.format)),
        set: [examined_among: among]
      )
    end

    outcome
  end

  defp returned(acquisition) do
    Repo.transaction(fn ->
      acquisition |> Acquisition.returned_changeset() |> Repo.update!()
      resolve(acquisition, [@removed])
    end)

    :returned
  end

  defp replace(%Acquisition{state: :placed} = acquisition, now) do
    system = Principals.system!().id

    Actor.as(system, fn ->
      acquisition |> Acquisition.released_changeset(now) |> Repo.update!()
      :ok = Assets.recycle_gone_original(acquisition.id, system, now)
      :ok = PlayThrough.forget(acquisition.id, system)
      record_removed(acquisition)
    end)
  end

  defp replace(%Acquisition{} = acquisition, now), do: release(acquisition, now)

  defp held_back?(acquisition) do
    Repo.exists?(
      from f in Finding,
        where: f.acquisition_id == ^acquisition.id,
        where: f.stage == :acquire and is_nil(f.cleared_at)
    )
  end

  defp settled?(pass, file) do
    case sighting(pass, file) do
      {:same, seen_at} -> DateTime.diff(pass.now, seen_at, :second) >= pass.settle
      _changed_or_unseen -> false
    end
  end

  defp sighting(pass, {root, relative, stat}) do
    case Map.fetch(pass.sightings, {root.name, relative}) do
      {:ok, %Sighting{size: size, mtime: mtime, seen_at: seen_at}}
      when size == stat.size and mtime == stat.mtime ->
        {:same, seen_at}

      {:ok, _changed} ->
        :changed

      :error ->
        :unseen
    end
  end

  defp saw(pass, {root, relative, stat} = file) do
    seen = %{
      root: root.name,
      path: relative,
      size: stat.size,
      mtime: stat.mtime,
      seen_at: pass.now
    }

    case sighting(pass, file) do
      {:same, _seen_at} ->
        pass

      :changed ->
        %{pass | seen: [seen | pass.seen]}

      :unseen ->
        %{
          pass
          | seen: [seen | pass.seen],
            first_seen: MapSet.put(pass.first_seen, {root.name, relative})
        }
    end
  end

  defp record_seen(pass) do
    pass.seen
    |> Enum.chunk_every(1_000)
    |> Enum.each(
      &Repo.insert_all(Sighting, &1,
        on_conflict: {:replace, [:size, :mtime, :seen_at]},
        conflict_target: [:root, :path]
      )
    )

    pass
  end

  defp record_ready(pass, names) do
    gone = gone_sizes(pass)

    ready =
      for {root, relative, stat} <- pass.unrecorded,
          stat.size not in gone,
          do: {root.name, relative}

    paths = Enum.group_by(ready, &elem(&1, 0), &elem(&1, 1))

    for name <- names do
      Repo.update_all(
        from(s in Sighting,
          where: s.root == ^name,
          where:
            s.ready !=
              fragment("(? IN (SELECT unnest(?::text[])))", s.path, ^Map.get(paths, name, [])),
          update: [set: [ready: not s.ready]]
        ),
        []
      )
    end

    %{pass | ready: MapSet.new(ready)}
  end

  defp adopt(root, relative, stat) do
    case measure(root, relative, stat) do
      {:ok, measured} -> record(root, relative, measured)
      {:not_measured, outcome} -> outcome
    end
  end

  defp measure(root, relative, stat) do
    source = Path.join(root.path, relative)

    case Storage.sample_file(source, stat.size) do
      {:ok, sample} ->
        case Direct.stat(source) do
          {:ok, %File.Stat{size: size, mtime: mtime}}
          when size == stat.size and mtime == stat.mtime ->
            {:ok, Map.merge(%{size: size, mtime: mtime, sample: sample}, digest(size, sample))}

          _changed_or_gone ->
            {:not_measured, :unsettled}
        end

      {:error, :changed} ->
        {:not_measured, :unsettled}

      {:error, reason} ->
        {:not_measured, unreadable(Storage.library_location(root.name, relative), reason)}
    end
  end

  defp digest(size, sample) do
    if size <= Storage.sampled_whole_bytes(),
      do: %{digest: sample, digest_algorithm: "sha-256"},
      else: %{digest: nil, digest_algorithm: nil}
  end

  defp record(root, relative, measured) do
    id = UUIDv7.generate()

    {:ok, acquisition} =
      Repo.transaction(fn ->
        acquisition =
          measured
          |> Map.merge(%{
            id: id,
            root: root.name,
            inbox_path: relative,
            location: Storage.library_location(root.name, relative)
          })
          |> Map.merge(said_at_path(root, relative))
          |> Acquisition.adopted_changeset()
          |> Repo.insert!()

        forget_sighting(root, relative)

        {:ok, _event} =
          PlatformEvents.record("acquired", {:acquisition, id}, Principals.system!().id)

        acquisition
      end)

    {:adopted, examine(root, acquisition)}
  end

  defp said_at_path(root, relative) do
    Repo.one(
      from a in Acquisition,
        where: a.root == ^root.name and a.inbox_path == ^relative,
        where: a.inbox_directory == ^Acquisition.directory(relative),
        where: not is_nil(a.said_kind),
        order_by: [desc: a.id],
        limit: 1,
        select: map(a, [:said_kind, :said_by, :said_at])
    ) || %{}
  end

  defp move(acquisition, root, relative, measured) do
    from = acquisition.location

    Actor.as(Principals.system!().id, fn ->
      moved =
        acquisition
        |> Acquisition.moved_changeset(%{
          root: root.name,
          inbox_path: relative,
          mtime: measured.mtime,
          sample: measured.sample
        })
        |> Repo.update!()

      if acquisition.state == :placed,
        do: :ok = Assets.relocate_in_library(moved.id, moved.location)

      resolve(acquisition, [@removed])
      forget_sighting(root, relative)
    end)

    {:moved, from}
  end

  defp forget_sighting(root, relative),
    do: Repo.delete_all(from s in Sighting, where: s.root == ^root.name and s.path == ^relative)

  defp unreadable(location, reason) do
    open? =
      Repo.exists?(from f in Finding, where: f.location == ^location and is_nil(f.cleared_at))

    unless open? do
      Ingest.record_finding(%{
        stage: :acquire,
        kind: "library_file_unreadable",
        permanent: false,
        detail: FindingWords.cause(reason),
        location: location
      })
    end

    :unreadable
  end

  defp gone(%Acquisition{state: :placed, missing_since: nil} = acquisition, now) do
    Repo.transaction(fn ->
      acquisition |> Acquisition.missing_changeset(now) |> Repo.update!()
      record_removed(acquisition)
    end)

    :removed
  end

  defp gone(%Acquisition{state: :placed}, _now), do: :still_missing

  defp gone(%Acquisition{} = acquisition, now) do
    release(acquisition, now)
    :released
  end

  defp release(acquisition, now) do
    Repo.transaction(fn ->
      acquisition |> Acquisition.released_changeset(now) |> Repo.update!()
      resolve(acquisition, :all)
    end)
  end

  defp record_removed(acquisition) do
    open? =
      Repo.exists?(
        from f in Finding,
          where: f.acquisition_id == ^acquisition.id and f.kind == ^@removed,
          where: is_nil(f.cleared_at)
      )

    unless open? do
      Ingest.record_finding(%{
        stage: :acquire,
        kind: @removed,
        permanent: false,
        detail: %{root: acquisition.root, path: acquisition.inbox_path},
        acquisition_id: acquisition.id
      })
    end
  end

  defp resolve(acquisition, kinds) do
    open =
      from f in Finding,
        where: f.acquisition_id == ^acquisition.id and is_nil(f.cleared_at),
        select: f.id

    open = if kinds == :all, do: open, else: from(f in open, where: f.kind in ^kinds)

    system = Principals.system!().id

    for id <- Repo.all(open) do
      {:ok, _cleared} = Ingest.clear_finding(id, system)
    end

    :ok
  end

  @doc "Decides what an adopted file is from its bytes and what lies around it, recording what is undecided."
  @spec examine(Root.t(), Acquisition.t()) :: :identified | :undecided
  def examine(root, acquisition) do
    case read_bytes(acquisition) do
      {:ok, identified} ->
        case Category.decide(acquisition, identified, root) do
          %{category: nil} ->
            undecided(acquisition, "category_undecided", %{
              format: identified.format,
              media_class: to_string(identified.media_class)
            })

          {:error, {kind, detail}} ->
            undecided(acquisition, kind, detail)

          decided ->
            acquisition
            |> Acquisition.identified_changeset(Map.merge(identified, decided))
            |> Repo.update!()

            :ok = Ingest.resolve_undecided(acquisition)
            :identified
        end

      {:error, {kind, detail}} ->
        undecided(acquisition, kind, detail)
    end
  end

  defp read_bytes(%Acquisition{format: format} = acquisition) when is_binary(format),
    do: {:ok, Map.take(acquisition, Acquisition.read_fields())}

  defp read_bytes(acquisition) do
    with {:ok, identified} <- Identify.identify(acquisition) do
      acquisition |> Acquisition.examined_changeset(identified) |> Repo.update!()
      {:ok, identified}
    end
  end

  defp undecided(acquisition, kind, detail) do
    :ok = Ingest.record_undecided(acquisition, Storage.path(acquisition.location), kind, detail)
    :undecided
  end
end
