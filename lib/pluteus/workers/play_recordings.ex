defmodule Pluteus.Workers.PlayRecordings do
  @moduledoc "One pass over the recordings nothing has played through yet."

  use Oban.Worker,
    queue: :integrity,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Ingest.PlayThrough

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    if Ingest.crashed?(PlayThrough.pass()),
      do: {:error, :items_crashed_see_findings},
      else: :ok
  end
end
