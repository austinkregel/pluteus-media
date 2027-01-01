defmodule Pluteus.Operations.Failures do
  @moduledoc "The queued work of one worker that failed: how much each day, with what errors, and on what."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Jobs

  @type days :: [{Date.t(), DateTime.t()}]

  @type error :: %{
          error: String.t() | nil,
          count: pos_integer(),
          first: DateTime.t(),
          latest: DateTime.t()
        }

  @type failed :: %{
          id: integer(),
          args: map(),
          at: DateTime.t(),
          error: String.t() | nil,
          attempt: non_neg_integer(),
          max_attempts: pos_integer()
        }

  @doc "How many jobs of a worker failed and finished on each of the days given."
  @spec each_day(String.t(), days()) :: [
          %{date: Date.t(), failed: non_neg_integer(), finished: non_neg_integer()}
        ]
  def each_day(worker, [{_first, since} | _later] = days) do
    began = Enum.map(days, fn {_date, began} -> began end)

    counts =
      from(j in Oban.Job,
        where: j.worker == ^worker,
        where:
          (j.state == "discarded" and j.discarded_at >= ^since) or
            (j.state == "completed" and j.completed_at >= ^since),
        group_by: [j.state, selected_as(:day)],
        select: {
          j.state,
          selected_as(
            fragment(
              "width_bucket(coalesce(?, ?), ?)",
              j.discarded_at,
              j.completed_at,
              type(^began, {:array, :utc_datetime_usec})
            ),
            :day
          ),
          count(j.id)
        }
      )
      |> Jobs.Repo.all()
      |> Map.new(fn {state, day, count} -> {{state, day}, count} end)

    for {{date, _began}, day} <- Enum.with_index(days, 1) do
      %{
        date: date,
        failed: Map.get(counts, {"discarded", day}, 0),
        finished: Map.get(counts, {"completed", day}, 0)
      }
    end
  end

  @doc "The first line of each error a worker's jobs failed with, and how often, most often first."
  @spec errors(String.t(), DateTime.t()) :: [error()]
  def errors(worker, since) do
    Jobs.Repo.all(
      from j in discarded(worker, since),
        group_by: selected_as(:error),
        order_by: [desc: count(j.id), desc: max(j.discarded_at)],
        select: %{
          error:
            selected_as(
              fragment(
                "split_part(?[array_length(?, 1)]->>'error', E'\\n', 1)",
                j.errors,
                j.errors
              ),
              :error
            ),
          count: count(j.id),
          first: min(j.discarded_at),
          latest: max(j.discarded_at)
        }
    )
  end

  @doc "The jobs of a worker that failed latest, each with its last error."
  @spec latest(String.t(), DateTime.t(), pos_integer()) :: [failed()]
  def latest(worker, since, limit) do
    Jobs.Repo.all(
      from j in discarded(worker, since),
        order_by: [desc: j.discarded_at, desc: j.id],
        limit: ^limit,
        select: %{
          id: j.id,
          args: j.args,
          at: j.discarded_at,
          error: fragment("?[array_length(?, 1)]->>'error'", j.errors, j.errors),
          attempt: j.attempt,
          max_attempts: j.max_attempts
        }
    )
  end

  @doc "The latest failure of every worker, by worker."
  @spec latest_of_each(DateTime.t()) :: %{
          String.t() => %{at: DateTime.t(), error: String.t() | nil}
        }
  def latest_of_each(since) do
    Map.new(
      Jobs.Repo.all(
        from j in Oban.Job,
          where: j.state == "discarded" and j.discarded_at >= ^since,
          distinct: j.worker,
          order_by: [asc: j.worker, desc: j.discarded_at, desc: j.id],
          select:
            {j.worker,
             %{
               at: j.discarded_at,
               error: fragment("?[array_length(?, 1)]->>'error'", j.errors, j.errors)
             }}
      )
    )
  end

  defp discarded(worker, since) do
    from j in Oban.Job,
      where: j.worker == ^worker and j.state == "discarded" and j.discarded_at >= ^since
  end
end
