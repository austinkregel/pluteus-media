defmodule Pluteus.Workers.PlayRecordings do
  @moduledoc """
  One pass over the recordings nothing has played through yet (spec-04 §5.4).

  The pass finds its work in recorded state, never in the job, so a lost or duplicated job
  loses and duplicates nothing. One pass runs at a time, on the queue that bounds whole
  reads of a file: a library adopted at once is tens of thousands of recordings, each read
  over a share, and it is worked through a pass at a time.
  """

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
