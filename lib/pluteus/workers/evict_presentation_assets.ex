defmodule Pluteus.Workers.EvictPresentationAssets do
  @moduledoc """
  Runs one pass of the eviction policy ([spec-10] §11.6).

  It reports an overdue pass before running. A pass that crashes leaves its run row
  unfinished, which is what the next pass reads.
  """

  use Oban.Worker, queue: :presentation, max_attempts: 1

  alias Pluteus.Presentation.Eviction

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    :ok = Eviction.report_if_overdue()
    _counted = Eviction.run()

    :ok
  end
end
