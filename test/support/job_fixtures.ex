defmodule Pluteus.JobFixtures do
  @moduledoc "Jobs that have already run."

  alias Pluteus.Jobs

  @doc "The error Oban records where a worker returns the reason given."
  @spec returned(module(), term()) :: String.t()
  def returned(worker, reason),
    do: "** (Oban.PerformError) #{inspect(worker)} failed with #{inspect(reason)}"

  @doc "The error recorded where nothing answers at a host and port."
  @spec unreachable(module(), charlist(), pos_integer()) :: String.t()
  def unreachable(worker, host, port) do
    returned(
      worker,
      {:error, {:failed_connect, [{:to_address, {host, port}}, {:inet, [:inet], :econnrefused}]}}
    )
  end

  @doc "A job that finished at a moment, having taken some milliseconds."
  @spec finished!(module(), DateTime.t(), keyword()) :: Oban.Job.t()
  def finished!(worker, at, opts \\ []),
    do: insert!(worker, at, opts, state: "completed", completed_at: exact(at))

  @doc "A job whose last attempt failed at a moment, discarded unless another state is given."
  @spec failed!(module(), DateTime.t(), String.t(), keyword()) :: Oban.Job.t()
  def failed!(worker, at, error, opts \\ []) do
    state = Keyword.get(opts, :state, "discarded")
    attempt = Keyword.get(opts, :attempt, 1)

    ended =
      case state do
        "discarded" -> [discarded_at: exact(at)]
        "cancelled" -> [cancelled_at: exact(at)]
        "retryable" -> [scheduled_at: at |> DateTime.add(60) |> exact()]
      end

    errors = [
      %{"attempt" => attempt, "at" => at |> exact() |> DateTime.to_iso8601(), "error" => error}
    ]

    insert!(worker, at, opts, [state: state, errors: errors] ++ ended)
  end

  @doc "A job that is running, or waiting where that state is given."
  @spec unfinished!(module(), String.t(), keyword()) :: Oban.Job.t()
  def unfinished!(worker, state, opts \\ []),
    do: insert!(worker, DateTime.utc_now(), opts, state: state)

  defp insert!(worker, at, opts, held) do
    began = at |> DateTime.add(-Keyword.get(opts, :took, 14), :millisecond) |> exact()

    Oban.Job
    |> struct!(
      [
        worker: inspect(worker),
        queue: to_string(Keyword.get(worker.__opts__(), :queue, :default)),
        args: Keyword.get(opts, :args, %{}),
        attempt: Keyword.get(opts, :attempt, 1),
        max_attempts: Keyword.get(opts, :max_attempts, 4),
        attempted_at: began,
        inserted_at: began,
        scheduled_at: began
      ]
      |> Keyword.merge(held)
    )
    |> Jobs.Repo.insert!()
  end

  defp exact(%DateTime{microsecond: {micro, _precision}} = at),
    do: %{at | microsecond: {micro, 6}}
end
