defmodule Pluteus.Workers.DetectDuplicates do
  @moduledoc """
  One pass of spec-03 §8.2's detection: every pair a shared digest, a shared identifier or
  an agent's shared name suggests may be one thing, raised once as a candidate for a person
  to decide (`Pluteus.Dedup.detect/1`). A pair raised before, decided or not, is left as
  it stands.
  """

  use Oban.Worker,
    queue: :integrity,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Dedup

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    _raised = Dedup.detect()
    :ok
  end
end
