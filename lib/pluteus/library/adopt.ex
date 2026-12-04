defmodule Pluteus.Library.Adopt do
  @moduledoc """
  The pass that adopts files where they lie in the library roots ([spec-04] §4.8).

  Each mounted root is walked by the inbox's own rules (§4.1): what the registry
  ignores, a symbolic link and anything that is not a regular file is held back. A
  settled file at a path no acquisition records is measured where it lies — its size,
  its digest and its modification time — recorded with its root, and examined where it
  lies: identified (§5), and its category decided from the evidence around it (§6.3),
  the path among it. One nothing decides stays undecided, as a finding, and is looked
  at again on every pass, so a document put beside it, or the tool maintaining the
  root filing it somewhere that says what it is, is what answers it.

  Nothing here moves, copies, writes or removes anything in a root. Placement,
  normalization and analysis then take an adopted file as they take one from the
  inbox.

  A root whose sentinel is absent is not walked. Every other root is, and the pass then
  raises naming each one it could not read, so a share that is late fails the job
  loudly and holds nothing else back.
  """

  import Ecto.Query, only: [from: 2]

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

  @doc """
  One pass over every configured root.

  Options:

    * `:now` — the moment of the pass, against which settling is measured.
    * `:settle_seconds` — how long a file must be seen unchanged.
    * `:budget_seconds` — how long the pass may spend starting adoptions; a settled new
      file reached after it is `:deferred` to the next pass.

  Returns, per root walked, what the pass did with every file it looked at and what it
  held back.
  """
  @spec pass(keyword()) :: %{String.t() => map()}
  def pass(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    settle =
      Keyword.get_lazy(opts, :settle_seconds, fn ->
        :pluteus |> Application.fetch_env!(Ingest) |> Keyword.fetch!(:settle_seconds)
      end)

    budget =
      Keyword.get_lazy(opts, :budget_seconds, fn ->
        :pluteus |> Application.fetch_env!(Library) |> Keyword.fetch!(:adopt_budget_seconds)
      end)

    deadline = System.monotonic_time(:second) + budget
    {mounted, unmounted} = Enum.split_with(Library.roots(), &Library.mounted?/1)

    walked = Map.new(mounted, &{&1.name, pass_root(&1, now, settle, deadline)})

    Enum.each(unmounted, &Library.ensure_mounted!/1)
    walked
  end

  defp pass_root(%Root{} = root, now, settle, deadline) do
    %{candidates: candidates, held_back: held_back} = Ingest.walk(root.path)
    current = current(root)

    files =
      Enum.map(candidates, fn {relative, stat} ->
        {relative, file(root, relative, stat, Map.get(current, relative), now, settle, deadline)}
      end)

    %{files: files, held_back: held_back}
  end

  # The acquisition of each path the root holds a file at now: one whose file has not
  # been replaced since (§4.9).
  defp current(root) do
    from(a in Acquisition,
      where: a.root == ^root.name and is_nil(a.inbox_released_at)
    )
    |> Repo.all()
    |> Map.new(&{&1.inbox_path, &1})
  end

  # A file at a path no acquisition records is adopted once it has settled, while the
  # pass is within its budget.
  defp file(root, relative, stat, nil, now, settle, deadline) do
    cond do
      not settled?(root, relative, stat, now, settle) -> :unsettled
      System.monotonic_time(:second) >= deadline -> :deferred
      true -> adopt(root, relative, stat)
    end
  end

  # A file at a recorded path with the size and modification time recorded is the file
  # adopted there. One nothing decided yet is looked at again.
  defp file(root, _relative, stat, %Acquisition{} = acquisition, _now, _settle, _deadline)
       when stat.size == acquisition.size and stat.mtime == acquisition.mtime do
    cond do
      acquisition.state != :stored -> :unchanged
      held_back?(acquisition) -> :held_back
      true -> examine(root, acquisition)
    end
  end

  defp file(_root, _relative, _stat, %Acquisition{}, _now, _settle, _deadline), do: :changed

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

  # §4.8: measured where it lies, then recorded, then examined where it lies. A file that
  # changed while it was being read is not the file the digest is of, and waits for the
  # next pass to settle again.
  defp adopt(root, relative, stat) do
    source = Path.join(root.path, relative)
    location = Storage.library_location(root.name, relative)

    case Storage.digest_file(source, :sha256) do
      {:ok, digest} ->
        case File.stat(source, time: :posix) do
          {:ok, %File.Stat{size: size, mtime: mtime}}
          when size == stat.size and mtime == stat.mtime ->
            record(root, relative, location, %{size: size, mtime: mtime, digest: digest})

          _changed_or_gone ->
            :unsettled
        end

      {:error, reason} ->
        unreadable(location, reason)
    end
  end

  defp record(root, relative, location, measured) do
    acquisition =
      %{
        id: UUIDv7.generate(),
        root: root.name,
        inbox_path: relative,
        location: location,
        size: measured.size,
        mtime: measured.mtime,
        digest: measured.digest,
        digest_algorithm: "sha-256"
      }
      |> Acquisition.adopted_changeset()
      |> Repo.insert!()

    Repo.delete_all(from s in Sighting, where: s.root == ^root.name and s.path == ^relative)

    # spec-01 §11.1's "a file arriving", as the inbox announces one: the household's
    # library gained a file, whether or not anything yet says what it is.
    {:ok, _event} =
      PlatformEvents.record("acquired", {:acquisition, acquisition.id}, Principals.system!().id)

    {:adopted, examine(root, acquisition)}
  end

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
  # saying the same thing about it every hour adds nothing a person has to act on.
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
