defmodule Pluteus.Workers.AdoptSighted do
  @moduledoc "Adoption of the files the last walk of the library roots listed, a round at a time until none is left."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Library.Adopt

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    case Adopt.sighted() do
      :more -> {:snooze, 1}
      :settling -> {:snooze, max(Ingest.settle_seconds(), 1)}
      :done -> :ok
    end
  end
end
