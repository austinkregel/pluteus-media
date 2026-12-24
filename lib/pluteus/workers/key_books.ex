defmodule Pluteus.Workers.KeyBooks do
  @moduledoc "One pass of the key stage for books."

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Matching.Books

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Books.key_due()
    :ok
  end
end
