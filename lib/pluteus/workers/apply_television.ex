defmodule Pluteus.Workers.ApplyTelevision do
  @moduledoc """
  One pass of spec-05 §7's apply stage for television: every resolved IMDb match record has
  the identifier its answer holds written, and the equations it licenses performed.
  """

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Matching.Television

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    outcomes = Television.apply_due()

    if Ingest.crashed?(outcomes), do: {:error, :items_crashed_see_findings}, else: :ok
  end
end
