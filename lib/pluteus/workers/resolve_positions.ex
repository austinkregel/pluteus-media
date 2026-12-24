defmodule Pluteus.Workers.ResolvePositions do
  @moduledoc "One pass of the resolve stage for photographs."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Geocoding

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Geocoding.resolve_due()
    :ok
  end
end
