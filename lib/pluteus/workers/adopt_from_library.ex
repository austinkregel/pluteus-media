defmodule Pluteus.Workers.AdoptFromLibrary do
  @moduledoc "One pass of adoption over every configured library root."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Library.Adopt

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Adopt.pass()
    :ok
  end
end
