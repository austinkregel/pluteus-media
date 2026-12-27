defmodule Pluteus.Workers.AdoptFromLibrary do
  @moduledoc "A walk of every configured library root, repeated only for a file that another walk has to settle."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Library.Adopt
  alias Pluteus.Workers.AdoptSighted

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    {:ok, _job} = Oban.insert(AdoptSighted.new(%{}))
    again = Enum.map(Adopt.pass(), fn {_root, walked} -> walked.walk_again end)

    cond do
      :now in again -> {:snooze, 1}
      :once_settled in again -> {:snooze, max(Ingest.settle_seconds(), 1)}
      true -> :ok
    end
  end
end
