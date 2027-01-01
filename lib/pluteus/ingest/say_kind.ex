defmodule Pluteus.Ingest.SayKind do
  @moduledoc "What a person says undecided files are, for any number of files at once."

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.SaidCover
  alias Pluteus.Ingest.SayKind.Run
  alias Pluteus.Ingest.SayKind.SaidFile
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Library.Surroundings
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Workers.SayKinds

  @undecided "category_undecided"
  @unreadable "library_file_unreadable"
  @topic "said_kinds"

  @typedoc "How far a run has come."
  @type progress :: %{
          id: Ecto.UUID.t(),
          kind: String.t(),
          principal_id: Ecto.UUID.t(),
          total: pos_integer(),
          added: non_neg_integer(),
          refused: non_neg_integer(),
          left: non_neg_integer(),
          state: :running | :stopping | :stopped | :finished,
          started_at: DateTime.t(),
          stopped_at: DateTime.t() | nil,
          finished_at: DateTime.t() | nil
        }

  @typedoc "A file refused, why, and the finding still open about it."
  @type refused :: %{
          acquisition_id: Ecto.UUID.t(),
          finding_id: Ecto.UUID.t() | nil,
          root: String.t() | nil,
          path: String.t(),
          reason: String.t()
        }

  @doc "The kinds a person can say every one of these undecided files is, in the order they are offered."
  @spec kinds([Ecto.UUID.t()]) :: [String.t()]
  def kinds(finding_ids) do
    from([f, a] in undecided(finding_ids),
      distinct: true,
      select:
        type(fragment("coalesce(?, ?->>'media_class')", a.media_class, f.detail), a.media_class)
    )
    |> Repo.all()
    |> Enum.map(&Registry.said_kinds/1)
    |> in_every()
  end

  defp in_every([]), do: []

  defp in_every([kinds | others]),
    do: Enum.filter(kinds, fn kind -> Enum.all?(others, &(kind in &1)) end)

  @doc "Starts saying a kind of every one of these files still undecided, or returns the run already saying it."
  @spec start(Ecto.UUID.t(), String.t(), [Ecto.UUID.t()]) ::
          {:ok, progress()}
          | {:error, :none_open | :not_sayable | {:underway, [Ecto.UUID.t(), ...]}}
  def start(principal_id, kind, finding_ids) do
    started =
      Repo.transaction(fn ->
        cond do
          not Repo.exists?(undecided(finding_ids)) -> Repo.rollback(:none_open)
          kind not in kinds(finding_ids) -> Repo.rollback(:not_sayable)
          true -> start_run(principal_id, kind, finding_ids)
        end
      end)

    case started do
      {:ok, run_id} ->
        {:ok, _job} = Oban.insert(SayKinds.new(%{}))
        broadcast(run_id)
        {:ok, progress(run_id)}

      {:error, {:underway, [{run_id, ^kind}]}} ->
        {:ok, progress(run_id)}

      {:error, {:underway, runs}} ->
        {:error, {:underway, for({run_id, _kind} <- runs, do: run_id)}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp start_run(principal_id, kind, finding_ids) do
    run = Repo.insert!(%Run{kind: kind, principal_id: principal_id, total: 0})

    files =
      from [f, a] in undecided(finding_ids),
        windows: [
          in_path_order: [order_by: [asc_nulls_first: a.root, asc: a.inbox_path, asc: f.id]]
        ],
        select: %{
          run_id: type(^run.id, UUIDv7),
          position: over(row_number(), :in_path_order),
          acquisition_id: a.id,
          finding_id: f.id
        }

    case Repo.insert_all(SaidFile, files, on_conflict: :nothing) do
      {0, _} ->
        Repo.rollback({:underway, underway(finding_ids)})

      {total, _} ->
        run |> Ecto.Changeset.change(total: total) |> Repo.update!()
        run.id
    end
  end

  defp underway(finding_ids) do
    Repo.all(
      from r in Run,
        join: s in SaidFile,
        on: s.run_id == r.id,
        where: is_nil(s.outcome) and s.finding_id in ^finding_ids,
        distinct: true,
        order_by: r.id,
        select: {r.id, r.kind}
    )
  end

  defp undecided(finding_ids) do
    from f in Finding,
      join: a in Acquisition,
      on: a.id == f.acquisition_id,
      where: f.id in ^finding_ids,
      where: f.kind == @undecided and is_nil(f.cleared_at)
  end

  @doc "Stops a run: what was added stays added, and the files not reached keep their findings."
  @spec stop(Ecto.UUID.t()) :: :ok
  def stop(run_id) do
    now = DateTime.utc_now()

    {:ok, :ok} =
      Repo.transaction(fn ->
        Repo.update_all(
          from(r in Run,
            where: r.id == ^run_id and is_nil(r.finished_at) and is_nil(r.stopped_at)
          ),
          set: [stopped_at: now, updated_at: now]
        )

        Repo.update_all(
          from(s in SaidFile,
            where: s.run_id == ^run_id and is_nil(s.outcome) and is_nil(s.said_at)
          ),
          set: [outcome: :left, ended_at: now]
        )

        finish_ended()
      end)

    broadcast(run_id)
  end

  @doc "How far one run has come."
  @spec progress(Ecto.UUID.t()) :: progress()
  def progress(run_id), do: Run |> Repo.get!(run_id) |> List.wrap() |> counted() |> hd()

  @doc "How far each of the latest runs has come, newest first."
  @spec runs(pos_integer()) :: [progress()]
  def runs(limit),
    do: from(r in Run, order_by: [desc: r.id], limit: ^limit) |> Repo.all() |> counted()

  defp counted(runs) do
    ids = Enum.map(runs, & &1.id)

    ended =
      from(s in SaidFile,
        where: s.run_id in ^ids and not is_nil(s.outcome),
        group_by: [s.run_id, s.outcome],
        select: {{s.run_id, s.outcome}, count()}
      )
      |> Repo.all()
      |> Map.new()

    for run <- runs do
      %{
        id: run.id,
        kind: run.kind,
        principal_id: run.principal_id,
        total: run.total,
        added: Map.get(ended, {run.id, :added}, 0),
        refused: Map.get(ended, {run.id, :refused}, 0),
        left: Map.get(ended, {run.id, :left}, 0),
        state: state(run),
        started_at: run.inserted_at,
        stopped_at: run.stopped_at,
        finished_at: run.finished_at
      }
    end
  end

  defp state(%Run{stopped_at: nil, finished_at: nil}), do: :running
  defp state(%Run{stopped_at: nil}), do: :finished
  defp state(%Run{finished_at: nil}), do: :stopping
  defp state(%Run{}), do: :stopped

  @doc "A page of the files a run refused, in path order."
  @spec refused(Ecto.UUID.t(), keyword()) :: [refused()]
  def refused(run_id, opts) do
    Repo.all(
      from s in SaidFile,
        join: a in Acquisition,
        on: a.id == s.acquisition_id,
        where: s.run_id == ^run_id and s.outcome == :refused,
        order_by: s.position,
        limit: ^Keyword.fetch!(opts, :limit),
        offset: ^Keyword.get(opts, :offset, 0),
        select: %{
          acquisition_id: a.id,
          finding_id: s.finding_id,
          root: a.root,
          path: a.inbox_path,
          reason: s.reason
        }
    )
  end

  @doc "How many files a run refused for each reason."
  @spec refusals(Ecto.UUID.t()) :: %{String.t() => pos_integer()}
  def refusals(run_id) do
    from(s in SaidFile,
      where: s.run_id == ^run_id and s.outcome == :refused,
      group_by: s.reason,
      select: {s.reason, count()}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc "Subscribes the caller to `{:said_kind, run_id}` whenever a run starts, moves or ends."
  @spec subscribe() :: :ok
  def subscribe, do: Phoenix.PubSub.subscribe(Pluteus.PubSub, @topic)

  defp broadcast(run_id),
    do: Phoenix.PubSub.broadcast(Pluteus.PubSub, @topic, {:said_kind, run_id})

  @doc "One round over the files still to be said, for as long as its budget lasts, and whether another would find more to do."
  @spec round() :: :more | :waiting | :done
  def round, do: Surroundings.remembered(Library.roots(), &say_among/1)

  defp say_among(roots) do
    {mounted, unmounted} = Enum.split_with(roots, &Library.mounted?/1)
    settings = Application.fetch_env!(:pluteus, __MODULE__)
    settle_said(SaidFile)

    round =
      say_in_turns(%{
        roots: Map.new(mounted, &{&1.name, &1}),
        at_once: Keyword.fetch!(settings, :at_once),
        deadline: System.monotonic_time(:second) + Keyword.fetch!(settings, :round_seconds),
        after: nil,
        arriving_in: [],
        outcomes: [],
        failures: []
      })

    :ok = finish_ended()
    raise_first(round.failures)
    for root <- unmounted, waiting_in?(root), do: Library.ensure_mounted!(root)

    cond do
      not Repo.exists?(from r in Run, where: is_nil(r.finished_at)) -> :done
      Enum.any?(round.outcomes, &(&1 in [:said, :refused])) and Repo.exists?(unsaid()) -> :more
      true -> :waiting
    end
  end

  defp say_in_turns(round) do
    case next_files(round) do
      [] ->
        round

      files ->
        round = say_each(files, round)

        if System.monotonic_time(:second) >= round.deadline, do: round, else: say_in_turns(round)
    end
  end

  defp say_each(files, round) do
    attempts = Enum.map(files, &attempt(fn -> say(&1, round.roots) end))
    outcomes = Enum.zip(files, attempts)
    said = for {{_file, _run, acquisition}, {:done, :said}} <- outcomes, do: acquisition.id
    placed = attempt(fn -> Place.place_due(Ingest.inbox(), said) end)
    settle_said(from s in SaidFile, where: s.acquisition_id in ^said)

    for run_id <- files |> Enum.map(fn {_file, run, _acquisition} -> run.id end) |> Enum.uniq(),
        do: broadcast(run_id)

    {last, _run, _acquisition} = List.last(files)

    %{
      round
      | after: {last.run_id, last.position},
        arriving_in:
          for({{_file, _run, a}, {:done, :arriving}} <- outcomes, uniq: true, do: folder(a)) ++
            round.arriving_in,
        outcomes: Enum.uniq(for({:done, outcome} <- attempts, do: outcome) ++ round.outcomes),
        failures: round.failures ++ failures([placed | attempts])
    }
  end

  defp folder(%Acquisition{root: root, inbox_directory: directory}), do: "#{root}:#{directory}"

  defp unsaid, do: from(s in SaidFile, where: is_nil(s.outcome) and is_nil(s.said_at))

  defp next_files(%{roots: roots, arriving_in: arriving_in, at_once: at_once} = round) do
    from(s in unsaid(),
      join: r in Run,
      on: r.id == s.run_id,
      join: a in Acquisition,
      on: a.id == s.acquisition_id,
      where: is_nil(a.root) or a.root in ^Map.keys(roots),
      where: fragment("concat(?, ':', ?)", a.root, a.inbox_directory) not in ^arriving_in,
      order_by: [s.run_id, s.position],
      limit: ^at_once,
      select: {s, r, a}
    )
    |> beyond(round.after)
    |> Repo.all()
  end

  defp beyond(files, nil), do: files

  defp beyond(files, {run_id, position}) do
    from s in files,
      where: s.run_id > ^run_id or (s.run_id == ^run_id and s.position > ^position)
  end

  defp waiting_in?(%Library.Root{name: name}) do
    Repo.exists?(
      from s in unsaid(),
        join: a in Acquisition,
        on: a.id == s.acquisition_id,
        where: a.root == ^name
    )
  end

  defp say({file, run, acquisition}, roots) do
    root = acquisition.root && Map.fetch!(roots, acquisition.root)

    with :ok <- still_undecided(acquisition),
         :ok <- settled(root, acquisition),
         {:ok, describes} <- described(run.kind, acquisition) do
      {:ok, outcome} = Repo.transaction(fn -> said(file, run, root, acquisition, describes) end)
      outcome
    else
      {:refused, reason} -> refuse(file, file.finding_id, reason)
      later when later in [:arriving, :waiting] -> later
    end
  end

  defp still_undecided(acquisition) do
    cond do
      gone?(acquisition) -> {:refused, "gone"}
      Repo.exists?(open_about(acquisition)) -> :ok
      true -> {:refused, "no_longer_open"}
    end
  end

  defp gone?(%Acquisition{state: :vanished}), do: true

  defp gone?(%Acquisition{root: root, inbox_released_at: released}),
    do: root != nil and released != nil

  defp open_about(acquisition) do
    from f in Finding,
      where: f.acquisition_id == ^acquisition.id,
      where: f.kind == @undecided and is_nil(f.cleared_at)
  end

  defp settled(nil, _acquisition), do: :ok

  defp settled(root, %Acquisition{inbox_directory: directory}) do
    Surroundings.once(root, {:settled, directory}, fn ->
      cond do
        Place.library_directory_settled?(root, directory) -> :ok
        unreadable_in?(root, directory) -> {:refused, "unreadable_beside"}
        true -> :arriving
      end
    end)
  end

  defp unreadable_in?(root, directory) do
    within = Storage.library_location(root.name, "")

    from(f in Finding,
      where: f.kind == @unreadable and is_nil(f.cleared_at),
      where: fragment("starts_with(?, ?)", f.location, ^within),
      select: f.location
    )
    |> Repo.all()
    |> Enum.any?(&(&1 |> String.replace_prefix(within, "") |> Path.dirname() == directory))
  end

  defp described(kind, acquisition) do
    if kind == SaidCover.kind(), do: uncovered(acquisition), else: {:ok, []}
  end

  defp uncovered(acquisition) do
    case SaidCover.describes(acquisition) do
      {:ok, held} -> unclaimed(held)
      {:error, :holding_arriving} -> :waiting
      {:error, {:several_holdings, _releases}} -> {:refused, "several_holdings"}
      {:error, reason} -> {:refused, Atom.to_string(reason)}
    end
  end

  defp unclaimed(held) do
    claimed =
      Repo.all(
        from s in SaidFile,
          where: is_nil(s.outcome) and not is_nil(s.said_at),
          select: s.describes
      )

    case held -- List.flatten(claimed) do
      [] -> :waiting
      free -> {:ok, free}
    end
  end

  defp said(file, run, root, acquisition, describes) do
    now = DateTime.utc_now()

    claim =
      from s in only(file),
        where: is_nil(s.outcome) and is_nil(s.said_at)

    case Repo.update_all(claim, set: [said_at: now, describes: describes]) do
      {1, _} ->
        said =
          acquisition
          |> Acquisition.said_changeset(run.kind, run.principal_id, now)
          |> Repo.update!()

        for finding <- Repo.all(open_about(acquisition)),
            do: {:ok, _cleared} = Ingest.clear_finding(finding.id, run.principal_id, now)

        if root, do: Adopt.examine(root, said)
        :said

      {0, _} ->
        :stopped
    end
  end

  defp only(%SaidFile{run_id: run_id, position: position}),
    do: from(s in SaidFile, where: s.run_id == ^run_id and s.position == ^position)

  defp refuse(file, finding_id, reason) do
    Repo.update_all(from(s in only(file), where: is_nil(s.outcome)),
      set: [
        outcome: :refused,
        reason: reason,
        finding_id: finding_id,
        ended_at: DateTime.utc_now()
      ]
    )

    :refused
  end

  defp settle_said(files) do
    open =
      from f in Finding,
        where: f.acquisition_id == parent_as(:file).acquisition_id and is_nil(f.cleared_at),
        where: f.stage in [:acquire, :examine, :identify, :place],
        order_by: f.id,
        limit: 1

    said =
      Repo.all(
        from s in files,
          as: :file,
          join: a in Acquisition,
          on: a.id == s.acquisition_id,
          left_lateral_join: f in subquery(open),
          on: true,
          where: is_nil(s.outcome) and not is_nil(s.said_at),
          select: {s, a, f}
      )

    for {file, acquisition, finding} <- said, do: settle(file, acquisition, finding)
    :ok
  end

  defp settle(file, %Acquisition{state: state}, _finding) when state in [:placed, :superseded] do
    Repo.update_all(only(file), set: [outcome: :added, ended_at: DateTime.utc_now()])
  end

  defp settle(file, acquisition, finding) do
    cond do
      gone?(acquisition) -> refuse(file, nil, "gone")
      finding != nil -> refuse(file, finding.id, finding.kind)
      true -> :waiting
    end
  end

  defp finish_ended do
    now = DateTime.utc_now()
    open = from s in SaidFile, where: s.run_id == parent_as(:run).id and is_nil(s.outcome)

    {_count, finished} =
      Repo.update_all(
        from(r in Run,
          as: :run,
          where: is_nil(r.finished_at) and not exists(open),
          select: r.id
        ),
        set: [finished_at: now, updated_at: now]
      )

    Enum.each(finished, &broadcast/1)
  end

  defp attempt(fun) do
    {:done, fun.()}
  rescue
    error -> {:failed, error, __STACKTRACE__}
  end

  defp failures(attempts),
    do: for({:failed, error, stacktrace} <- attempts, do: {error, stacktrace})

  defp raise_first([]), do: :ok

  defp raise_first([{error, stacktrace} | _others] = failures) do
    for {error, stacktrace} <- failures,
        do: Logger.error("saying a kind: " <> Exception.format(:error, error, stacktrace))

    reraise error, stacktrace
  end
end
