defmodule Pluteus.Workers.KeyMusic do
  @moduledoc "One pass of the key stage for music."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Music

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Music.key_due()
    :ok
  end
end
