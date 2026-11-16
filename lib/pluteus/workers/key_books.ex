defmodule Pluteus.Workers.KeyBooks do
  @moduledoc """
  One pass of spec-05 §7's key stage for books: every placed text holding with no current
  Open Library match record has the ISBN it carries read and recorded.
  """

  use Oban.Worker,
    queue: :matching,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Matching.Books

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    outcomes = Books.key_due()

    if Ingest.crashed?(outcomes), do: {:error, :items_crashed_see_findings}, else: :ok
  end
end
