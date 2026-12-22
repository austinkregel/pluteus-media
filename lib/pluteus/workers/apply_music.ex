defmodule Pluteus.Workers.ApplyMusic do
  @moduledoc "One pass of the apply stage for music."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Matching.Music

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    outcomes = Music.apply_due()

    if Ingest.crashed?(outcomes), do: {:error, :items_crashed_see_findings}, else: :ok
  end
end
