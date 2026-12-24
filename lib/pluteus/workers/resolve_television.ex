defmodule Pluteus.Workers.ResolveTelevision do
  @moduledoc "One pass of the resolve stage for television."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Television

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Television.resolve_due()
    :ok
  end
end
