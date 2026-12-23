defmodule Pluteus.Workers.IdentifyAcquisitions do
  @moduledoc "One pass of the identify stage over every stored acquisition not yet identified."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Ingest.identify_due(Ingest.inbox())
    :ok
  end
end
