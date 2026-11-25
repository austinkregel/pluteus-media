defmodule Pluteus.Workers.KeyTelevision do
  @moduledoc """
  One pass of spec-05 §7's key stage for television: every placed video with no current
  IMDb match record has the match file naming it read, and what it states recorded.
  """

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Matching.Television

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    outcomes = Television.key_due()

    if Ingest.crashed?(outcomes), do: {:error, :items_crashed_see_findings}, else: :ok
  end
end
