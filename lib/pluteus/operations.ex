defmodule Pluteus.Operations do
  @moduledoc "What the deployment is configured with and doing: its roots, ingest, scheduled passes, queues, corpora and sign-in."

  import Ecto.Query, only: [from: 2]

  alias Oban.Cron.Expression
  alias Pluteus.Assets
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Jobs
  alias Pluteus.Library
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Oidc
  alias Pluteus.Oidc.Registration
  alias Pluteus.Repo
  alias Pluteus.Storage

  @unfinished ~w(available scheduled executing retryable)

  @topic "operations"

  @job_events [
    [:oban, :job, :start],
    [:oban, :job, :stop],
    [:oban, :job, :exception],
    [:oban, :engine, :insert_job, :stop],
    [:oban, :engine, :insert_all_jobs, :stop],
    [:oban, :engine, :cancel_all_jobs, :stop]
  ]

  @type pass :: %{
          key: String.t(),
          worker: module(),
          args: map(),
          schedule: String.t(),
          next_at: DateTime.t() | :unknown,
          last_finished_at: DateTime.t() | nil,
          running: non_neg_integer(),
          waiting: non_neg_integer(),
          last_failure: %{at: DateTime.t(), error: String.t(), state: String.t()} | nil
        }

  @doc "Relays each job being inserted, started, finished, failed or cancelled to `subscribe/0`'s callers."
  @spec relay_job_events() :: :ok
  def relay_job_events,
    do: :ok = :telemetry.attach_many(@topic, @job_events, &__MODULE__.job_event/4, nil)

  @doc "Subscribes the caller to `:operations_changed` whenever a job changes."
  @spec subscribe() :: :ok
  def subscribe, do: Phoenix.PubSub.subscribe(Pluteus.PubSub, @topic)

  @doc false
  def job_event(_event, _measurements, _metadata, nil), do: announce_change()

  @doc "Tells `subscribe/0`'s callers that something the deployment does has changed."
  @spec announce_change() :: :ok
  def announce_change,
    do: Phoenix.PubSub.broadcast(Pluteus.PubSub, @topic, :operations_changed)

  @doc "Each configured library root, whether it is mounted, and its files by state."
  @spec roots() :: [map()]
  def roots do
    counts =
      from(a in Acquisition,
        where: not is_nil(a.root) and is_nil(a.inbox_released_at),
        group_by: [a.root, a.state],
        select: {a.root, a.state, count(a.id)}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), fn {_root, state, count} -> {state, count} end)

    missing =
      from(a in Acquisition,
        where: not is_nil(a.root) and not is_nil(a.missing_since),
        group_by: a.root,
        select: {a.root, count(a.id)}
      )
      |> Repo.all()
      |> Map.new()

    not_fingerprinted =
      from(a in Acquisition,
        where: not is_nil(a.root) and is_nil(a.inbox_released_at) and is_nil(a.digest),
        group_by: a.root,
        select: {a.root, count(a.id)}
      )
      |> Repo.all()
      |> Map.new()

    for root <- Library.roots() do
      %{
        not_fingerprinted: Map.get(not_fingerprinted, root.name, 0),
        name: root.name,
        path: root.path,
        mounted?: Library.mounted?(root),
        corruption_check_days:
          if(Assets.library_corruption_checks?(),
            do: div(root.verification_interval_seconds, 86_400)
          ),
        states: counts |> Map.get(root.name, []) |> Map.new(),
        missing: Map.get(missing, root.name, 0)
      }
    end
  end

  @doc "When whole library files are read each day, and the deployment's offset from UTC in minutes."
  @spec reading_hours() :: %{from: Time.t(), until: Time.t(), utc_offset_minutes: integer()}
  def reading_hours do
    {from, until} = ReadingHours.hours()
    %{from: from, until: until, utc_offset_minutes: ReadingHours.utc_offset_minutes()}
  end

  @doc "Where primary storage, the inbox and the corpora are, and what the inbox holds back."
  @spec places() :: map()
  def places do
    %{
      storage: Storage.root(),
      inbox: Ingest.inbox(),
      corpora: Corpus.directory(),
      held_back: Ingest.held_back(Ingest.inbox())
    }
  end

  @doc "Acquisitions by state, split between the inbox and the library roots, and open findings by stage."
  @spec ingest() :: map()
  def ingest do
    states =
      from(a in Acquisition,
        where: is_nil(a.missing_since),
        group_by: [is_nil(a.root), a.state],
        select: {is_nil(a.root), a.state, count(a.id)}
      )
      |> Repo.all()

    findings =
      from(f in Finding,
        where: is_nil(f.cleared_at),
        group_by: f.stage,
        select: {f.stage, count(f.id)}
      )
      |> Repo.all()
      |> Map.new()

    %{
      inbox: for({true, state, count} <- states, into: %{}, do: {state, count}),
      library: for({false, state, count} <- states, into: %{}, do: {state, count}),
      findings: findings
    }
  end

  @doc "Every scheduled pass, when it next runs, when it last finished, and what of it is waiting or failed."
  @spec passes(DateTime.t()) :: [pass()]
  def passes(now \\ DateTime.utc_now()) do
    for {schedule, worker, opts} <- crontab() do
      args = opts |> Keyword.get(:args, %{}) |> stringified()
      jobs = jobs_of(worker, args)

      %{
        key: key(worker, args),
        worker: worker,
        args: args,
        schedule: schedule,
        next_at: schedule |> Expression.parse!() |> Expression.next_at(now),
        last_finished_at: last_finished_at(jobs),
        running: count_in(jobs, ["executing"]),
        waiting: count_in(jobs, ["available", "scheduled", "retryable"]),
        last_failure: last_failure(jobs)
      }
    end
  end

  @doc "Work that the scheduled passes queue, by worker: how much is running, waiting and has failed this week."
  @spec queues(DateTime.t()) :: [map()]
  def queues(now \\ DateTime.utc_now()) do
    scheduled = Enum.map(crontab(), fn {_schedule, worker, _opts} -> inspect(worker) end)
    week_ago = DateTime.add(now, -7 * 86_400, :second)

    from(j in Oban.Job,
      where: j.worker not in ^scheduled,
      where:
        j.state in ^@unfinished or
          (j.state == "discarded" and j.discarded_at >= ^week_ago),
      group_by: [j.queue, j.worker, j.state],
      select: {j.queue, j.worker, j.state, count(j.id)}
    )
    |> Jobs.Repo.all()
    |> Enum.group_by(fn {queue, worker, _state, _count} -> {queue, worker} end)
    |> Enum.map(fn {{queue, worker}, rows} ->
      by_state = Map.new(rows, fn {_queue, _worker, state, count} -> {state, count} end)

      %{
        queue: queue,
        worker: worker,
        running: Map.get(by_state, "executing", 0),
        waiting:
          Enum.sum(
            for state <- ~w(available scheduled retryable), do: Map.get(by_state, state, 0)
          ),
        failed: Map.get(by_state, "discarded", 0)
      }
    end)
    |> Enum.sort_by(&{&1.queue, &1.worker})
  end

  @doc "Each corpus a pass acquires, the snapshot lookups read, and its newest snapshot."
  @spec corpora() :: [map()]
  def corpora do
    for {_schedule, Pluteus.Workers.AcquireCorpus, opts} <- crontab() do
      corpus = opts |> Keyword.fetch!(:args) |> stringified() |> Map.fetch!("corpus")

      newest =
        Corpus.Repo.one(
          from s in Snapshot,
            where: s.corpus == ^corpus,
            order_by: [desc: s.stated_on, desc: s.inserted_at],
            limit: 1
        )

      %{corpus: corpus, current: Corpus.current(corpus), newest: newest}
    end
  end

  @doc "The provider people sign in through, how this deployment is its client, and how long a session lasts."
  @spec sign_in() :: map()
  def sign_in do
    config = Oidc.config()

    client =
      case config.client do
        {:given, id, _secret} ->
          %{how: :given, client_id: id}

        {:registered, _token} ->
          case Repo.get(Registration, config.issuer) do
            nil -> %{how: :registered, client_id: nil}
            registration -> %{how: :registered, client_id: registration.client_id}
          end
      end

    Map.merge(client, %{issuer: config.issuer, session_hours: div(Oidc.session_seconds(), 3600)})
  end

  @doc "Queues a scheduled pass now, unless one is already waiting or running."
  @spec run_now(String.t()) :: :queued | :already_queued
  def run_now(key) do
    {_schedule, worker, opts} =
      Enum.find(crontab(), fn {_schedule, worker, opts} ->
        key(worker, opts |> Keyword.get(:args, %{}) |> stringified()) == key
      end) || raise ArgumentError, "#{inspect(key)} is not a scheduled pass"

    args = Keyword.get(opts, :args, %{})

    case Oban.insert(worker.new(args)) do
      {:ok, %Oban.Job{conflict?: true}} -> :already_queued
      {:ok, %Oban.Job{}} -> :queued
    end
  end

  @doc "The key a scheduled pass is known by, from its worker and arguments."
  @spec key(module(), map()) :: String.t()
  def key(worker, args) when map_size(args) == 0, do: inspect(worker)

  def key(worker, args) do
    inspect(worker) <>
      ":" <> Enum.map_join(Enum.sort(args), ",", fn {k, v} -> "#{k}=#{v}" end)
  end

  defp crontab do
    :pluteus
    |> Application.fetch_env!(Oban)
    |> Keyword.fetch!(:cron)
    |> Keyword.fetch!(:crontab)
    |> Enum.map(fn
      {schedule, worker} -> {schedule, worker, []}
      {schedule, worker, opts} -> {schedule, worker, opts}
    end)
  end

  defp stringified(args), do: Map.new(args, fn {k, v} -> {to_string(k), v} end)

  defp jobs_of(worker, args) do
    Jobs.Repo.all(
      from j in Oban.Job,
        where: j.worker == ^inspect(worker) and j.args == ^args,
        order_by: [desc: j.id],
        limit: 50
    )
  end

  defp last_finished_at(jobs) do
    jobs
    |> Enum.filter(&(&1.state == "completed"))
    |> Enum.map(& &1.completed_at)
    |> Enum.max(DateTime, fn -> nil end)
  end

  defp count_in(jobs, states), do: Enum.count(jobs, &(&1.state in states))

  defp last_failure(jobs) do
    jobs
    |> Enum.filter(&(&1.errors != []))
    |> Enum.map(fn job ->
      error = Enum.max_by(job.errors, & &1["attempt"])
      %{at: parse_at(error["at"]), error: error["error"], state: job.state}
    end)
    |> Enum.max_by(& &1.at, DateTime, fn -> nil end)
  end

  defp parse_at(at) do
    {:ok, datetime, _offset} = DateTime.from_iso8601(at)
    datetime
  end
end
