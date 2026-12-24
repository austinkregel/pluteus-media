defmodule Pluteus.Workers.ApplyMusic do
  @moduledoc "One pass of the apply stage for music."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Music

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Music.apply_due()
    :ok
  end
end
