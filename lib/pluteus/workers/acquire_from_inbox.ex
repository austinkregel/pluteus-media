defmodule Pluteus.Workers.AcquireFromInbox do
  @moduledoc "One pass of the acquire stage over the configured inbox."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Ingest.acquire(Ingest.inbox())
    :ok
  end
end
