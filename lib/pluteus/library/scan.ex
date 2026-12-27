defmodule Pluteus.Library.Scan do
  @moduledoc "The pass that walks the library roots for new files, asked for and reported on."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Jobs.Repo, as: JobsRepo
  alias Pluteus.Workers.AdoptFromLibrary
  alias Pluteus.Workers.AdoptSighted

  @unfinished ~w(available scheduled executing retryable)

  @doc "Queues a pass of the library roots."
  @spec start() :: :ok
  def start do
    {:ok, _job} = Oban.insert(AdoptFromLibrary.new(%{}))
    :ok
  end

  @doc "Whether a pass, or the adoption of what one listed, is queued or running."
  @spec running?() :: boolean()
  def running? do
    workers = Enum.map([AdoptFromLibrary, AdoptSighted], &inspect/1)

    JobsRepo.exists?(from j in Oban.Job, where: j.worker in ^workers and j.state in @unfinished)
  end

  @doc "When the last pass that walked every root finished, or nil where none is on record."
  @spec last_finished() :: DateTime.t() | nil
  def last_finished do
    JobsRepo.one(from j in passes(), where: j.state == "completed", select: max(j.completed_at))
  end

  defp passes do
    worker = inspect(AdoptFromLibrary)
    from j in Oban.Job, where: j.worker == ^worker
  end
end
