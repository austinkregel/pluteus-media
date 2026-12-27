defmodule Pluteus.Workers.RescueOrphans do
  @moduledoc "Releases the jobs whose process has ended."

  use Oban.Worker, queue: :lifecycle, max_attempts: 1

  alias Pluteus.Jobs.Orphans

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    _released = Orphans.release()
    :ok
  end
end
