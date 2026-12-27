defmodule Pluteus.Jobs.Orphans do
  @moduledoc "Jobs recorded as executing whose process has ended."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Jobs.Presence
  alias Pluteus.Jobs.Repo

  @connecting_seconds 60

  @type here :: {run_name :: String.t(), queue_uuids :: [String.t()]}

  @doc "Makes each orphan available again, or discards it where its attempts are spent."
  @spec release((-> here()), DateTime.t()) :: [integer()]
  def release(here \\ &here/0, now \\ DateTime.utc_now()) do
    started_before = DateTime.add(now, -@connecting_seconds, :second)

    executing =
      Repo.all(
        from j in Oban.Job, where: j.state == "executing" and j.attempted_at < ^started_before
      )

    {run_name, queue_uuids} = here.()
    {ours, others} = Enum.split_with(executing, &(run_of(&1) == run_name))
    ended = others |> Enum.map(&run_of/1) |> Enum.uniq() |> Presence.ended()

    orphans =
      Enum.reject(ours, &(queue_of(&1) in queue_uuids)) ++
        Enum.filter(others, &(run_of(&1) in ended))

    for job <- orphans, released?(job, now), do: job.id
  end

  defp run_of(%Oban.Job{attempted_by: [run_name | _queue]}), do: run_name
  defp queue_of(%Oban.Job{attempted_by: [_run_name, queue_uuid]}), do: queue_uuid

  defp released?(job, now) do
    error = %{attempt: job.attempt, at: DateTime.to_iso8601(now), error: "Interrupted"}

    outcome =
      if job.attempt < job.max_attempts,
        do: [state: "available"],
        else: [state: "discarded", discarded_at: now]

    still_executing =
      from j in Oban.Job,
        where: j.id == ^job.id and j.state == "executing" and j.attempt == ^job.attempt,
        where: j.attempted_by == ^job.attempted_by

    {count, _} = Repo.update_all(still_executing, set: outcome, push: [errors: error])
    count == 1
  end

  defp here do
    %Oban.Config{node: run_name, queues: queues} = Oban.config()
    answered = Oban.check_all_queues()

    if length(answered) != length(queues) do
      raise "#{length(answered)} of #{length(queues)} queues answered"
    end

    {run_name, Enum.map(answered, & &1.uuid)}
  end
end
