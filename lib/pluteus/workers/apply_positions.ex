defmodule Pluteus.Workers.ApplyPositions do
  @moduledoc "One pass of the apply stage for photographs."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Geocoding

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Geocoding.apply_due()
    :ok
  end
end
