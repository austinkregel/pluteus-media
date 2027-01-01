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
  def finished!(worker, at, opts \\ []), do: in_state!(worker, "completed", at, [], opts)

  @doc "A job whose last attempt failed at a moment, discarded unless another state is given."
  @spec failed!(module(), DateTime.t(), String.t(), keyword()) :: Oban.Job.t()
  def failed!(worker, at, error, opts \\ []) do
    {state, opts} = Keyword.pop(opts, :state, "discarded")
    in_state!(worker, state, at, [error], opts)
  end

  @doc "A job discarded at a moment with no error recorded."
  @spec failed_unsaid!(module(), DateTime.t(), keyword()) :: Oban.Job.t()
  def failed_unsaid!(worker, at, opts \\ []), do: in_state!(worker, "discarded", at, [], opts)

  @doc "A job that is running, or waiting where that state is given."
  @spec unfinished!(module(), String.t(), keyword()) :: Oban.Job.t()
  def unfinished!(worker, state, opts \\ []),
    do: in_state!(worker, state, DateTime.utc_now(), [], opts)

  @doc "A job that reached a state at a moment, with the errors its attempts recorded."
  @spec in_state!(module(), String.t(), DateTime.t(), [String.t()], keyword()) :: Oban.Job.t()
  def in_state!(worker, state, at, errors, opts \\ []) do
    began = at |> DateTime.add(-Keyword.get(opts, :took, 14), :millisecond) |> exact()
    attempt = Keyword.get(opts, :attempt, max(length(errors), 1))

    Oban.Job
    |> struct!(
      [
        worker: inspect(worker),
        queue: to_string(Keyword.get(worker.__opts__(), :queue, :default)),
        args: Keyword.get(opts, :args, %{}),
        attempt: attempt,
        max_attempts: Keyword.get(opts, :max_attempts, 4),
        attempted_at: began,
        inserted_at: began,
        scheduled_at: began,
        state: state,
        errors: recorded(errors, attempt, at)
      ]
      |> Keyword.merge(reached(state, at))
    )
    |> Jobs.Repo.insert!()
  end

  defp recorded(errors, attempt, at) do
    for {error, index} <- Enum.with_index(errors, attempt - length(errors) + 1) do
      %{
        "attempt" => index,
        "at" => at |> exact() |> DateTime.to_iso8601(),
        "error" => error
      }
    end
  end

  defp reached("completed", at), do: [completed_at: exact(at)]
  defp reached("discarded", at), do: [discarded_at: exact(at)]
  defp reached("cancelled", at), do: [cancelled_at: exact(at)]
  defp reached("retryable", at), do: [scheduled_at: at |> DateTime.add(60) |> exact()]
  defp reached(_unfinished, _at), do: []

  defp exact(%DateTime{microsecond: {micro, _precision}} = at),
    do: %{at | microsecond: {micro, 6}}
end
