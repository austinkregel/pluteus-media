defmodule Pluteus.Workers.SayKinds do
  @moduledoc "The saying of a kind of many undecided files, a round at a time until none is left."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest.SayKind

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    case SayKind.round() do
      :more -> {:snooze, 1}
      :waiting -> :ok
      :done -> :ok
    end
  end
end
