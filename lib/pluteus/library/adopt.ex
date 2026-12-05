defmodule Pluteus.Library.Adopt do
  @moduledoc """
  The pass that adopts files where they lie in the library roots ([spec-04] §4.8), and
  follows what the tools maintaining them change (§4.9).

  Each mounted root is walked by the inbox's own rules (§4.1): what the registry
  ignores, a symbolic link and anything that is not a regular file is held back. What
  the walk finds is compared with what was recorded of the roots, in this order:

    1. A file at a recorded path with its recorded size and modification time is the
       file adopted there: one nothing has decided yet is looked at again, and one
       recorded as gone has come back. A settled file there with a different size or
       modification time has replaced it, and the path is released to the new file.
    2. A settled file at a path nothing records, whose size is that of a recorded file
       whose path is now empty, is measured: with that file's digest too, it is that
       file, moved, and its record and asset follow it. Otherwise it is adopted with
       the digest just read.
    3. Every other settled file at a path nothing records is adopted: measured where it
       lies — its size, its digest and its modification time — recorded with its root,
       and examined where it lies, identified (§5) and its category decided from the
       evidence around it (§6.3), the path among it. One nothing decides stays
       undecided, as a finding, and is looked at on every pass, so a document put
       beside it, or the tool maintaining the root filing it somewhere that says what it
       is, is what answers it.
    4. Once every file that could be a moved one has settled and been measured, a
       recorded file at no path is gone: a placed one is recorded as missing, with a
       finding, and its holding stays; one not yet placed is released.

  Nothing here moves, copies, writes or removes anything in a root. Placement,
  normalization and analysis then take an adopted file as they take one from the
  inbox.

  A root whose sentinel is absent is not walked, and nothing recorded of it is taken
  for gone. Every other root is, and the pass then raises naming each one it could not
  read, so a share that is late fails the job loudly and holds nothing else back.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Assets
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Category
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Identify
  alias Pluteus.Library
  alias Pluteus.Library.Root
  alias Pluteus.Library.Sighting
  alias Pluteus.PlatformEvents
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage

  @removed "library_file_removed"

  @doc """
  One pass over every configured root.

  Options:

    * `:now` — the moment of the pass, against which settling is measured.
    * `:settle_seconds` — how long a file must be seen unchanged.
    * `:budget_seconds` — how long the pass may spend reading files; a settled file
      reached after it is `:deferred` to the next pass, and a pass that defers one
      that could be a moved file records nothing as gone.

  Returns, per root walked, what the pass did with every file it found, what it held
  back, and what it found gone.
  """
  @spec pass(keyword()) :: %{String.t() => map()}
  def pass(opts \\ []) do
    settle =
      Keyword.get_lazy(opts, :settle_seconds, fn ->
        :pluteus |> Application.fetch_env!(Ingest) |> Keyword.fetch!(:settle_seconds)
      end)

    budget =
      Keyword.get_lazy(opts, :budget_seconds, fn ->
        :pluteus |> Application.fetch_env!(Library) |> Keyword.fetch!(:adopt_budget_seconds)
      end)

    {mounted, unmounted} = Enum.split_with(Library.roots(), &Library.mounted?/1)
    walks = Map.new(mounted, &{&1.name, Ingest.walk(&1.path)})

    found =
      for root <- mounted,
          {relative, stat} <- Map.fetch!(walks, root.name).candidates,
          do: {root, relative, stat}

    pass = %{
      now: Keyword.get(opts, :now, DateTime.utc_now()),
      settle: settle,
      deadline: System.monotonic_time(:second) + budget,
      recorded: recorded(Enum.map(mounted, & &1.name)),
      outcomes: %{},
      unrecorded: [],
      replaced: MapSet.new(),
      gone: [],
      settled: [],
      every_one_measured: true
    }

    pass =
      pass
      |> at_recorded_paths(found)
      |> recorded_at_no_path(found)
      |> settle_unrecorded()
      |> measure_possible_moves()
      |> adopt_the_rest()

    gone_now =
      if pass.every_one_measured, do: Enum.map(pass.gone, &{&1, gone(&1, pass.now)}), else: []

    walked = Map.new(mounted, &{&1.name, report(&1, found, walks, pass, gone_now)})

    Enum.each(unmounted, &Library.ensure_mounted!/1)
    walked
  end

  # 1. A file at a recorded path is the file recorded there, or has replaced it, in which
  # case the path is released and what is there now is a file nothing records.
  defp at_recorded_paths(pass, found), do: Enum.reduce(found, pass, &at_recorded_path/2)

  defp at_recorded_path({root, relative, stat} = file, pass) do
    with {:ok, acquisition} <- Map.fetch(pass.recorded, {root.name, relative}),
         outcome when outcome != :replaced <-
           recorded_file(root, relative, stat, acquisition, pass.now, pass.settle) do
      put_outcome(pass, root, relative, outcome)
    else
      :error ->
        %{pass | unrecorded: [file | pass.unrecorded]}

      :replaced ->
        %{
          pass
          | unrecorded: [file | pass.unrecorded],
            replaced: MapSet.put(pass.replaced, {root.name, relative})
        }
    end
  end

  defp recorded_at_no_path(pass, found) do
    present = MapSet.new(found, fn {root, relative, _stat} -> {root.name, relative} end)

    %{
      pass
      | gone: for({key, a} <- pass.recorded, not MapSet.member?(present, key), do: a)
    }
  end

  # A file renamed is found at its new path before it has been seen there long enough to
  # settle, and one copied across shares reaches its full size before it settles. Until it
  # has, whether it is a missing file moved is not yet known, and nothing is taken for gone.
  defp settle_unrecorded(pass) do
    {settled, unsettled} =
      pass.unrecorded
      |> Enum.reverse()
      |> Enum.split_with(fn {root, relative, stat} ->
        settled?(root, relative, stat, pass.now, pass.settle)
      end)

    sizes = gone_sizes(pass)
    waiting = Enum.any?(unsettled, fn {_root, _rel, stat} -> stat.size in sizes end)

    pass =
      Enum.reduce(unsettled, pass, fn {r, rel, _}, pass ->
        put_outcome(pass, r, rel, :unsettled)
      end)

    %{pass | settled: settled, every_one_measured: pass.every_one_measured and not waiting}
  end

  defp gone_sizes(pass), do: MapSet.new(pass.gone, & &1.size)

  # 2. A settled file the size of a recorded file at no path is read before anything is
  # adopted or taken for gone: with that file's digest too, it is that file, moved.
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
    case Enum.find(pass.gone, &(&1.size == measured.size and &1.digest == measured.digest)) do
      nil ->
        put_outcome(pass, root, relative, record(root, relative, measured))

      moved ->
        pass
        |> put_outcome(root, relative, move(moved, root, relative, measured))
        |> Map.put(:gone, List.delete(pass.gone, moved))
    end
  end

  # 3. Every other settled file is adopted as it is reached, while the pass is within its
  # budget.
  defp adopt_the_rest(pass) do
    Enum.reduce(pass.settled, pass, fn {root, relative, stat}, pass ->
      outcome = if over?(pass.deadline), do: :deferred, else: adopt(root, relative, stat)
      put_outcome(pass, root, relative, outcome)
    end)
  end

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
      held_back: Map.fetch!(walks, name).held_back,
      gone: for({%Acquisition{root: ^name} = a, outcome} <- gone_now, do: {a.inbox_path, outcome})
    }
  end

  defp over?(deadline), do: System.monotonic_time(:second) >= deadline

  # The acquisition of each path the mounted roots hold a file at, as recorded: one whose
  # file has not been replaced since (§4.9), whether or not the file is still there.
  defp recorded(names) do
    from(a in Acquisition, where: a.root in ^names and is_nil(a.inbox_released_at))
    |> Repo.all()
    |> Map.new(&{{&1.root, &1.inbox_path}, &1})
  end

  # --- A file at a recorded path ----------------------------------------------------

  # The file adopted there, with the size and modification time recorded. One recorded as
  # gone has come back; one nothing decided yet is looked at again.
  defp recorded_file(root, _relative, stat, %Acquisition{} = acquisition, _now, _settle)
       when stat.size == acquisition.size and stat.mtime == acquisition.mtime do
    cond do
      acquisition.missing_since != nil -> returned(acquisition)
      acquisition.state != :stored -> :unchanged
      held_back?(acquisition) -> :held_back
      true -> examine(root, acquisition)
    end
  end

  # A different file at the path, once it has settled: the tool maintaining the root put a
  # new file where the recorded one was.
  defp recorded_file(root, relative, stat, %Acquisition{} = acquisition, now, settle) do
    if settled?(root, relative, stat, now, settle) do
      replace(acquisition, now)
      :replaced
    else
      :unsettled
    end
  end

  defp returned(acquisition) do
    Repo.transaction(fn ->
      acquisition |> Acquisition.returned_changeset() |> Repo.update!()
      resolve(acquisition, [@removed])
    end)

    :returned
  end

  # §4.9: the asset recorded at the path is recycled before the new file is placed, with
  # what was derived from it, and its holding is recorded as having lost its file. A file
  # not yet placed has no holding, and what was found about it is about a file now gone.
  defp replace(%Acquisition{state: :placed} = acquisition, now) do
    Repo.transaction(fn ->
      acquisition |> Acquisition.released_changeset(now) |> Repo.update!()
      :ok = Assets.recycle_gone_original(acquisition.id, Principals.system!().id, now)
      record_removed(acquisition)
    end)
  end

  defp replace(%Acquisition{} = acquisition, now), do: release(acquisition, now)

  # A crash while examining a file is a finding against it, and the file is left alone
  # until a person clears it, as the inbox leaves one (§9).
  defp held_back?(acquisition) do
    Repo.exists?(
      from f in Finding,
        where: f.acquisition_id == ^acquisition.id,
        where: f.stage == :acquire and is_nil(f.cleared_at)
    )
  end

  defp settled?(root, relative, stat, now, settle) do
    case Repo.get_by(Sighting, root: root.name, path: relative) do
      %Sighting{size: size, mtime: mtime, seen_at: seen_at}
      when size == stat.size and mtime == stat.mtime ->
        DateTime.diff(now, seen_at, :second) >= settle

      _changed_or_unseen ->
        Repo.insert!(
          %Sighting{
            root: root.name,
            path: relative,
            size: stat.size,
            mtime: stat.mtime,
            seen_at: now
          },
          on_conflict: {:replace, [:size, :mtime, :seen_at]},
          conflict_target: [:root, :path]
        )

        false
    end
  end

  # --- A file at a path nothing records ------------------------------------------

  defp adopt(root, relative, stat) do
    case measure(root, relative, stat) do
      {:ok, measured} -> record(root, relative, measured)
      {:not_measured, outcome} -> outcome
    end
  end

  # Read where it lies. A file that changed while it was being read is not the file the
  # digest is of, and waits for the next pass to settle again.
  defp measure(root, relative, stat) do
    source = Path.join(root.path, relative)

    case Storage.digest_file(source, :sha256) do
      {:ok, digest} ->
        case File.stat(source, time: :posix) do
          {:ok, %File.Stat{size: size, mtime: mtime}}
          when size == stat.size and mtime == stat.mtime ->
            {:ok, %{size: size, mtime: mtime, digest: digest}}

          _changed_or_gone ->
            {:not_measured, :unsettled}
        end

      {:error, reason} ->
        {:not_measured, unreadable(Storage.library_location(root.name, relative), reason)}
    end
  end

  # §4.8: recorded, then examined where it lies.
  defp record(root, relative, measured) do
    acquisition =
      %{
        id: UUIDv7.generate(),
        root: root.name,
        inbox_path: relative,
        location: Storage.library_location(root.name, relative),
        size: measured.size,
        mtime: measured.mtime,
        digest: measured.digest,
        digest_algorithm: "sha-256"
      }
      |> Acquisition.adopted_changeset()
      |> Repo.insert!()

    forget_sighting(root, relative)

    # spec-01 §11.1's "a file arriving", as the inbox announces one: the household's
    # library gained a file, whether or not anything yet says what it is.
    {:ok, _event} =
      PlatformEvents.record("acquired", {:acquisition, acquisition.id}, Principals.system!().id)

    {:adopted, examine(root, acquisition)}
  end

  # §4.9: the same bytes at another path, in this root or another. The record and the
  # asset follow the file, and nothing else about it changes.
  defp move(acquisition, root, relative, measured) do
    from = acquisition.location

    Repo.transaction(fn ->
      moved =
        acquisition
        |> Acquisition.moved_changeset(%{
          root: root.name,
          inbox_path: relative,
          mtime: measured.mtime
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

  # A file that cannot be read has no digest to record and so no acquisition. It is a
  # finding against where it lies, one while it stays unreadable, and the next pass reads
  # it again.
  defp unreadable(location, reason) do
    open? =
      Repo.exists?(from f in Finding, where: f.location == ^location and is_nil(f.cleared_at))

    unless open? do
      Ingest.record_finding(%{
        stage: :acquire,
        kind: "library_file_unreadable",
        permanent: false,
        detail: %{reason: inspect(reason)},
        location: location
      })
    end

    :unreadable
  end

  # --- A recorded file at no path ---------------------------------------------------

  # §4.9: a placed file's holding stays, recorded as having lost its file, once. One not
  # yet placed leaves nothing in the catalog.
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

  # What the pass established answers what was found about the file: it came back, it
  # turned up elsewhere, or it is gone before anything was made of it. Answered by the
  # deployment, which is who found it out.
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

  # --- Examination ------------------------------------------------------------------

  defp examine(root, acquisition) do
    Ingest.isolated(:acquire, %{acquisition_id: acquisition.id}, fn ->
      examine_now(root, acquisition)
    end)
  end

  defp examine_now(root, acquisition) do
    case read_bytes(acquisition) do
      {:ok, identified} ->
        case Category.decide(identified, root.path, acquisition.inbox_path) do
          %{category: nil} ->
            undecided(acquisition, "category_undecided", %{
              format: identified.format,
              media_class: to_string(identified.media_class)
            })

          decided ->
            acquisition
            |> Acquisition.identified_changeset(Map.merge(identified, decided))
            |> Repo.update!()

            :identified
        end

      {:error, {kind, detail}} ->
        undecided(acquisition, kind, detail)
    end
  end

  # What a previous pass read from the same file, where there was one: the file has the
  # size and modification time it was measured with, so what its bytes are has not
  # changed, and what is looked at again is the evidence around it.
  defp read_bytes(%Acquisition{format: format} = acquisition) when is_binary(format),
    do: {:ok, Map.take(acquisition, Acquisition.read_fields())}

  defp read_bytes(acquisition) do
    with {:ok, identified} <- Identify.identify(acquisition) do
      acquisition |> Acquisition.examined_changeset(identified) |> Repo.update!()
      {:ok, identified}
    end
  end

  # One open finding of a kind per file: the file is looked at again on every pass, and
  # saying the same thing about it on each adds nothing a person has to act on.
  defp undecided(acquisition, kind, detail) do
    open? =
      Repo.exists?(
        from f in Finding,
          where: f.acquisition_id == ^acquisition.id,
          where: f.stage == :examine and f.kind == ^kind and is_nil(f.cleared_at)
      )

    unless open? do
      Ingest.record_finding(%{
        stage: :examine,
        kind: kind,
        permanent: false,
        detail: detail,
        acquisition_id: acquisition.id
      })
    end

    :undecided
  end
end
