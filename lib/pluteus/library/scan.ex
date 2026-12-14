defmodule Pluteus.Library.Scan do
  @moduledoc """
  The pass that walks the library roots for new files ([spec-04] §4.8), asked for and
  reported on.

  The pass is scheduled, and runs whether or not anyone asks. Asking for one queues it
  ahead of the schedule, and one already queued or running is the one that was asked for.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Jobs.Repo, as: JobsRepo
  alias Pluteus.Workers.AdoptFromLibrary

  @unfinished ~w(available scheduled executing retryable)

  @doc """
  Queues a pass, unless one is queued or running.
  """
  @spec start() :: :ok
  def start do
    {:ok, _job} = Oban.insert(AdoptFromLibrary.new(%{}))
    :ok
  end

  @doc """
  Whether a pass is queued or running.
  """
  @spec running?() :: boolean()
  def running?, do: JobsRepo.exists?(from j in passes(), where: j.state in @unfinished)

  @doc """
  When the last pass that walked every root finished, or nil where none is on record.
  """
  @spec last_finished() :: DateTime.t() | nil
  def last_finished do
    JobsRepo.one(from j in passes(), where: j.state == "completed", select: max(j.completed_at))
  end

  defp passes do
    worker = inspect(AdoptFromLibrary)
    from j in Oban.Job, where: j.worker == ^worker
  end
end
