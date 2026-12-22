defmodule Pluteus.Workers.ApplyBooks do
  @moduledoc "One pass of the apply stage for books."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Matching.Books

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    outcomes = Books.apply_due()

    if Ingest.crashed?(outcomes), do: {:error, :items_crashed_see_findings}, else: :ok
  end
end
