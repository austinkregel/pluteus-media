defmodule Pluteus.Workers.IndexSound do
  @moduledoc """
  Brings the index of how songs sound up to what has been measured (spec-09 §10.2).
  """

  use Oban.Worker,
    queue: :similarity,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Similarity.Index

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    _outcome = Index.refresh()
    :ok
  end
end
