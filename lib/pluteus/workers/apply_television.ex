defmodule Pluteus.Workers.ApplyTelevision do
  @moduledoc "One pass of the apply stage for television."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Television

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Television.apply_due()
    :ok
  end
end
