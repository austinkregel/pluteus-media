defmodule Pluteus.Ingest do
  @moduledoc "The path from a file appearing in the inbox to a holding."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Category
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Forensics
  alias Pluteus.Ingest.Identify
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Sighting
  alias Pluteus.Lifecycle
  alias Pluteus.PlatformEvents
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage

  @layout ~r|\A[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z|

  @doc "The inbox the household writes to."
  @spec inbox() :: Path.t()
  def inbox, do: config(:inbox)

  @doc "One pass of the acquire stage over an inbox."
  @spec acquire(Path.t(), keyword()) :: map()
  def acquire(inbox, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    settle = Keyword.get_lazy(opts, :settle_seconds, fn -> config(:settle_seconds) end)

    recovered = Enum.map(in_progress(), &recover(&1, inbox, now))
    %{candidates: candidates, held_back: held_back} = walk(inbox)

    outcomes =
      Enum.map(candidates, fn {relative, stat} ->
        {relative, acquire_file(inbox, relative, stat, now, settle)}
      end)

    %{recovered: recovered, files: outcomes, held_back: held_back}
  end

  @doc "What the inbox is holding back and why."
  @spec held_back(Path.t()) :: [{String.t(), atom()}]
  def held_back(inbox), do: walk(inbox).held_back

  @doc "One pass of the identify stage: every stored acquisition not yet identified and with no uncleared finding."
  @spec identify_due(Path.t()) :: [{Ecto.UUID.t(), :identified | :finding}]
  def identify_due(inbox) do
    blocked =
      from f in Finding,
        where: f.stage == :identify and is_nil(f.cleared_at),
        select: f.acquisition_id

    from(a in Acquisition,
      where: is_nil(a.root),
      where: a.state == :stored,
      where: a.id not in subquery(blocked)
    )
    |> Repo.all()
    |> Enum.map(&{&1.id, identify(&1, inbox)})
  end

  @doc "Records a finding for each file under primary storage that no acquisition or asset accounts for."
  @spec find_stray_bytes(DateTime.t()) :: non_neg_integer()
  def find_stray_bytes(now \\ DateTime.utc_now()) do
    found = laid_out(Storage.root())

    accounted =
      MapSet.new(
        Repo.all(from(a in Acquisition, where: a.location in ^found, select: a.location)) ++
          Repo.all(from(a in Asset, where: a.location in ^found, select: a.location))
      )

    stray = Enum.reject(found, &MapSet.member?(accounted, &1))

    rows =
      Enum.map(stray, fn location ->
        %{
          id: UUIDv7.generate(),
          stage: :acquire,
          kind: "bytes_without_a_record",
          permanent: true,
          detail: %{},
          location: location,
          recorded_at: now,
          inserted_at: now,
          updated_at: now
        }
      end)

    record_stray(rows)
  end

  @per_statement 1_000

  defp record_stray(rows) do
    rows
    |> Enum.chunk_every(@per_statement)
    |> Enum.reduce(0, fn batch, recorded ->
      {count, _} =
        Repo.insert_all(Finding, batch,
          on_conflict: :nothing,
          conflict_target:
            {:unsafe_fragment, "(location) WHERE location IS NOT NULL AND cleared_at IS NULL"}
        )

      recorded + count
    end)
  end

  @doc "The location of an identifier's bytes, derived from the identifier alone."
  @spec location_for(Ecto.UUID.t()) :: String.t()
  def location_for(id) do
    hex = String.replace(id, "-", "")
    "#{String.slice(hex, -2, 2)}/#{String.slice(hex, -4, 2)}/#{id}"
  end

  @doc "Every uncleared finding."
  @spec open_findings() :: [Finding.t()]
  def open_findings,
    do: Repo.all(from f in Finding, where: is_nil(f.cleared_at), order_by: f.recorded_at)

  @doc "How many findings are uncleared."
  @spec open_finding_count() :: non_neg_integer()
  def open_finding_count,
    do: Repo.aggregate(from(f in Finding, where: is_nil(f.cleared_at)), :count)

  @doc "Every uncleared finding recorded against one input."
  @spec open_findings_for_input(Ecto.UUID.t()) :: [Finding.t()]
  def open_findings_for_input(input_id) do
    Repo.all(
      from f in Finding,
        where: f.input_id == ^input_id and is_nil(f.cleared_at),
        order_by: f.recorded_at
    )
  end

  @spec findings_for_acquisition(Ecto.UUID.t()) :: [Finding.t()]
  def findings_for_acquisition(acquisition_id) do
    Repo.all(
      from f in Finding, where: f.acquisition_id == ^acquisition_id, order_by: f.recorded_at
    )
  end

  @doc "Clears a finding, asking for its subject to be tried again."
  @spec clear_finding(Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Finding.t()} | {:error, Ecto.Changeset.t()}
  def clear_finding(finding_id, principal_id, now \\ DateTime.utc_now()) do
    Finding
    |> Repo.get!(finding_id)
    |> Finding.clear_changeset(principal_id, now)
    |> Repo.update()
  end

  @doc "Runs one item's work for a stage, recording an exception against the item as a finding."
  @spec isolated(atom(), map(), (-> result)) :: result | {:crashed, String.t()}
        when result: term()
  def isolated(stage, subject, fun) do
    fun.()
  rescue
    exception ->
      message = Exception.format(:error, exception, __STACKTRACE__)

      record_finding(
        Map.merge(subject, %{
          stage: stage,
          kind: "crashed",
          permanent: false,
          detail: %{exception: message}
        })
      )

      {:crashed, message}
  end

  @doc "Whether any outcome in a pass is a crash."
  @spec crashed?(Enumerable.t()) :: boolean()
  def crashed?(outcomes), do: Enum.any?(outcomes, &match?({_item, {:crashed, _}}, &1))

  @spec record_finding(map()) :: Finding.t()
  def record_finding(attrs) do
    attrs = Map.put_new(attrs, :recorded_at, DateTime.utc_now())
    %Finding{} |> Finding.changeset(attrs) |> Repo.insert!()
  end

  @spec get_acquisition!(Ecto.UUID.t()) :: Acquisition.t()
  def get_acquisition!(id), do: Repo.get!(Acquisition, id)

  @spec acquisitions_from(String.t()) :: [Acquisition.t()]
  def acquisitions_from(inbox_path) do
    Repo.all(
      from a in Acquisition,
        where: is_nil(a.root) and a.inbox_path == ^inbox_path,
        order_by: a.id
    )
  end

  @doc "Every regular file under a directory that the inbox rules admit, and everything it holds back with why."
  @spec walk(Path.t()) :: %{
          candidates: [{String.t(), File.Stat.t()}],
          held_back: [{String.t(), atom()}]
        }
  def walk(directory) do
    %{candidates: candidates, held_back: held_back} =
      walk(directory, "", %{candidates: [], held_back: []})

    %{candidates: Enum.reverse(candidates), held_back: Enum.reverse(held_back)}
  end

  defp walk(inbox, relative_dir, acc) do
    inbox
    |> Path.join(relative_dir)
    |> File.ls!()
    |> Enum.sort()
    |> Enum.reduce(acc, fn name, acc ->
      relative = if relative_dir == "", do: name, else: Path.join(relative_dir, name)
      visit(inbox, relative, File.lstat!(Path.join(inbox, relative), time: :posix), acc)
    end)
  end

  defp visit(_inbox, relative, %File.Stat{type: :symlink}, acc),
    do: hold_back(acc, relative, :symbolic_link)

  defp visit(inbox, relative, %File.Stat{type: :directory}, acc) do
    if Registry.ignored?(Path.join(relative, "_")),
      do: hold_back(acc, relative, :ignored),
      else: walk(inbox, relative, acc)
  end

  defp visit(_inbox, relative, %File.Stat{type: :regular} = stat, acc) do
    if Registry.ignored?(relative),
      do: hold_back(acc, relative, :ignored),
      else: %{acc | candidates: [{relative, stat} | acc.candidates]}
  end

  defp visit(_inbox, relative, %File.Stat{}, acc),
    do: hold_back(acc, relative, :not_a_regular_file)

  defp hold_back(acc, relative, reason),
    do: %{acc | held_back: [{relative, reason} | acc.held_back]}

  defp acquire_file(inbox, relative, stat, now, settle) do
    source = Path.join(inbox, relative)

    cond do
      not settled?(relative, stat, now, settle) ->
        :unsettled

      in_progress?(relative) ->
        :in_progress

      already_acquired?(relative, source) ->
        :ok = File.rm(source)
        Repo.delete_all(from s in Sighting, where: s.inbox_path == ^relative)
        :already_acquired

      true ->
        acquire_new(inbox, source, relative, stat)
    end
  end

  defp in_progress?(relative) do
    Repo.exists?(
      from a in Acquisition,
        where: is_nil(a.root),
        where: a.inbox_path == ^relative and is_nil(a.inbox_released_at)
    )
  end

  defp settled?(relative, stat, now, settle) do
    case Repo.get(Sighting, relative) do
      %Sighting{size: size, mtime: mtime, seen_at: seen_at}
      when size == stat.size and mtime == stat.mtime ->
        DateTime.diff(now, seen_at, :second) >= settle

      _changed_or_unseen ->
        Repo.insert!(
          %Sighting{inbox_path: relative, size: stat.size, mtime: stat.mtime, seen_at: now},
          on_conflict: {:replace, [:size, :mtime, :seen_at]},
          conflict_target: :inbox_path
        )

        false
    end
  end

  defp already_acquired?(relative, source) do
    case Storage.digest_file(source, :sha256) do
      {:ok, digest} ->
        from(a in Acquisition,
          where: is_nil(a.root),
          where: a.inbox_path == ^relative and a.digest == ^digest,
          where: a.state in [:stored, :identified, :placed]
        )
        |> Repo.all()
        |> Enum.any?(&holding_live?/1)

      {:error, _unreadable} ->
        false
    end
  end

  defp holding_live?(%Acquisition{state: :placed, digital_item_id: digital_item_id}),
    do: match?({:live, _}, Lifecycle.state(digital_item_id))

  defp holding_live?(%Acquisition{}), do: true

  defp acquire_new(inbox, source, relative, stat) do
    id = UUIDv7.generate()

    acquisition =
      %{id: id, inbox_path: relative, location: location_for(id)}
      |> Acquisition.recorded_changeset()
      |> Repo.insert!()

    Repo.delete_all(from s in Sighting, where: s.inbox_path == ^relative)

    {:ok, _event} =
      PlatformEvents.record("acquired", {:acquisition, acquisition.id}, Principals.system!().id)

    {:acquired,
     isolated(:acquire, %{acquisition_id: acquisition.id}, fn ->
       examine(inbox, acquisition, source, stat)
     end)
     |> tag_crash(acquisition.id)}
  end

  defp examine(inbox, acquisition, source, stat, take \\ &place_bytes/4) do
    case read_bytes(acquisition, source) do
      {:ok, identified} ->
        decide(inbox, acquisition, source, stat, identified, take)

      {:error, {kind, detail}} ->
        undecided(acquisition, source, kind, detail)
    end
  end

  defp read_bytes(%Acquisition{format: format} = acquisition, _source) when is_binary(format),
    do: {:ok, Map.take(acquisition, Acquisition.read_fields())}

  defp read_bytes(acquisition, source) do
    with {:ok, identified} <- Identify.identify(acquisition, source) do
      acquisition |> Acquisition.examined_changeset(identified) |> Repo.update!()

      {:ok, identified}
    end
  end

  defp decide(inbox, acquisition, source, stat, identified, take) do
    case Category.decide(identified, inbox, acquisition.inbox_path) do
      %{category: nil} ->
        undecided(acquisition, source, "category_undecided", %{
          format: identified.format,
          media_class: to_string(identified.media_class)
        })

      {:error, {kind, detail}} ->
        undecided(acquisition, source, kind, detail)

      decided ->
        taken = take.(acquisition, source, stat, Map.merge(identified, decided))
        :ok = resolve_undecided(acquisition)
        taken
    end
  end

  defp taken_already(acquisition, inbox) do
    stored = acquisition |> release() |> measure()
    held = Storage.path(stored.location)

    with {:ok, identified} <- Identify.identify(stored),
         %{category: category} = decided when not is_nil(category) <-
           Category.decide(identified, inbox, stored.inbox_path) do
      taken = recorded(stored, Map.merge(identified, decided))
      :ok = resolve_undecided(stored)
      taken
    else
      {:error, {kind, detail}} -> undecided(stored, held, kind, detail)
      %{category: nil} -> undecided(stored, held, "category_undecided", %{})
    end
  end

  defp undecided(acquisition, path, kind, detail) do
    :ok = record_undecided(acquisition, path, kind, detail)
    {acquisition.id, :undecided}
  end

  @doc "Records that what a file is could not be decided, once per open kind against the acquisition."
  @spec record_undecided(Acquisition.t(), Path.t(), String.t(), map()) :: :ok
  def record_undecided(acquisition, path, kind, detail) do
    open =
      Repo.one(
        from f in Finding,
          where: f.acquisition_id == ^acquisition.id,
          where: f.stage == :examine and f.kind == ^kind and is_nil(f.cleared_at)
      )

    cond do
      open == nil ->
        record_finding(%{
          stage: :examine,
          kind: kind,
          permanent: false,
          detail: with_bytes(kind, path, detail),
          acquisition_id: acquisition.id
        })

      kind == "undecodable" and not is_map_key(open.detail, "bytes") ->
        open
        |> Ecto.Changeset.change(detail: with_bytes(kind, path, open.detail))
        |> Repo.update!()

      true ->
        open
    end

    :ok
  end

  defp with_bytes("undecodable", path, detail),
    do: Map.put(detail, "bytes", Forensics.examine(path))

  defp with_bytes(_kind, _path, detail), do: detail

  @doc "Clears what was found undecided about a file, now that its evidence decides it."
  @spec resolve_undecided(Acquisition.t()) :: :ok
  def resolve_undecided(acquisition) do
    system = Principals.system!().id

    open =
      Repo.all(
        from f in Finding,
          where: f.acquisition_id == ^acquisition.id,
          where: f.stage == :examine and is_nil(f.cleared_at),
          select: f.id
      )

    for id <- open, do: {:ok, _cleared} = clear_finding(id, system)
    :ok
  end

  defp tag_crash({:crashed, message}, id), do: {id, {:crashed, message}}
  defp tag_crash(outcome, _id), do: outcome

  defp place_bytes(acquisition, source, %File.Stat{links: links}, examined) when links > 1,
    do: copy_bytes(acquisition, source, examined)

  defp place_bytes(acquisition, source, _stat, examined) do
    case Storage.rename_in(source, acquisition.location) do
      :ok ->
        acquisition |> release() |> measure() |> recorded(examined)

      {:error, :exdev} ->
        copy_bytes(acquisition, source, examined)
    end
  end

  defp copy_bytes(acquisition, source, examined) do
    :ok = Storage.copy_in(source, acquisition.location)
    finish_copy(acquisition, source, examined)
  end

  defp finish_copy(acquisition, source, examined) do
    {:ok, at_source} = Storage.digest_file(source, :sha256)
    {:ok, copied} = Storage.digest(acquisition.location, :sha256)

    if at_source != copied do
      raise "copy of #{acquisition.inbox_path} to #{acquisition.location} differs from its source"
    end

    stored = measure(acquisition)
    outcome = recorded(stored, examined)
    :ok = File.rm(source)
    release(Repo.get!(Acquisition, stored.id))
    outcome
  end

  defp recorded(%Acquisition{state: :stored} = acquisition, examined) do
    acquisition |> Acquisition.identified_changeset(examined) |> Repo.update!()

    {acquisition.id, :identified}
  end

  defp recorded(acquisition, _examined), do: {acquisition.id, acquisition.state}

  defp release(acquisition) do
    acquisition
    |> Ecto.Changeset.change(inbox_released_at: DateTime.utc_now())
    |> Repo.update!()
  end

  defp measure(%Acquisition{state: :recorded} = acquisition) do
    {:ok, measured} = Storage.measure(acquisition.location)
    acquisition |> Acquisition.stored_changeset(measured) |> Repo.update!()
  end

  defp measure(acquisition), do: acquisition

  defp identify(acquisition, inbox) do
    isolated(:identify, %{acquisition_id: acquisition.id}, fn ->
      identify_now(acquisition, inbox)
    end)
  end

  defp identify_now(acquisition, inbox) do
    with {:ok, identified} <- Identify.identify(acquisition),
         {:ok, decided} <- category_decided(identified, inbox, acquisition.inbox_path) do
      acquisition
      |> Acquisition.identified_changeset(Map.merge(identified, decided))
      |> Repo.update!()

      :ok = resolve_undecided(acquisition)
      :identified
    else
      {:error, {kind, detail}} ->
        record_finding(%{
          stage: :identify,
          kind: kind,
          permanent: true,
          detail: with_bytes(kind, Storage.path(acquisition.location), detail),
          acquisition_id: acquisition.id
        })

        :finding
    end
  end

  defp category_decided(identified, inbox, relative) do
    case Category.decide(identified, inbox, relative) do
      %{category: category} = decided when is_binary(category) ->
        {:ok, decided}

      %{category: nil} ->
        {:error,
         {"category_undecided",
          %{format: identified.format, media_class: to_string(identified.media_class)}}}

      {:error, {_kind, _detail}} = undecidable ->
        undecidable
    end
  end

  defp in_progress do
    blocked =
      from f in Finding,
        where: f.stage == :acquire and is_nil(f.cleared_at) and not is_nil(f.acquisition_id),
        select: f.acquisition_id

    Repo.all(
      from a in Acquisition,
        where: is_nil(a.root),
        where: is_nil(a.inbox_released_at),
        where: a.id not in subquery(blocked),
        order_by: a.id
    )
  end

  defp recover(acquisition, inbox, now) do
    {acquisition.id,
     isolated(:acquire, %{acquisition_id: acquisition.id}, fn ->
       recover_now(acquisition, inbox, now)
     end)}
  end

  defp recover_now(acquisition, inbox, now) do
    source = Path.join(inbox, acquisition.inbox_path)
    at_source = match?({:ok, %File.Stat{type: :regular}}, File.lstat(source))
    at_location = Storage.exists?(acquisition.location)

    outcome =
      case {at_source, at_location} do
        {true, false} ->
          examine(inbox, acquisition, source, File.stat!(source))

        {true, true} ->
          examine(inbox, acquisition, source, File.stat!(source), &resume_copy/4)

        {false, true} ->
          taken_already(acquisition, inbox)

        {false, false} ->
          vanished(acquisition, now)
      end

    case outcome do
      {_id, result} -> result
      result -> result
    end
  end

  defp resume_copy(acquisition, source, _stat, examined) do
    {:ok, at_source} = Storage.digest_file(source, :sha256)
    {:ok, copied} = Storage.digest(acquisition.location, :sha256)

    if at_source == copied do
      finish_copy(acquisition, source, examined)
    else
      :ok = Storage.delete(acquisition.location)
      copy_bytes(acquisition, source, examined)
    end
  end

  defp vanished(acquisition, now) do
    acquisition
    |> Ecto.Changeset.change(state: :vanished, inbox_released_at: now)
    |> Repo.update!()

    record_finding(%{
      stage: :acquire,
      kind: "inbox_file_left_before_it_moved",
      permanent: true,
      acquisition_id: acquisition.id,
      recorded_at: now
    })

    :vanished
  end

  defp laid_out(root) do
    case File.ls(root) do
      {:ok, _} ->
        root
        |> Path.join("*/*/*")
        |> Path.wildcard(match_dot: false)
        |> Enum.map(&Path.relative_to(&1, root))
        |> Enum.filter(&Regex.match?(@layout, &1))

      {:error, :enoent} ->
        []
    end
  end

  defp config(key), do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)
end
