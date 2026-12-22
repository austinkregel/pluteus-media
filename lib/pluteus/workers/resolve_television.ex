defmodule Pluteus.Workers.ResolveTelevision do
  @moduledoc "One pass of the resolve stage for television."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Matching.Television

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    outcomes = Television.resolve_due()

    if Ingest.crashed?(outcomes), do: {:error, :items_crashed_see_findings}, else: :ok
  end
end
