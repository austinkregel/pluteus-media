defmodule Pluteus.Workers.KeyTelevision do
  @moduledoc "One pass of the key stage for television."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Television

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Television.key_due()
    :ok
  end
end
