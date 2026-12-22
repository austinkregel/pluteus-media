defmodule Pluteus.Workers.DetectDuplicates do
  @moduledoc "One pass of duplicate detection."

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
