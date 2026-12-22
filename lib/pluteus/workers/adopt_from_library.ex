defmodule Pluteus.Workers.AdoptFromLibrary do
  @moduledoc "One pass of adoption over every configured library root."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Library.Adopt

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    examined =
      for {_root, %{files: files}} <- Adopt.pass(),
          {path, outcome} <- files,
          outcome = examined(outcome),
          do: {path, outcome}

    if Ingest.crashed?(examined),
      do: {:error, :items_crashed_see_findings},
      else: :ok
  end

  defp examined({:adopted, outcome}), do: examined(outcome)
  defp examined({:replaced, outcome}), do: examined(outcome)
  defp examined(outcome), do: outcome
end
