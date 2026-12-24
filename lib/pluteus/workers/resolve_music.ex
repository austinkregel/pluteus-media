defmodule Pluteus.Workers.ResolveMusic do
  @moduledoc "One pass of the resolve stage for music."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Music

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Music.resolve_due()
    :ok
  end
end
