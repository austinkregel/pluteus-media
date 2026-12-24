defmodule Pluteus.Workers.EvictPresentationAssets do
  @moduledoc "Runs one pass of the presentation asset eviction policy."

  use Oban.Worker, queue: :presentation, max_attempts: 1

  alias Pluteus.Presentation.Eviction

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    :ok = Eviction.report_if_overdue()
    _counted = Eviction.run()

    :ok
  end
end
